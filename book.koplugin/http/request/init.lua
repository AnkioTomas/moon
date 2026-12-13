--[[--
HTTP 请求原语（Turbo，非阻塞，唯一网络栈）：回调 + `{ cancel }`。

禁止 luasocket / socket.http / socketutil 超时路径。清缓存用 `http.cache` 的 `Cache.clear`。

入口只查网卡（NetworkMgr:isConnected），禁用 isOnline（UI 线程同步解析 DNS）。
GET 的 cache_ttl > 0 走 http 缓存表（带 auth_username 时按用户隔离）；自己解析回包的客户端用
Cache.fetch(key, ttl, load, cb) 缓存解码结果，别手写「读缓存 → 请求 → 写缓存」。
回调 cb(body, err, res)：成功 body 为字符串；状态码 / 响应头看 res。取消后不回调。
句柄约定：回调可能在调用返回前同步触发（命中缓存、当场失败），调用方别在调用返回后
无条件把返回值写回自己的句柄字段，否则会用过期句柄覆盖回调里已发起的新请求，取消就停不掉在途请求。
日志里的 URL 剥掉 query / fragment / userinfo。仓库资源下载走 http.github（多镜像回落）。

@module koplugin.book.http.request
--]]

--- 可取消异步句柄（HTTP / Job / 源 Async）
---@class CancelHandle
---@field cancel fun(self: CancelHandle|nil)|fun()

--- get/post 第二参。url 是第一参，这里不准带。
---@class HttpRequestOpts
---@field headers table|nil
---@field timeout number|nil 请求超时秒
---@field connect_timeout number|nil 默认「网络超时」× 2/3（缺省 20）
---@field allow_redirects boolean|nil 显式 true 才跟 301/302
---@field jar CookieJar|nil 进程内 Cookie 罐：自动带 Cookie（headers 里已写 Cookie 则不覆盖），回包 Set-Cookie 自动收进去
---@field auth_username string|nil
---@field auth_password string|nil
---@field accept string|nil get/post 默认 Accept
---@field content_type string|nil POST body 的 Content-Type
---@field on_progress fun(bytes: number, total: number|nil)|nil 仅 download；total 取自 Content-Length
---@field resume boolean|nil 仅 download：失败保留 .part，下次带 Range 续传；服务器回 200 时自动重下
---@field background boolean|nil download / body_file 上传：true 时 Job 子进程阻塞读写（大文件），不卡 UI 线程
---@field cache_ttl number|nil 仅 GET；>0 时走 http.cache，秒（按 auth_username 隔离）
---@field stale_on_error boolean|nil 仅 GET；缓存未命中且请求失败时回落磁盘上的过期条目

--- request / stream / download：一张表，必须带 url。
---@class HttpRequest : HttpRequestOpts
---@field url string
---@field method string|nil 默认 GET
---@field body string|nil
---@field body_file string|nil 从该文件分块流式发送（配 body_size），不把整文件读进内存；与 body 互斥
---@field body_size number|nil body_file 的字节数，写进 Content-Length
---@field proxy string|nil 仅 request：明文 HTTP 代理，覆盖 KOReader 设置（设置页实测用）

--- 未完成的请求句柄。cancel 幂等。
---@class HttpJob : CancelHandle

--- Request.stream 的增量回调。
---@class HttpStreamHandlers
---@field on_headers fun(code: any, headers: any)|nil
---@field on_data fun(chunk: string)|nil
---@field on_done fun(err: any)|nil err 为 nil 表示收完

local Cache = require("http.cache")
local Fetch = require("http.request.fetch")
local Header = require("http.request.header")
local Stream = require("http.request.stream")
local Turbo = require("http.turbo")
local logger = require("utils.log")
local T = require("ffi/util").template
local _ = require("gettext")

---@class Request
local Request = {}

--- HTTP 2xx（含 WebDAV 207）
Request.ok = Fetch.ok
--- 流式 HTTP：body 到达即 on_data，结束时 on_done(err)。
Request.stream = Stream.open

