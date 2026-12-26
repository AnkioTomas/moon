--[[--
Book (moon) HTTP 客户端（Bearer Token）

只返回 wire；不做契约字段转换。
网络仅异步：Request.request / Request.download。
下书先向服务端要加密的 WebDAV 参数，设备探得到 WebDAV 就直连下载，探不到或服务端没有这个接口则仍走 /index/book/file。

@module koplugin.book.source.moon.client
--]]

local JSON = require("utils.json")
local logger = require("utils.log")
local Request = require("http.request")
local Header = require("http.request.header")
local Cache = require("http.cache")
local Webdav = require("http.webdav")
local Gcm = require("crypto.gcm")
local Text = require("utils.text")
local _ = require("l10n").get("source.moon")
local T = require("ffi/util").template
local sha2 = require("ffi/sha2")
local md5 = sha2.md5
local Auth = require("source.auth")

--- 直连信封：HMAC-SHA256(key="moon-webdav/v1", msg=小写令牌) → AES-256-GCM，标签在密文末尾。
local DIRECT_INFO = "moon-webdav/v1"
--- 探测失败后这段时间内不再试直连。连得上则本进程一直直连，直到某次下载连不上。
local DIRECT_DOWN_TTL = 10 * 60
local PROBE_XML = [[<?xml version="1.0"?><d:propfind xmlns:d="DAV:"><d:prop><d:resourcetype/></d:prop></d:propfind>]]

---@type table<string, { ok: boolean, at: integer }>
local direct_reach = {}

---@class MoonClient
---@field _cfg { base_url: string|nil, token: string|nil }
local Client = {}
Client.__index = Client

--- 读服务器与令牌。配置表就是 settings 的那张表，同步重读会把缺键清成 nil；
--- nil 与空字符串都是未配置。不把客户端元表安到配置表上，也不回写归一化结果。
---@param self MoonClient
---@return string base_url
---@return string token
local function creds(self)
    local cfg = self._cfg
    local base = cfg and cfg.base_url
    local token = cfg and cfg.token
    if type(base) ~= "string" then base = "" else base = Text.rtrimSlashes(base) end
    if type(token) ~= "string" then token = "" end
    return base, token
end

--- 构造 Moon HTTP 客户端。o 是配置表的引用，之后就地修改（含重读）立刻生效。
---@param o { base_url: string|nil, token: string|nil }|table|nil
---@return MoonClient
function Client:new(o)
    return setmetatable({ _cfg = o or {} }, self)
end

--- 是否已配置服务器与令牌。
---@return boolean
function Client:configured()
    local base, token = creds(self)
    return base ~= "" and token ~= ""
end

--- 拼接 API URL（含 query）。
---@param path string
---@param query table|nil
---@return string|nil, string|nil
function Client:_url(path, query)
    local base, token = creds(self)
    if base == "" or token == "" then
        return nil, _("未配置服务器或令牌")
    end
    local url = base .. path
    if query and next(query) then
        url = url .. "?" .. Text.formEncode(query)
    end
    return url
end

