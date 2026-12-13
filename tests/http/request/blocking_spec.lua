local Assert = require("support.assert")
local Config = require("support.config")

local dir = Config.dir() .. "/.moon/blocking-test"
os.execute("mkdir -p " .. dir)

local function readFile(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local s = f:read("*a")
    f:close()
    return s
end

local function writeFile(path, content)
    local f = assert(io.open(path, "wb"))
    f:write(content)
    f:close()
end

--- 用脚本化的假 socket.http + http.dns + socket/ssl 驱动 blocking.lua。
---@param steps table[] 每步 { code, headers, status, chunks, err, dns, connect_err, handshake_err }
local function withFakeHttp(steps, fn)
    local saved = {}
    for _i, name in ipairs({ "socket", "socket.http", "socket.url", "mime", "ssl", "http.dns" }) do
        saved[name] = package.loaded[name]
    end
    local idx, now = 0, 100
    local calls, connected, tls_calls, sleeps, dropped, tunnel_sent = {}, {}, {}, {}, {}, {}

    package.loaded["socket"] = {
        gettime = function() return now end,
        sleep = function(sec) sleeps[#sleeps + 1] = sec end,
        tcp = function()
            local spec = steps[idx] or {}
            local reply_lines = spec.tunnel_reply or { "HTTP/1.1 200 Connection Established", "" }
            local ridx = 0
            return {
                settimeout = function() end,
                connect = function(_, ip, port)
                    connected[#connected + 1] = { family = "v4", ip = ip, port = port }
                    if spec.connect_err then return nil, spec.connect_err end
                    return 1
                end,
                send = function(_, data)
                    tunnel_sent[#tunnel_sent + 1] = data
                    return #data
                end,
                receive = function()
                    ridx = ridx + 1
                    return reply_lines[ridx]
                end,
                close = function() end,
            }
        end,
        tcp6 = function()
            local spec = steps[idx] or {}
            return {
                settimeout = function() end,
                connect = function(_, ip, port)
                    connected[#connected + 1] = { family = "v6", ip = ip, port = port }
                    if spec.connect_err6 then return nil, spec.connect_err6 end
                    return 1
                end,
                close = function() end,
            }
        end,
    }
    package.loaded["http.dns"] = {
        resolveSync = function(host)
            local spec = steps[idx] or {}
            if spec.dns then return spec.dns(host) end
            return { v4 = "10.0.0.1" }, nil
        end,
        drop = function(host) dropped[#dropped + 1] = host end,
    }
    package.loaded["ssl"] = {
        wrap = function(sock, params)
            local spec = steps[idx] or {}
            local rec = { params = params }
            tls_calls[#tls_calls + 1] = rec
            sock.sni = function(_, host) rec.sni = host end
            sock.dohandshake = function()
                rec.handshook = true
                if spec.handshake_err then return nil, spec.handshake_err end
                return true
            end
            return sock
        end,
    }
    package.loaded["mime"] = {
        b64 = function(s) return "B64(" .. s .. ")" end,
    }
    package.loaded["socket.url"] = {
        parse = function(u)
            local scheme, rest = u:match("^(%a[%w+.-]*)://(.*)$")
            if not scheme then return nil end
            local hostport, path = rest:match("^([^/]+)(/.*)$")
            if not hostport then hostport, path = rest, "/" end
            local host, port = hostport:match("^(.-):(%d+)$")
            return { scheme = scheme, host = host or hostport, port = port, path = path }
        end,
        absolute = function(base, rel)
            if rel:match("^%a[%w+.-]*://") then return rel end
            local origin = base:match("^(%a[%w+.-]*://[^/]+)")
            return origin .. (rel:sub(1, 1) == "/" and rel or ("/" .. rel))
        end,
    }
    package.loaded["socket.http"] = {
        request = function(reqt)
            idx = idx + 1
            local spec = steps[idx] or {}
            calls[#calls + 1] = reqt
            local parsed = package.loaded["socket.url"].parse(reqt.url)
            local port = tonumber(parsed.port) or (parsed.scheme == "https" and 443 or 80)
            local conn = reqt.create()
            conn:settimeout(60)
            local cok, cerr = conn:connect(parsed.host, port)
            if not cok then
                conn:close()
                return nil, cerr
            end
            if spec.err then
                conn:close()
                return nil, spec.err
            end
            -- 旧内核：忽略 response_headers，body 直接灌进 reqt.sink。
            if spec.hookless then
                if not reqt.sink then
                    conn:close()
                    return nil, "hookless without sink"
                end
                for _i, chunk in ipairs(spec.chunks or {}) do
                    local sok, serr = reqt.sink(chunk)
                    if not sok then conn:close() return nil, serr end
                end
                conn:close()
                return 1, spec.code or 200, spec.headers or {}, spec.status
            end
            -- 支持 upload：抽干 reqt.source 并在 reqt.sink 里写回响应体。
            if reqt.source then
                local sent_chunks = {}
                while true do
                    local c = reqt.source()
                    if not c then break end
                    sent_chunks[#sent_chunks + 1] = c
                end
                reqt.sent_body = table.concat(sent_chunks)
                if reqt.sink and spec.body then reqt.sink(spec.body) end
                conn:close()
                return 1, spec.code or 201, spec.headers or {}, spec.status
            end
            local abort, sink = reqt.response_headers(spec.code or 200, spec.headers or {}, spec.status)
            if abort then
                conn:close()
                return 1, spec.code or 200, spec.headers or {}, spec.status
            end
            for _i, chunk in ipairs(spec.chunks or {}) do
                if type(chunk) == "table" then
                    now = now + (chunk.advance or 0)
                    local sok, serr = sink(chunk.data)
                    if not sok then conn:close(); return nil, serr end
                else
                    local sok, serr = sink(chunk)
                    if not sok then conn:close(); return nil, serr end
                end
            end
            if spec.body_err then
                conn:close()
                return nil, spec.body_err
            end
            conn:close()
            return 1, spec.code or 200, spec.headers or {}, spec.status
        end,
    }

    local ok, err = pcall(fn, {
        calls = calls,
        connected = connected,
        tls = tls_calls,
        sleeps = sleeps,
        dropped = dropped,
        tunnel_sent = tunnel_sent,
    })
    for name, val in pairs(saved) do package.loaded[name] = val end
    if not ok then error(err, 0) end
end

local Blocking = require("http.request.blocking")

-- 1. HTTP 200 定长下载：经 http.dns 解析直连 IP、返回 headers、原子改名、按时间节流报进度。
do
    local dest = dir .. "/fixed.bin"
    os.remove(dest)
    os.remove(dest .. ".part")
    local prog = {}
    withFakeHttp({
        {
            code = 200,
            headers = { ["content-length"] = "11", ["content-type"] = "application/epub+zip" },
            chunks = { { data = "hello", advance = 1.5 }, { data = " world", advance = 0.2 } },
            dns = function(host)
                Assert.eq(host, "nas.local")
                return { v4 = "192.168.1.50" }
            end,
        },
    }, function(net)
        local res = Blocking.download({
            url = "http://nas.local:8080/book.epub",
            auth_username = "u",
            auth_password = "p",
        }, dest, function(info) prog[#prog + 1] = info end)
        Assert.is_true(res.ok)
        Assert.eq(res.code, 200)
        Assert.eq(res.bytes, 11)
        Assert.eq(res.headers["content-type"], "application/epub+zip")
        Assert.eq(readFile(dest), "hello world")
        Assert.is_nil(readFile(dest .. ".part"))
        Assert.eq(net.connected[1].ip, "192.168.1.50", "必须直连 http.dns 解析出的 IP")
        Assert.eq(net.connected[1].port, 8080)
        Assert.eq(net.calls[1].headers["authorization"], "Basic B64(u:p)")
        Assert.len(prog, 2, "超过 1s 的慢流必须中途报进度喂狗 idle_timeout，完成时再补报")
        Assert.eq(prog[1].bytes, 5)
        Assert.eq(prog[2].bytes, 11)
        Assert.len(net.sleeps, 0, "非 /mnt/us 路径不节流")
    end)
end

-- 2. HTTPS + IPv6 回退：DNS 给 v4/v6，v4 失败回退 v6，TLS SNI 必须用原主机名而非 IP。
do
    local dest = dir .. "/tls.bin"
    os.remove(dest)
    withFakeHttp({
        {
            code = 200,
            headers = { ["content-length"] = "4" },
            chunks = { "DATA" },
            dns = function() return { v4 = "198.51.100.1", v6 = "2001:db8::1" } end,
            connect_err = "network unreachable",
        },
    }, function(net)
        local res = Blocking.download({ url = "https://dav.example.com/a.epub" }, dest)
        Assert.is_true(res.ok)
        Assert.eq(readFile(dest), "DATA")
        Assert.len(net.connected, 2)
        Assert.eq(net.connected[2].family, "v6")
        Assert.eq(net.connected[2].ip, "2001:db8::1")
        Assert.len(net.tls, 1)
        Assert.eq(net.tls[1].sni, "dav.example.com", "SNI 必须传原域名而不是解析出的 IP")
        Assert.is_true(net.tls[1].handshook)
    end)
end

-- 3. 断点续传：206 追加、200 截断重下、416 删旧 .part。
do
    local dest = dir .. "/resume.bin"
    os.remove(dest)
    writeFile(dest .. ".part", "hello")
    local prog = {}
    withFakeHttp({
        {
            code = 206,
            headers = { ["content-range"] = "bytes 5-10/11", ["content-length"] = "6" },
            chunks = { " world" },
        },
    }, function(net)
        local res = Blocking.download({ url = "http://nas.local/r", resume = true }, dest,
            function(info) prog[#prog + 1] = info end)
        Assert.is_true(res.ok)
        Assert.eq(res.code, 206)
        Assert.eq(readFile(dest), "hello world")
        Assert.eq(net.calls[1].headers["range"], "bytes=5-")
        Assert.eq(prog[#prog].total, 11)
    end)

    os.remove(dest)
    writeFile(dest .. ".part", "stale")
    withFakeHttp({
        { code = 200, headers = { ["content-length"] = "3" }, chunks = { "new" } },
    }, function()
        local res = Blocking.download({ url = "http://nas.local/r", resume = true }, dest)
        Assert.is_true(res.ok)
        Assert.eq(readFile(dest), "new")
    end)

    os.remove(dest)
    writeFile(dest .. ".part", "too-long")
    withFakeHttp({
        { code = 416, headers = {}, status = "HTTP/1.1 416 Range Not Satisfiable" },
    }, function()
        local res = Blocking.download({ url = "http://nas.local/r", resume = true }, dest)
        Assert.is_false(res.ok)
        Assert.eq(res.code, 416)
        Assert.is_nil(readFile(dest .. ".part"), "416 必须清理 .part")
    end)
end

-- 4. 302 跳转：跨主机与 https→http 降级都必须剥离 Authorization。
do
    local dest = dir .. "/redir.bin"
    os.remove(dest)
    withFakeHttp({
        { code = 302, headers = { location = "https://cdn.other.test/file.bin" } },
        { code = 200, headers = { ["content-length"] = "2" }, chunks = { "OK" } },
    }, function(net)
        local res = Blocking.download({
            url = "https://origin.test/dl",
            auth_username = "u",
            auth_password = "p",
            allow_redirects = true,
        }, dest)
        Assert.is_true(res.ok)
        Assert.eq(readFile(dest), "OK")
        Assert.not_nil(net.calls[1].headers["authorization"])
        Assert.is_nil(net.calls[2].headers["authorization"], "跨主机跳转不得携带认证头")
    end)

    os.remove(dest)
    withFakeHttp({
        { code = 302, headers = { location = "http://origin.test/plain" } },
        { code = 200, headers = { ["content-length"] = "2" }, chunks = { "OK" } },
    }, function(net)
        local res = Blocking.download({
            url = "https://origin.test/dl",
            auth_username = "u",
            auth_password = "p",
            allow_redirects = true,
        }, dest)
        Assert.is_true(res.ok)
        Assert.is_nil(net.calls[2].headers["authorization"], "https→http 降级跳转不得携带认证头")
    end)
end

-- 5. HTTP 404：结构化返回 code=404 与 headers，非 resume 清理 .part。
do
    local dest = dir .. "/notfound.bin"
    os.remove(dest)
    writeFile(dest .. ".part", "leftover")
    withFakeHttp({
        { code = 404, headers = { ["content-type"] = "text/plain" }, status = "HTTP/1.1 404 Not Found" },
    }, function()
        local res = Blocking.download({ url = "https://dav.example.com/missing" }, dest)
        Assert.is_false(res.ok)
        Assert.eq(res.code, 404)
        Assert.eq(res.headers["content-type"], "text/plain")
        Assert.is_nil(readFile(dest .. ".part"))
    end)
end

-- 6. 代理支持：HTTP 透传 reqt.proxy；HTTPS 先经 http.dns 解析代理建 CONNECT 隧道，再以目标域名做 TLS SNI。
do
    local dest = dir .. "/proxy.bin"
    os.remove(dest)
    withFakeHttp({
        {
            code = 200,
            headers = { ["content-length"] = "2" },
            chunks = { "HI" },
            dns = function(host)
                return { v4 = host == "proxy.local" and "10.9.9.9" or "10.0.0.1" }
            end,
        },
        {
            code = 200,
            headers = { ["content-length"] = "3" },
            chunks = { "TLS" },
            dns = function(host)
                Assert.eq(host, "proxy.local", "HTTPS 代理必须解析代理主机而非直连目标")
                return { v4 = "10.9.9.9" }
            end,
        },
    }, function(net)
        package.loaded["socket.http"].PROXY = "http://user:pass@proxy.local:7890"
        local r1 = Blocking.download({ url = "http://target.test/a.bin" }, dest)
        Assert.is_true(r1.ok)
        Assert.eq(net.calls[1].proxy, "http://user:pass@proxy.local:7890", "HTTP 目标走 socket.http 原生 proxy")
        Assert.eq(package.loaded["socket.http"].PROXY, "http://user:pass@proxy.local:7890", "调用后必须恢复 http.PROXY")

        os.remove(dest)
        local r2 = Blocking.download({ url = "https://secure.test/b.bin" }, dest)
        Assert.is_true(r2.ok)
        Assert.eq(readFile(dest), "TLS")
        Assert.is_nil(net.calls[2].proxy, "HTTPS 隧道不得传 reqt.proxy")
        Assert.eq(net.connected[2].ip, "10.9.9.9", "HTTPS 隧道必须连到 http.dns 解析出的代理 IP")
        Assert.eq(net.connected[2].port, 7890)
        Assert.matches(net.tunnel_sent[1], "^CONNECT secure%.test:443 HTTP/1%.1\r\n")
        Assert.matches(net.tunnel_sent[1], "Proxy%-Authorization: Basic ")
        Assert.eq(net.tls[1].sni, "secure.test", "HTTPS 隧道 TLS SNI 必须是目标域名")
        Assert.eq(package.loaded["socket.http"].PROXY, "http://user:pass@proxy.local:7890")
    end)
end

-- 7. Blocking.upload：流式读文件上传、支持 http.dns 与 HTTPS 代理 CONNECT 隧道、上报进度与回传 body/headers。
do
    local src = dir .. "/upload.epub"
    writeFile(src, "BOOK-CONTENT-12345")
    local prog = {}
    withFakeHttp({
        {
            code = 201,
            headers = { etag = '"abc"' },
            body = "created",
            dns = function(host)
                Assert.eq(host, "proxy.local")
                return { v4 = "10.9.9.9" }
            end,
        },
    }, function(net)
        package.loaded["socket.http"].PROXY = "http://u:p@proxy.local:7890"
        local res = Blocking.upload({
            url = "https://dav.example.com/books/a.epub",
            method = "PUT",
            body_file = src,
            body_size = 18,
            auth_username = "dav",
            auth_password = "sec",
            headers = { ["Content-Type"] = "application/octet-stream" },
        }, function(info) prog[#prog + 1] = info end)
        Assert.is_true(res.ok)
        Assert.eq(res.code, 201)
        Assert.eq(res.body, "created")
        Assert.eq(res.headers.etag, '"abc"')
        Assert.eq(net.calls[1].sent_body, "BOOK-CONTENT-12345")
        Assert.eq(net.calls[1].headers["content-length"], "18")
        Assert.eq(net.calls[1].headers["authorization"], "Basic B64(dav:sec)")
        Assert.matches(net.tunnel_sent[1], "^CONNECT dav%.example%.com:443 HTTP/1%.1\r\n")
        Assert.eq(net.tls[1].sni, "dav.example.com")
        Assert.eq(prog[#prog].bytes, 18)
        Assert.eq(prog[#prog].total, 18)
        Assert.eq(package.loaded["socket.http"].PROXY, "http://u:p@proxy.local:7890")
    end)
end

-- 7b. Blocking.upload：传输成功但 HTTP 非 2xx 与 download 一样 ok = false，code / headers / body 仍带回。
do
    local src = dir .. "/upload.epub"
    withFakeHttp({
        { code = 507, headers = { ["content-type"] = "text/plain" }, body = "insufficient storage" },
        { code = 204, headers = {}, body = "" },
    }, function()
        local res = Blocking.upload({ url = "https://dav.example.com/books/a.epub", method = "PUT", body_file = src })
        Assert.is_false(res.ok, "非 2xx 上传不算成功")
        Assert.eq(res.code, 507)
        Assert.eq(res.err, "HTTP 507")
        Assert.eq(res.body, "insufficient storage")
        Assert.eq(res.headers["content-type"], "text/plain")
        res = Blocking.upload({ url = "https://dav.example.com/books/a.epub", method = "PUT", body_file = src })
        Assert.is_true(res.ok, "204 仍是成功")
        Assert.eq(res.code, 204)
        Assert.is_nil(res.err)
    end)
end

-- 8. 旧内核（socket.http 无 response_headers 钩子）：body 灌进 reqt.sink，
--    降级路径必须照样流式落盘、改名、报错码；206 续传走 append。
do
    local dest = dir .. "/hookless.bin"
    os.remove(dest)
    os.remove(dest .. ".part")
    withFakeHttp({
        { hookless = true, code = 200, headers = { ["content-length"] = "11" },
          chunks = { "hello", " world" } },
    }, function()
        local res = Blocking.download({
            url = "https://dav.example.com/books/hookless.bin",
            timeout = 30,
        }, dest)
        Assert.is_true(res.ok)
        Assert.eq(res.code, 200)
        Assert.eq(readFile(dest), "hello world")
    end)

    -- 非 2xx：从返回值补 code，结构化报错
    os.remove(dest)
    withFakeHttp({
        { hookless = true, code = 404, headers = {}, status = "Not Found", chunks = {} },
    }, function()
        local res = Blocking.download({
            url = "https://dav.example.com/books/missing.bin",
            timeout = 30,
        }, dest)
        Assert.is_true(not res.ok)
        Assert.eq(res.code, 404)
        Assert.eq(res.err, "Not Found")
    end)

    -- 续传：已有 .part 时 206 追加，200 截断重下
    writeFile(dest .. ".part", "hello")
    withFakeHttp({
        { hookless = true, code = 206, headers = { ["content-length"] = "6" },
          chunks = { " world" } },
    }, function()
        local res = Blocking.download({
            url = "https://dav.example.com/books/hookless.bin",
            timeout = 30,
            resume = true,
        }, dest)
        Assert.is_true(res.ok)
        Assert.eq(readFile(dest), "hello world")
    end)
    os.remove(dest)
    os.remove(dest .. ".part")
end
