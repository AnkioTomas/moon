--[[--
阻塞落盘下载：只给 workers.job 子进程用。

复用 KOReader 内置 socket.http（含 response_headers 钩子、chunked/定长/EOF 解析）与 ssl，
通过自定义 create 工厂接入 http.dns 同步解析（支持 dns_bind、/etc/hosts、备选 DNS、IPv4/IPv6）。
大文件写 /mnt/us FUSE 离开 UI 线程并攒批 512KB + 节流落盘，所有预期失败返回 `{ ok = false, code, headers, err }`。

@module koplugin.book.http.request.blocking
--]]

local logger = require("utils.log")

local Blocking = {}

local FLUSH = 512 * 1024
local UPLOAD_CHUNK = 64 * 1024
--- 按时间节流上报进度（秒）：慢网也能持续喂狗 Job.idle_timeout，快网不灌爆管道。
local REPORT_SEC = 1
--- 仅 Kindle /mnt/us 慢 FUSE 才写盘节流，避免拖死 UI 与 Wi-Fi；其余设备全速。
local PACE_SEC = 0.1
local MAX_REDIRECTS = 5
local REDIRECTS = { [301] = true, [302] = true, [303] = true, [307] = true, [308] = true }

---@param path string
---@return number
local function fileSize(path)
    local f = io.open(path, "rb")
    if not f then return 0 end
    local size = f:seek("end") or 0
    f:close()
    return size
end