--- 把 filename 编成 Moon 封面路径（分段 percent-encode）。
---@param filename string|nil
---@return string
local function coverPath(filename)
    filename = Text.trimSlashes(filename)
    local parts = {}
    for seg in filename:gmatch("[^/]+") do
        parts[#parts + 1] = Text.urlEncode(seg)
    end
    return "/webdav/" .. table.concat(parts, "/")
end

--- 构造封面 HTTP 请求。
---@param filename string
---@return { url: string, headers: table }|nil, string|nil
function Client:coverRequest(filename)
    if not filename or filename == "" then
        return nil, _("无效文件名")
    end
    local base, token = creds(self)
    if base == "" or token == "" then
        return nil, _("未配置服务器或令牌")
    end
    return {
        url = base .. coverPath(filename),
        headers = {
            ["Authorization"] = "Bearer " .. token,
            ["Accept"] = "*/*",
            ["Connection"] = "close",
        },
    }
end

--- Nonblocking JSON request.
---@param method string
---@param path string
---@param opts table|nil
---@param cb fun(data: table|nil, err: string|nil)
---@return { cancel: fun() }|nil
function Client:_jsonAsync(method, path, opts, cb)
    opts = opts or {}
    local base, token = creds(self)
    local url, cfg_err = self:_url(path, opts.query)
    if not url then return require("source.base").defer(cb, nil, cfg_err) end
    local cache_ttl = opts.cache_ttl or 0
    local cache_key
    if method == "GET" and cache_ttl > 0 then
        local cache_scope = md5(token)
        ---@cast cache_scope string
        cache_key = Cache.key(method, base .. path, opts.query, cache_scope)
    end

    local headers = {
        ["Authorization"] = "Bearer " .. token,
        ["Connection"] = "keep-alive",
        ["Accept"] = "application/json",
    }
    local body
    if opts.body then
        local ok, encoded
        if opts.json then
            ok, encoded = pcall(JSON.encode, opts.body)
            if not ok or type(encoded) ~= "string" then
                return require("source.base").defer(cb, nil, _("JSON 编码失败"))
            end
            headers["Content-Type"] = "application/json"
        else
            encoded = Text.formEncode(opts.body)
            headers["Content-Type"] = "application/x-www-form-urlencoded"
        end
        body = encoded
    end

    --- 传输错误、非 JSON、401 与业务 code≠200 都归一成 done(nil, err)。
    return Cache.fetch(cache_key, cache_ttl, function(done)
        return Request.request({
            url = url,
            method = method,
            headers = headers,
            body = body,
            timeout = require("http.timeout").net(1),
        }, function(res, req_err)
            if req_err then
                logger.info("book HTTP request error:", path, req_err)
                done(nil, req_err)
                return
            end
            local response = assert(res)
            local code = tonumber(response.code)
            if not code then
                done(nil, T(_("请求失败: %1"), tostring(response.code)))
                return
            end
            local raw = Text.stripBom(response.body or "")
            local ok, data = pcall(JSON.decode, raw)
            if not ok or type(data) ~= "table" then
                -- 登录页 / 拦截页等 HTML 原文只进日志：err 会被同步层
                -- 直接 toast 出来，给用户看整页源码没有意义。
                logger.warn("moon non-JSON response", method, path, code, (raw:gsub("%s+", " ")):sub(1, 120))
                done(nil, T(_("响应不是 JSON (HTTP %1)"), tostring(code)))
                return
            end
            -- 长期令牌没有续期接口：401 直接标记失效，由上层引导重新填写令牌。
            if code == 401 or data.code == 401 then
                if data.msg then logger.warn("moon auth expired", data.msg) end
                done(nil, Auth.expire("moon", _("月读令牌无效或已失效，请重新填写")))
                return
            end
            -- 非 2xx 一律失败。服务端 5xx/4xx 的错误页有时也是 JSON 且不带业务
            -- code 字段，只看 data.code 会把它当成功，上报类调用据此清掉脏标记。
            if code < 200 or code >= 300 then
                done(nil, data.msg or T(_("请求失败 (HTTP %1)"), tostring(code)))
                return
            end
            if data.code and data.code ~= 200 then
                done(nil, data.msg or T(_("错误码 %1"), tostring(data.code)))
                return
            end
            -- Auth.ok 会重绘打开着的设置叠层，只在从失效恢复时调。
            if Auth.expired("moon") then Auth.ok("moon") end
            done(data)
        end)
    end, cb)
end

--- 拉取书架列表（缓存 5 分钟）。
---@param query table|nil list API 查询参数（page/page_size/search/series/category）
---@param cb fun(data: table|nil, err: string|nil) 原始 wire 数据
---@return { cancel: fun() }|nil
function Client:listBooksAsync(query, cb)
    return self:_jsonAsync("GET", "/index/book/list", {
        query = query,
        cache_ttl = 5 * 60,
    }, cb)
end

--- 上报阅读统计。
---@param body table|nil 形如 { books, stats, device_id }
---@param cb fun(data: table|nil, err: string|nil)
---@return { cancel: fun() }|nil
function Client:syncStatsAsync(body, cb)
    return self:_jsonAsync("POST", "/index/stats/import", { body = body, json = true }, cb)
end

--- 拉取账户全部阅读事实（不缓存）。
---@param cb fun(data: table|nil, err: string|nil) 原始 wire 数据
---@return { cancel: fun() }|nil
function Client:getStatsAsync(cb)
    return self:_jsonAsync("GET", "/index/stats/daily", nil, cb)
end

--- 上传某本书的注解集合（整本覆盖语义）。
---@param body table|nil 形如 { filename, annotations }
---@param cb fun(data: table|nil, err: string|nil)
---@return { cancel: fun() }|nil
function Client:syncAnnotationsAsync(body, cb)
    return self:_jsonAsync("POST", "/index/stats/annotations", {
        body = body,
        json = true,
    }, cb)
end

--- 拉取某本书的注解集合（不缓存）。
---@param filename string Moon 侧书籍身份，即 stable_id
---@param cb fun(data: table|nil, err: string|nil) 原始 wire 数据
---@return { cancel: fun() }|nil
function Client:getAnnotationsAsync(filename, cb)
    return self:_jsonAsync("GET", "/index/stats/annotations", {
        query = { filename = filename },
    }, cb)
end

--- 拉取某本书的云端阅读进度（不缓存）。
---@param filename string Moon 侧书籍身份，即 stable_id
---@param cb fun(data: table|nil, err: string|nil) 原始 wire 数据
---@return { cancel: fun() }|nil
function Client:getProgressAsync(filename, cb)
    return self:_jsonAsync("GET", "/index/book/progress", {
        query = { filename = filename },
    }, cb)
end

--- 上报阅读进度（表单编码）；成功后作废书架列表缓存。
---@param body table|nil 形如 { filename, frac, spine, page, percent, locator }
---@param cb fun(data: table|nil, err: string|nil)
---@return { cancel: fun() }|nil
function Client:updateProgressAsync(body, cb)
    return self:_jsonAsync("POST", "/index/book/progressUpdate", { body = body }, function(res, err)
        if res then
            Cache.clear("/index/book/list")
        end
        cb(res, err)
    end)
end

--- 按 filename 删除云端原书（表单：filenames=JSON 数组）。
--- 服务端原 delete 只认数字 id；插件身份是 filename，故走 filenames。
---@param filenames string[]
---@param cb fun(data: table|nil, err: string|nil)
---@return { cancel: fun() }|nil
function Client:deleteBooksAsync(filenames, cb)
    return self:_jsonAsync("POST", "/index/book/delete", {
        body = { filenames = JSON.encode(filenames) },
    }, function(res, err)
        if res then
            Cache.clear("/index/book/list")
        end
        cb(res, err)
    end)
end

---@param token string
---@return string
local function directKey(token)
    return sha2.hex_to_bin(sha2.hmac(sha2.sha256, DIRECT_INFO, token:lower()))
end

--- 解开直连信封。格式不对或标签不符返回 nil，调用方改走服务端中转。
---@param token string
---@param data table|nil
---@return { url: string, username: string, password: string, path: string }|nil
local function openDirect(token, data)
    if type(data) ~= "table" or data.v ~= 1 then return nil end
    if type(data.iv) ~= "string" or type(data.data) ~= "string" then return nil end
    local plain = Gcm.decrypt(directKey(token), Text.base64Decode(data.iv), "", Text.base64Decode(data.data))
    if not plain then return nil end
    local ok, creds = pcall(JSON.decode, plain)
    if not ok or type(creds) ~= "table" then return nil end
    if type(creds.url) ~= "string" or creds.url == "" then return nil end
    if type(creds.path) ~= "string" or creds.path == "" then return nil end
    if type(creds.username) ~= "string" then creds.username = "" end
    if type(creds.password) ~= "string" then creds.password = "" end
    return creds
end

--- true 直连、false 本段时间内不试、nil 还没探过。
---@param url string
---@return boolean|nil
local function directKnown(url)
    local row = direct_reach[url]
    if not row then return nil end
    if row.ok or os.time() - row.at < DIRECT_DOWN_TTL then return row.ok end
    direct_reach[url] = nil
    return nil
end

---@param url string
---@param up boolean
local function directRemember(url, up)
    direct_reach[url] = { ok = up, at = os.time() }
end

--- Download without blocking the UI on LuaSocket.
--- 能直连 WebDAV 就直连；服务端没升级、解密失败、或设备探不到 WebDAV，都回退到 /index/book/file。
---@param filename string
---@param dest string
---@param on_progress fun(bytes: number, total: number|nil)|nil
---@param cb fun(ok: boolean, err: string|nil)
---@return { cancel: fun() }|nil
function Client:downloadBookAsync(filename, dest, on_progress, cb)
    local token = select(2, creds(self))
    local file_url, cfg_err = self:_url("/index/book/file", { filename = filename })
    if not file_url then return require("source.base").defer(cb, false, cfg_err) end

    local cancelled = false
    local live
    local function arm(job)
        live = job
        if cancelled and job and job.cancel then job.cancel() end
        return job
    end

    local function finish(ok, err)
        if cancelled then return end
        if not ok then
            cb(false, err)
            return
        end
        local attr = require("libs/libkoreader-lfs").attributes(dest)
        if not attr or not attr.size or attr.size <= 0 then
            os.remove(dest)
            cb(false, _("下载文件为空"))
            return
        end
        cb(true)
    end

    local function viaServer()
        if cancelled then return end
        os.remove(dest)
        arm(Request.download({
            url = file_url,
            method = "GET",
            headers = {
                ["Authorization"] = "Bearer " .. token,
                ["Connection"] = "close",
                ["Accept"] = "*/*",
            },
            timeout = require("http.timeout").net(4),
            background = true,
            on_progress = on_progress,
        }, dest, finish))
    end

    local function viaWebdav(creds)
        if cancelled then return end
        local dav = Webdav.new({
            url = creds.url,
            username = creds.username,
            password = creds.password,
        })
        arm(dav:getAsync(creds.path, dest, { on_progress = on_progress, background = true }, function(ok, err, code)
            if cancelled then return end
            if ok then
                finish(true)
                return
            end
            if not code or code == 401 or code == 403 then
                direct_reach[creds.url] = nil
            end
            logger.info("moon direct download fallback", code or err)
            viaServer()
        end))
    end

    local function probe(creds)
        local known = directKnown(creds.url)
        if known == false then
            viaServer()
            return
        end
        if known == true then
            viaWebdav(creds)
            return
        end
        local dav = Webdav.new({
            url = creds.url,
            username = creds.username,
            password = creds.password,
        })
        arm(Request.request({
            url = dav:join(creds.path),
            method = "PROPFIND",
            headers = Header.forRequest({
                Depth = "0",
                ["Content-Type"] = "application/xml",
            }),
            body = PROBE_XML,
            auth_username = creds.username,
            auth_password = creds.password,
            timeout = require("http.timeout").net(0.5),
            connect_timeout = require("http.timeout").net(1 / 3),
        }, function(res, err)
            if cancelled then return end
            local code = res and tonumber(res.code)
            if not code then
                directRemember(creds.url, false)
                logger.info("moon webdav unreachable", err)
                viaServer()
                return
            end
            if code == 401 or code == 403 then
                logger.info("moon webdav rejected", code)
                viaServer()
                return
            end
            directRemember(creds.url, true)
            if code >= 200 and code < 300 then
                viaWebdav(creds)
                return
            end
            logger.info("moon webdav file missing", code)
            viaServer()
        end))
    end

    arm(self:_jsonAsync("GET", "/index/book/direct", {
        query = { filename = filename },
    }, function(data, err)
        if cancelled then return end
        if not data then
            if Auth.expired("moon") then
                cb(false, err)
                return
            end
            logger.info("moon direct grant unavailable", err)
            viaServer()
            return
        end
        local creds = openDirect(token, data.data)
        if not creds then
            logger.info("moon direct grant undecryptable")
            viaServer()
            return
        end
        probe(creds)
    end))

    return {
        cancel = function()
            cancelled = true
            if live and live.cancel then live.cancel() end
        end,
    }
end

return Client