--- 读单个响应头（大小写不敏感）。兼容 Turbo HTTPHeaders 与普通 table。
---@param res table|nil
---@param name string
function Request.header(res, name)
    local headers = res and res.headers
    if not headers then
        return nil
    end
    if type(headers.get) == "function" then
        return (headers:get(name, true))
    end
    return Fetch.getHeader(headers, name)
end

--- 读同名响应头的全部值（大小写不敏感），总返回数组。
--- Turbo HTTPHeaders 直接遍历 _fields；普通 table 的值可能是数组或合并后的一行。
--- Set-Cookie 被合并成一行时按 Header.splitSetCookie 拆开。
---@param res table|nil
---@param name string
---@return string[]
function Request.headerAll(res, name)
    local headers = res and res.headers
    local raw = {}
    if type(headers) == "table" then
        local lower = name:lower()
        if type(headers._fields) == "table" then
            for _idx, field in ipairs(headers._fields) do
                if type(field) == "table" and type(field[1]) == "string" and field[1]:lower() == lower then
                    raw[#raw + 1] = field[2]
                end
            end
        elseif type(headers.get) == "function" then
            raw[1] = headers:get(name, true)
        else
            for key, value in pairs(headers) do
                if type(key) == "string" and key:lower() == lower then raw[#raw + 1] = value end
            end
        end
    end
    local out = {}
    local split = name:lower() == "set-cookie" and require("http.request.header").splitSetCookie
    local function add(value)
        if type(value) == "table" then
            for _idx, v in ipairs(value) do add(v) end
        elseif type(value) == "string" and value ~= "" then
            if split then
                for _idx, v in ipairs(split(value)) do out[#out + 1] = v end
            else
                out[#out + 1] = value
            end
        end
    end
    for _idx, value in ipairs(raw) do add(value) end
    return out
end

--- 非阻塞 HTTP。err 非 nil 时不要信任 res.body。
---@param opts HttpRequest
---@param cb fun(res: table|nil, err: any)
---@return HttpJob
function Request.request(opts, cb)
    local jar, jar_seq = opts.jar, opts.jar and opts.jar.seq
    if jar then
        local explicit = false
        for key in pairs(opts.headers or {}) do
            if key:lower() == "cookie" then explicit = true end
        end
        local cookie = not explicit and jar:header(opts.url)
        if cookie then
            local copied = {}
            for key, value in pairs(opts) do copied[key] = value end
            copied.headers = Header.merge({ Cookie = cookie }, opts.headers)
            opts = copied
        end
    end
    -- 重任务文件上传：Job 子进程阻塞流式发送（复用 socket.http + http.dns + http.proxy），不卡 UI。
    if opts.background and opts.body_file then
        if not opts.url:find("^http://127%.0%.0%.1[:/]") and not require("ui/network/manager"):isConnected() then
            return Fetch.fail("http callback", cb, nil, _("网络不可用，请先连接 Wi-Fi"))
        end
        local state = { cancelled = false }
        local target = opts.body_file:match("([^/]+)$") or opts.body_file
        local idle = tonumber(opts.timeout) or require("http.timeout").net(10)
        logger.dbg("book.http upload background", target, Fetch.safeUrl(opts.url))
        local job = require("workers.job").run(function(progress)
            return require("http.request.blocking").upload(opts, progress, idle)
        end, {
            name = "http.upload." .. target,
            kind = "medium",
            timeout = idle + 60,
            idle_timeout = true,
            on_progress = opts.on_progress and function(info)
                if not state.cancelled then opts.on_progress(info.bytes, info.total) end
            end or nil,
            on_done = function(result)
                if state.cancelled then return end
                -- 服务器回了状态码（含非 2xx）就把 { code, headers, body } 交给调用方，由调用方看 code；
                -- 只有传输层失败才 cb(nil, err)。这样 Blocking.upload 把非 2xx 记为 ok = false 后，
                -- WebDAV 仍拿得到状态码（区分传输失败与服务器拒绝），relay 仍读得到错误响应体。
                if result and (result.ok or result.code ~= nil) then
                    local res = { code = result.code, headers = result.headers, body = result.body }
                    if jar then jar:absorb(opts.url, Request.headerAll(res, "Set-Cookie"), jar_seq) end
                    cb(res, nil)
                    return
                end
                cb(nil, (result and result.err) or "upload failed")
            end,
            on_failed = function(err)
                if not state.cancelled then cb(nil, err) end
            end,
        })
        return Fetch.job(state, function()
            if job and job.cancel then job:cancel() end
        end)
    end
    local ctx, begin_err = Fetch.begin(opts, "book.http")
    if not ctx then
        return Fetch.fail("http callback", cb, nil, begin_err)
    end
    local state = { cancelled = false, done = false }

    --- 先回调再 release，连环请求不会把泵拆了又装；回调经 guard，抛错也一定 release。
    ---@param res table|nil
    local function settle(res, err)
        if state.done then
            return
        end
        state.done = true
        Fetch.closeBody(state.client)
        state.client = nil
        if jar and res and not state.cancelled then
            jar:absorb(opts.url, Request.headerAll(res, "Set-Cookie"), jar_seq)
        end
        Fetch.log(ctx, err or (state.cancelled and "cancelled"), "status", res and res.code or "-",
            "bytes", res and type(res.body) == "string" and #res.body or 0)
        if not state.cancelled then
            Fetch.call("http callback", cb, res, err)
        end
        Turbo.release()
    end

    ctx.loop:add_callback(function()
        if state.cancelled then
            settle()
            return
        end
        local client, client_err = Turbo.client(opts.proxy)
        if not client then
            settle(nil, client_err)
            return
        end
        state.client = client
        if opts.body_file then
            local file, open_err = io.open(opts.body_file, "rb")
            if not file then
                settle(nil, open_err)
                return
            end
            Fetch.streamBody(client, file)
        end
        local fetched, future = pcall(client.fetch, client, opts.url, Fetch.options(opts, 1))
        if not fetched then
            settle(nil, future)
            return
        end
        local res = coroutine.yield(future)
        settle(res, Fetch.responseError(res))
    end)

    return Fetch.job(state, function()
        Fetch.close(state.client)
        settle()
    end)
end

--- GET / POST 共用：成功 cb(body, nil, res)，失败 cb(nil, err, res)。
--- GET 且 cache_ttl>0 时先读 http.cache，命中只回 cb(body) 不触网；成功才写入。
---@param method string
---@param url string
---@param body string|nil
---@param opts HttpRequestOpts|nil
---@param cb fun(body: string|nil, err: any, res: table|nil)
---@return HttpJob
local function send(method, url, body, opts, cb)
    opts = opts or {}
    local cache_ttl = method == "GET" and opts.cache_ttl or 0
    local cache_key = cache_ttl > 0 and Cache.key(method, url, nil, opts.auth_username) or nil
    local headers = Header.forRequest(opts.headers, opts.accept)
    if method == "POST" and body ~= nil then
        headers["Content-Type"] = opts.content_type
            or headers["Content-Type"]
            or "application/x-www-form-urlencoded"
    end
    local req = { url = url, method = method, body = body, headers = headers }
    for key, value in pairs(opts) do
        if req[key] == nil then req[key] = value end
    end
    return Cache.fetch(cache_key, cache_ttl, function(done)
        return Request.request(req, function(res, err)
            if err then
                done(nil, err, res)
            elseif not Request.ok(res.code) then
                done(nil, T(_("HTTP %1"), tostring(res.code)), res)
            else
                done(res.body or "", nil, res)
            end
        end)
    end, cb, { stale_on_error = opts.stale_on_error })
end

--- GET。成功 cb(body, nil, res)，失败 cb(nil, err, res)。
---@param url string
---@param opts HttpRequestOpts|nil
---@param cb fun(body: string|nil, err: any, res: table|nil)
---@return HttpJob
function Request.get(url, opts, cb)
    return send("GET", url, nil, opts, cb)
end

--- POST。成功 cb(body, nil, res)，失败 cb(nil, err, res)。
---@param url string
---@param body string|nil
---@param opts HttpRequestOpts|nil
---@param cb fun(body: string|nil, err: any, res: table|nil)
---@return HttpJob
function Request.post(url, body, opts, cb)
    return send("POST", url, body, opts, cb)
end

--- 下载到 dest：默认 turbo 流式（UI 泵）；opts.background 时 Job 子进程阻塞落盘。
--- 写入 dest.part，成功后原子改名。取消时 turbo 路径回 on_done("cancelled")；
--- background 路径杀子进程，.part 按 resume 决定去留。
--- opts.resume：失败保留 .part，下次带 Range 从已有字节续传；服务器不支持 Range
--- 回 200 时截断重下，调用方无感。
---@param opts HttpRequest 可带 on_progress / resume / background
---@param dest string
---@param cb fun(ok: boolean, err: any, res: table|nil)
---@return HttpJob
function Request.download(opts, dest, cb)
    local state = { cancelled = false }
    local tmp = dest .. ".part"
    local target = dest:match("([^/]+)$") or dest
    local written, total = 0, nil
    local response = {}
    local stream_job, write_err
    logger.dbg("book.http download start", target, Fetch.safeUrl(opts.url),
        opts.background and "background" or "turbo")

    -- 重任务：子进程阻塞落盘（复用 socket.http + http.dns + http.proxy），主进程只收 progress，不阻塞 UI。
    if opts.background then
        logger.info("book.http download background", target, Fetch.safeUrl(opts.url))
        if not opts.url:find("^http://127%.0%.0%.1[:/]") and not require("ui/network/manager"):isConnected() then
            return Fetch.fail("http download", cb, false, _("网络不可用，请先连接 Wi-Fi"), nil)
        end
        local Job = require("workers.job")
        local idle = tonumber(opts.timeout) or require("http.timeout").net(10)
        local job
        job = Job.run(function(progress)
            return require("http.request.blocking").download(opts, dest, progress, idle)
        end, {
            name = "http.download." .. target,
            -- medium：2s 收一次 progress，大文件进度条不至于假死。
            kind = "medium",
            -- 子进程内 socket 管网络空闲超时，父进程 idle_timeout 兜底 FUSE/DNS 假死。
            timeout = idle + 60,
            idle_timeout = true,
            on_progress = function(info)
                if state.cancelled then return end
                written = info.bytes
                if info.total ~= nil then total = info.total end
                if opts.on_progress then opts.on_progress(written, total) end
            end,
            on_done = function(result)
                if state.cancelled then return end
                response.code = result and result.code
                response.headers = result and result.headers
                if result and result.ok then
                    written = result.bytes or written
                    logger.dbg("book.http download done", target, "ok", "bytes", written)
                    cb(true, nil, response)
                    return
                end
                local err = (result and result.err) or "download failed"
                logger.dbg("book.http download done", target, "error=" .. tostring(err))
                cb(false, err, response)
            end,
            on_failed = function(err)
                if state.cancelled then return end
                if not opts.resume then os.remove(tmp) end
                logger.dbg("book.http download done", target, "error=" .. tostring(err))
                cb(false, err, response)
            end,
            on_cancelled = function()
                if not opts.resume then os.remove(tmp) end
                logger.dbg("book.http download cancel", target)
            end,
        })
        return Fetch.job(state, function()
            if job and job.cancel then job:cancel() end
        end)
    end

    ---@param ok boolean
    ---@param res table|nil
    local function done(ok, err, res)
        if state.cancelled then return end
        logger.dbg("book.http download done", target, ok and "ok" or ("error=" .. tostring(err)))
        cb(ok, err, res)
    end

    -- 续传起点只能在发请求前定：已有 .part 多大就从哪续；能不能续要等响应头（206/200）才知道。
    local resume_from = 0
    if opts.resume then
        local probe = io.open(tmp, "rb")
        if probe then
            resume_from = probe:seek("end") or 0
            probe:close()
        end
    end
    local req_opts = opts
    if resume_from > 0 then
        local copied = {}
        for key, value in pairs(opts) do copied[key] = value end
        local headers = {}
        for key, value in pairs(opts.headers or {}) do headers[key] = value end
        headers.Range = "bytes=" .. resume_from .. "-"
        copied.headers = headers
        req_opts = copied
        logger.dbg("book.http download resume", target, resume_from)
    end

    -- 文件推迟到响应头再开：206 追加、其余截断，打开模式由服务器是否认 Range 决定。
    local file
    -- Kindle /mnt/us 是慢 FUSE：turbo 回调在 UI 线程，17KB 一块 write 会把主循环卡死甚至拖死整机。
    -- 攒到 FLUSH 再落盘；进度按已接收字节报，不按已 fflush。
    local FLUSH = 512 * 1024
    local pending, pending_n = {}, 0

    --- 已注定失败（超限/写盘错）就立刻断流，不再白拉剩余 body；on_done 仍会收口。
    ---@param reason string
    local function abort(reason)
        write_err = reason
        pending, pending_n = {}, 0
        if stream_job then stream_job:cancel() end
    end

    ---@return boolean ok
    local function flush()
        if pending_n == 0 or not file then return true end
        local blob = table.concat(pending)
        pending, pending_n = {}, 0
        local ok, err = file:write(blob)
        if not ok then
            abort(err)
            return false
        end
        return true
    end

    stream_job = Request.stream(req_opts, {
        on_headers = function(code, headers)
            response.code = code
            response.headers = headers
            local header_view = { headers = headers }
            local length = tonumber((Request.header(header_view, "Content-Length")))
            if resume_from > 0 and tonumber(code) == 416 then
                -- .part 已不短于远端文件（上次写完没落位 / 远端变短）：这份续不动，删掉下次全量。
                os.remove(tmp)
                abort("HTTP 416")
                return
            end
            local append = false
            if resume_from > 0 and tonumber(code) == 206 then
                local range = Request.header(header_view, "Content-Range")
                local start = range and tonumber(range:match("^bytes%s+(%d+)%-"))
                if start and start ~= resume_from then
                    -- 服务器给的偏移跟本地对不上，追加必坏文件；留 .part 换下一次尝试。
                    abort("download range mismatch: " .. start .. "/" .. resume_from)
                    return
                end
                append = true
                written = resume_from
                total = (range and tonumber(range:match("/(%d+)%s*$")))
                    or (length and resume_from + length or nil)
            else
                total = length
            end
            local open_err
            file, open_err = io.open(tmp, append and "ab" or "wb")
            if not file then
                abort(open_err)
                return
            end
        end,
        on_data = function(chunk)
            if write_err or not file or not Request.ok(response.code) then return end
            pending[#pending + 1] = chunk
            pending_n = pending_n + #chunk
            written = written + #chunk
            if pending_n >= FLUSH and not flush() then return end
            if opts.on_progress then opts.on_progress(written, total) end
        end,
        on_done = function(err)
            if not write_err and file and (not err or opts.resume) then flush() end
            local closed, close_err
            if file then closed, close_err = file:close() end
            err = write_err or err or (not closed and close_err) or nil
            -- 连接中途断开时 turbo 未必报错：按 Content-Length 校验，半截包不落位（压缩传输时长度不可比）。
            if not err and total and written < total and not Request.header(response, "Content-Encoding") then
                err = "download incomplete: " .. written .. "/" .. total
            end
            local moved, rename_err
            if not err then moved, rename_err = os.rename(tmp, dest) end
            if not moved then
                if not opts.resume then os.remove(tmp) end
                return done(false, err or rename_err, response)
            end
            done(true, nil, response)
        end,
    })

    return Fetch.job(state, function()
        logger.dbg("book.http download cancel", target)
        stream_job:cancel()
    end)
end

--- 生成随机 User-Agent（刮削 / 伪装浏览器用）。
---@return string
function Request.randomUA()
    local uas = {
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36",
        "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36",
        "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36",
    }
    return uas[math.random(#uas)]
end

--- 生成随机 IP（X-Forwarded-For）。
---@return string
function Request.randomIP()
    return string.format("%d.%d.%d.%d", math.random(1, 223), math.random(0, 255),
        math.random(0, 255), math.random(1, 254))
end

return Request