--- 通过 http.dns 同步解析并直连目标/代理的 TCP（IPv4 优先，失败回退 IPv6）。
---@param host string
---@param port number
---@param timeout number
---@return any sock, string|nil err
local function connectTcp(host, port, timeout)
    local socket = require("socket")
    local Dns = require("http.dns")
    local addrs, derr = Dns.resolveSync(host)
    if not addrs then return nil, derr or "dns failed" end
    local candidates = {}
    if addrs.v4 then candidates[#candidates + 1] = addrs.v4 end
    if addrs.v6 then candidates[#candidates + 1] = addrs.v6 end
    local last_err
    for _idx, ip in ipairs(candidates) do
        local make = ip:find(":", 1, true) and socket.tcp6 or socket.tcp
        local s, cerr = make()
        if s then
            s:settimeout(timeout)
            local ok, err = s:connect(ip, port)
            if ok then return s, nil end
            last_err = err
            s:close()
        else
            last_err = cerr
        end
    end
    Dns.drop(host)
    return nil, last_err or "connect failed"
end

--- 通过明文 HTTP 代理建 CONNECT 隧道（给 HTTPS 用）。
---@param sock any
---@param host string
---@param port number
---@param auth string|nil
---@return boolean ok, string|nil err
local function openTunnel(sock, host, port, auth)
    local target = (host:find(":", 1, true) and ("[" .. host .. "]") or host) .. ":" .. port
    local req = "CONNECT " .. target .. " HTTP/1.1\r\nHost: " .. target .. "\r\n"
        .. (auth and ("Proxy-Authorization: " .. auth .. "\r\n") or "") .. "\r\n"
    local sent, serr = sock:send(req)
    if not sent then return false, serr or "proxy send failed" end
    local status, rerr = sock:receive("*l")
    if not status then return false, rerr or "proxy connect failed" end
    local code = tonumber(status:match("^HTTP/%d+%.%d+%s+(%d+)"))
    while true do
        local line = sock:receive("*l")
        if not line or line == "" then break end
    end
    if not code or code < 200 or code >= 300 then
        return false, "proxy CONNECT " .. tostring(code or status)
    end
    return true, nil
end

--- socket.http 的 create 工厂：用 http.dns 同步解析后直连 IP，HTTPS 走代理时先 CONNECT，再用原主机名做 SNI。
---@param scheme string
---@param timeout number
---@param proxy BookHttpProxy|nil
---@return fun(): table
local function makeCreate(scheme, timeout, proxy)
    return function()
        local conn = {}
        function conn:settimeout() return 1 end
        function conn:close()
            if self.sock then return self.sock:close() end
            return 1
        end
        function conn:send(...) return self.sock:send(...) end
        function conn:receive(...) return self.sock:receive(...) end
        function conn:getfd() return self.sock:getfd() end
        function conn:dirty() return self.sock:dirty() end
        function conn:connect(host, port)
            local sock, err
            if scheme == "https" and proxy then
                sock, err = connectTcp(proxy.host, proxy.port, timeout)
                if not sock then return nil, err end
                local tok, terr = openTunnel(sock, host, port, proxy.auth)
                if not tok then
                    sock:close()
                    return nil, terr
                end
            else
                sock, err = connectTcp(host, port, timeout)
                if not sock then return nil, err end
            end
            if scheme == "https" then
                local wrapped, werr = require("ssl").wrap(sock, {
                    mode = "client",
                    protocol = "any",
                    options = "all",
                    verify = "none",
                })
                if not wrapped then
                    sock:close()
                    return nil, werr or "tls wrap failed"
                end
                if type(wrapped.sni) == "function"
                    and not host:find(":", 1, true)
                    and not host:match("^[%d%.]+$") then
                    wrapped:sni(host)
                end
                wrapped:settimeout(timeout)
                local hok, herr = wrapped:dohandshake()
                if not hok then
                    wrapped:close()
                    return nil, herr or "tls handshake failed"
                end
                sock = wrapped
            end
            self.sock = sock
            return 1
        end
        return conn
    end
end

---@param opts HttpRequest
---@param resume_from number
---@param same_origin boolean
---@param mime table
---@return table<string, string>
local function buildHeaders(opts, resume_from, same_origin, mime)
    local headers = { connection = "close" }
    for key, value in pairs(opts.headers or {}) do
        local lower = key:lower()
        if lower ~= "host" and lower ~= "connection" and lower ~= "range"
            and (same_origin or lower ~= "authorization") then
            headers[lower] = tostring(value)
        end
    end
    if resume_from > 0 then
        headers["range"] = "bytes=" .. resume_from .. "-"
    end
    if same_origin and opts.auth_username then
        headers["authorization"] = "Basic " .. mime.b64(
            opts.auth_username .. ":" .. (opts.auth_password or ""))
    end
    return headers
end

---@param opts HttpRequest
---@param dest string
---@param progress fun(info: { bytes: number, total: number|nil })|nil
---@param default_timeout number|nil
---@return { ok: boolean, code: number|nil, headers: table|nil, bytes: number|nil, err: string|nil }
function Blocking.download(opts, dest, progress, default_timeout)
    local socket = require("socket")
    local http = require("socket.http")
    local url = require("socket.url")
    local mime = require("mime")
    local tmp = dest .. ".part"
    local timeout = tonumber(opts.timeout) or default_timeout or 60
    local pace = dest:sub(1, 8) == "/mnt/us/"

    local function fail(err, code, headers)
        if not opts.resume then os.remove(tmp) end
        return { ok = false, code = code, headers = headers, err = tostring(err) }
    end

    local resume_from = 0
    if opts.resume then
        resume_from = fileSize(tmp)
    else
        os.remove(tmp)
    end

    local current_url = opts.url
    local origin = url.parse(current_url)
    if not origin or not origin.host then return fail("invalid url") end
    local origin_host = origin.host:lower()
    local origin_scheme = (origin.scheme or "http"):lower()

    local file, append, written, total = nil, false, 0, nil
    local resp_code, resp_headers, resp_length, is_chunked = nil, nil, nil, false
    local abort_err, redirected = nil, false
    local last_report_at, last_report_bytes = 0, 0
    local pending, pending_n = {}, 0

    local function flush()
        if pending_n == 0 or not file then return true, nil end
        local blob = table.concat(pending)
        pending, pending_n = {}, 0
        local ok, werr = file:write(blob)
        if not ok then return false, werr or "write failed" end
        if pace then socket.sleep(PACE_SEC) end
        return true, nil
    end

    local function sink(chunk)
        if not chunk or #chunk == 0 then return 1 end
        pending[#pending + 1] = chunk
        pending_n = pending_n + #chunk
        written = written + #chunk
        if pending_n >= FLUSH then
            local fok, ferr = flush()
            if not fok then return nil, ferr end
        end
        local now = socket.gettime()
        if progress and now - last_report_at >= REPORT_SEC then
            last_report_at, last_report_bytes = now, written
            progress({ bytes = written, total = total })
        end
        return 1
    end

    -- 旧内核（KOReader 还没有 response_headers 钩子的版本）会把 body 灌进 reqt.sink：
    -- 懒开 .part（有续传起点就 append）流式落进同一套批量 flush。
    -- 新内核钩子会替换掉 sink，这里永远不会被调。
    local function fallback_sink(chunk)
        if not chunk or #chunk == 0 then return 1 end
        if not file then
            local open_err2
            file, open_err2 = io.open(tmp, resume_from > 0 and "ab" or "wb")
            if not file then return nil, open_err2 or "open part failed" end
            if resume_from > 0 then written = resume_from end
        end
        return sink(chunk)
    end

    local hook_fired = false
    local function onHeaders(code, headers, status)
        hook_fired = true
        resp_code, resp_headers = code, headers or {}
        local loc = resp_headers["location"]
        if opts.allow_redirects and REDIRECTS[code] and loc and loc ~= "" then
            redirected = true
            current_url = url.absolute(current_url, loc)
            return true
        end
        if resume_from > 0 and code == 416 then
            os.remove(tmp)
            abort_err = "HTTP 416"
            return true
        end
        resp_length = tonumber(resp_headers["content-length"])
        local te = resp_headers["transfer-encoding"]
        is_chunked = te ~= nil and te:lower():find("chunked", 1, true) ~= nil
        append, written, total = false, 0, resp_length
        if resume_from > 0 and code == 206 then
            local range = resp_headers["content-range"]
            local start = range and tonumber(range:match("^bytes%s+(%d+)%-"))
            if start and start ~= resume_from then
                abort_err = "download range mismatch: " .. start .. "/" .. resume_from
                return true
            end
            append = true
            written = resume_from
            total = (range and tonumber(range:match("/(%d+)%s*$")))
                or (resp_length and resume_from + resp_length or nil)
        elseif resume_from > 0 and code == 200 then
            append, written, total = false, 0, resp_length
        elseif code < 200 or code > 299 then
            abort_err = status or ("HTTP " .. tostring(code))
            return true
        end
        local open_err
        file, open_err = io.open(tmp, append and "ab" or "wb")
        if not file then
            abort_err = open_err or "open part failed"
            return true
        end
        last_report_bytes = written
        last_report_at = socket.gettime()
        return false, sink
    end

    local proxy = require("http.proxy").current()
    local req_ok, req_err
    for _hop = 0, MAX_REDIRECTS do
        local parsed = url.parse(current_url)
        if not parsed or not parsed.host then return fail("invalid url") end
        local scheme = (parsed.scheme or "http"):lower()
        if scheme ~= "http" and scheme ~= "https" then
            return fail("unsupported scheme: " .. scheme)
        end
        local same_origin = parsed.host:lower() == origin_host
            and (scheme == origin_scheme or scheme == "https")
        redirected, abort_err = false, nil
        -- http 目标走 socket.http 原生 proxy（发绝对 URI + Proxy-Authorization）；
        -- https 目标必须临时清掉 http.PROXY（否则 socket.http 会自己接管并往隧道内发绝对 URI / 代理认证），
        -- 由 makeCreate 先 CONNECT 建隧道再做端到端 TLS 握手。
        local saved_proxy = http.PROXY
        http.PROXY = nil
        hook_fired = false
        req_ok, req_err, req_hdrs, req_status = http.request({
            url = current_url,
            method = opts.method or "GET",
            headers = buildHeaders(opts, resume_from, same_origin, mime),
            proxy = (scheme == "http" and proxy) and proxy.url or nil,
            redirect = false,
            create = makeCreate(scheme, timeout, proxy),
            response_headers = onHeaders,
            sink = fallback_sink,
        })
        http.PROXY = saved_proxy
        -- 旧内核忽略 response_headers：body 已走 fallback_sink 落盘，
        -- code/headers/重定向只能从返回值补。
        if req_ok and not hook_fired then
            local code = tonumber(req_err)
            resp_code, resp_headers = code, req_hdrs or {}
            resp_length = tonumber(resp_headers["content-length"])
            local loc = resp_headers["location"]
            if code and REDIRECTS[code] and loc and loc ~= "" then
                current_url = url.absolute(current_url, loc)
                redirected = true
            elseif code and (code < 200 or code > 299) then
                abort_err = req_status or ("HTTP " .. tostring(code))
            end
            if resume_from > 0 and code == 206 then append = true end
            if resume_from > 0 and code == 200 and file then
                -- 旧内核认不出 200 是弃 Range：fallback_sink 已把整包 append 进旧 .part，
                -- 内容是脏的、尺寸校验必炸；删掉让下次续传从头下，别让 .part 越滚越长。
                file:close()
                file = nil
                os.remove(tmp)
                return fail("server ignored Range", resp_code, resp_headers)
            end
        end
        if not redirected then break end
    end

    if redirected then return fail("too many redirects", resp_code, resp_headers) end

    local fok, ferr = true, nil
    if file then
        if (req_ok and not abort_err) or opts.resume then fok, ferr = flush() end
        local closed, close_err = file:close()
        if fok and not closed then fok, ferr = false, close_err or "close failed" end
    end

    if abort_err then
        -- 416 已在 onHeaders 里删掉过期 .part，无论 resume 与否都直接返回。
        if resp_code == 416 then return { ok = false, code = 416, headers = resp_headers, err = abort_err } end
        return fail(abort_err, resp_code, resp_headers)
    end
    if not req_ok then return fail(req_err or "download failed", resp_code, resp_headers) end
    if not fok then return fail(ferr or "flush failed", resp_code, resp_headers) end

    if progress and written ~= last_report_bytes then
        progress({ bytes = written, total = total })
    end

    local got = fileSize(tmp)
    if got ~= written then
        return fail("download size mismatch: disk " .. got .. " != counted " .. written, resp_code, resp_headers)
    end
    if not is_chunked and resp_length then
        local expected = append and (resume_from + resp_length) or resp_length
        if got ~= expected then
            return fail("download size mismatch: disk " .. got .. " != expected " .. expected, resp_code, resp_headers)
        end
    end

    logger.dbg("book.http blocking download done", opts.url, "code", resp_code, "bytes", written)
    local moved, rename_err = os.rename(tmp, dest)
    if not moved then return fail(rename_err or "rename failed", resp_code, resp_headers) end
    return { ok = true, code = resp_code, headers = resp_headers, bytes = written }
end

--- 阻塞流式上传文件（只给 workers.job 子进程用）：复用 socket.http + http.dns + http.proxy。
--- 64KB 一块从磁盘流式发送，按时间节流上报进度喂狗 idle_timeout。
---@param opts HttpRequest 必含 url、body_file
---@param progress fun(info: { bytes: number, total: number })|nil
---@param default_timeout number|nil
---@return { ok: boolean, code: number|nil, headers: table|nil, body: string|nil, err: string|nil }
function Blocking.upload(opts, progress, default_timeout)
    local socket = require("socket")
    local http = require("socket.http")
    local url = require("socket.url")
    local mime = require("mime")
    local timeout = tonumber(opts.timeout) or default_timeout or 60
    local parsed = url.parse(opts.url or "")
    if not parsed or not parsed.host then
        return { ok = false, err = "invalid url" }
    end
    local scheme = (parsed.scheme or "http"):lower()
    if scheme ~= "http" and scheme ~= "https" then
        return { ok = false, err = "unsupported scheme: " .. scheme }
    end
    local file, open_err = io.open(opts.body_file, "rb")
    if not file then
        return { ok = false, err = tostring(open_err or "open upload file failed") }
    end
    local size = tonumber(opts.body_size) or file:seek("end") or 0
    file:seek("set", 0)

    local sent, last_report_at = 0, socket.gettime()
    local function source()
        local chunk = file:read(UPLOAD_CHUNK)
        if not chunk then return nil end
        sent = sent + #chunk
        local now = socket.gettime()
        if progress and now - last_report_at >= REPORT_SEC then
            last_report_at = now
            progress({ bytes = sent, total = size })
        end
        return chunk
    end

    local resp_chunks = {}
    local function sink(chunk)
        if chunk then resp_chunks[#resp_chunks + 1] = chunk end
        return 1
    end

    local headers = buildHeaders(opts, 0, true, mime)
    headers["content-length"] = tostring(size)
    local proxy = require("http.proxy").current()
    local saved_proxy = http.PROXY
    http.PROXY = nil
    local ok, code_or_err, resp_headers = http.request({
        url = opts.url,
        method = opts.method or "PUT",
        headers = headers,
        source = source,
        sink = sink,
        proxy = (scheme == "http" and proxy) and proxy.url or nil,
        redirect = false,
        create = makeCreate(scheme, timeout, proxy),
    })
    http.PROXY = saved_proxy
    file:close()

    if not ok then
        return { ok = false, err = tostring(code_or_err or "upload failed") }
    end
    if progress then progress({ bytes = sent, total = size }) end
    logger.dbg("book.http blocking upload done", opts.url, "code", code_or_err, "bytes", sent)
    -- 与 download 对齐：传输成功但 HTTP 非 2xx 也算失败；code / headers / body 照样带回。
    local code = tonumber(code_or_err)
    local http_ok = require("http.request.fetch").ok(code)
    return {
        ok = http_ok,
        code = code,
        headers = resp_headers or {},
        body = table.concat(resp_chunks),
        err = not http_ok and ("HTTP " .. tostring(code)) or nil,
    }
end

return Blocking
