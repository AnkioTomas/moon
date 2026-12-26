--[[-- 月读下书：解得开 WebDAV 就直连，探不到或服务端没这个接口就走原来的中转。 --]]

local Assert = require("support.assert")
local JSON = require("support.json_stub")

local queue = {}

package.loaded["http.request"] = nil
package.loaded["http.cache"] = nil
package.loaded["http.webdav"] = nil
package.loaded["utils.json"] = nil
package.loaded["source.moon.client"] = nil

package.preload["utils.json"] = function()
    return { encode = JSON.encode, decode = JSON.decode }
end
package.preload["http.cache"] = function()
    return {
        fetch = function(_key, _ttl, load, cb) return load(cb) end,
        key = function() return "k" end,
        clear = function() end,
    }
end
package.preload["http.request"] = function()
    return {
        ok = function(code)
            local n = tonumber(code)
            return n ~= nil and n >= 200 and n < 300
        end,
        request = function(req, cb)
            local op = { kind = "request", req = req, cb = cb }
            queue[#queue + 1] = op
            return { cancel = function() op.cancelled = true end }
        end,
        download = function(req, dest, cb)
            local op = { kind = "download", req = req, dest = dest, cb = cb }
            queue[#queue + 1] = op
            return { cancel = function() op.cancelled = true end }
        end,
    }
end

local Client = require("source.moon.client")
local client = Client:new({ base_url = "https://moon.example", token = "Tok-1" })

local IV = "ERERERERERERERER"
local SEALED_DAV = "ziprG+FM5ykYc7WIK2PosCz2vkYDzSW4Z7I6NHDm6xX+BQKbTbSNSrRx39VxLJwshU2R0ZLpRNbedUThDRVZ8k38RFqD0Y47q7rfE4yWQVtLeYmEvEZkiz9GwSvSFegPrWtWXrFU3L0naTAsCxLFcsq4"
local SEALED_LAN = "ziprG+FM5ykYc7WIK2PosCT2pkYDzSW4Z7I6NHDm6xX+BQKbTbSNSrRx39VxLJwshU2R0ZLpRNbedUThDRVZ8k38RFqD0Y47q7rfE4yWQVtLeYmEvEZkiz9GwSvSFegPrWuJLg4xDVDix75MXNIC92qO"

local function grant(sealed)
    return JSON.encode({
        code = 200,
        msg = "success",
        data = { v = 1, iv = IV, data = sealed },
    })
end

local function peek()
    Assert.not_nil(queue[1])
    return queue[1]
end

local function take()
    local op = table.remove(queue, 1)
    Assert.not_nil(op)
    return op
end

---@param res table|nil
---@param err string|nil
---@return table
local function stepRequest(res, err)
    local op = take()
    Assert.eq(op.kind, "request")
    if not op.cancelled then op.cb(res, err) end
    return op
end

---@param ok boolean
---@param err string|nil
---@param res table|nil
---@return table
local function stepDownload(ok, err, res)
    local op = take()
    Assert.eq(op.kind, "download")
    if ok then
        local file = assert(io.open(op.dest, "wb"))
        file:write("epub")
        file:close()
    end
    if not op.cancelled then op.cb(ok, err, res) end
    return op
end

local function start(name)
    queue = {}
    local dest = os.tmpname()
    local result
    local handle = client:downloadBookAsync(name, dest, nil, function(ok, err)
        result = { ok = ok, err = err }
    end)
    return dest, handle, function() return result end
end

-- 探得到：PROPFIND 207 之后从 WebDAV 下，不走月读中转。
local _dest, _handle, result = start("a.epub")
local asked = peek()
Assert.eq(asked.req.method, "GET")
Assert.is_true(asked.req.url:find("/index/book/direct", 1, true) ~= nil)
Assert.is_true(asked.req.url:find("a.epub", 1, true) ~= nil)
stepRequest({ code = 200, body = grant(SEALED_DAV) })
local probe = stepRequest({ code = 207, body = "" })
Assert.eq(probe.req.method, "PROPFIND")
Assert.eq(probe.req.url, "https://dav.example/dav/Apps/Books/a.epub")
Assert.eq(probe.req.auth_username, "user")
Assert.eq(probe.req.auth_password, "secret")
Assert.eq(probe.req.headers.Depth, "0")
local got = stepDownload(true)
Assert.is_true(got.req.url:find("https://dav.example/dav/", 1, true) == 1)
Assert.eq(got.req.auth_password, "secret")
Assert.is_nil(got.req.headers.Authorization)
Assert.eq(result().ok, true)
Assert.eq(#queue, 0)

-- 这台 WebDAV 已经探通过：下一本不再 PROPFIND，直接下。
local _dest2, _handle2, result2 = start("b.epub")
stepRequest({ code = 200, body = grant(SEALED_DAV) })
local again = stepDownload(true)
Assert.is_true(again.req.url:find("https://dav.example/dav/", 1, true) == 1)
Assert.eq(result2().ok, true)
Assert.eq(#queue, 0)

-- 直连下载失败先清掉旧状态；下一本重新探测，确认网络不可达后再缓存失败。
local _dest3, _handle3, result3 = start("c.epub")
stepRequest({ code = 200, body = grant(SEALED_DAV) })
local fell = stepDownload(false, "timeout")
Assert.is_true(fell.req.url:find("dav.example", 1, true) ~= nil)
local proxy = stepDownload(true)
Assert.is_true(proxy.req.url:find("/index/book/file", 1, true) ~= nil)
Assert.is_true(proxy.req.headers.Authorization:find("Bearer Tok-1", 1, true) ~= nil)
Assert.eq(result3().ok, true)

-- 直连失败后的探测无 HTTP 响应，才记成不可达并走中转。
local _dest4, _handle4, result4 = start("d.epub")
stepRequest({ code = 200, body = grant(SEALED_DAV) })
local retry_probe = stepRequest(nil, "timeout")
Assert.eq(retry_probe.req.method, "PROPFIND")
local retry_proxy = stepDownload(true)
Assert.is_true(retry_proxy.req.url:find("/index/book/file", 1, true) ~= nil)
Assert.eq(#queue, 0)
Assert.eq(result4().ok, true)

-- 刚确认不可达：下一本不再探测，直接中转。
local _dest5, _handle5, result5 = start("e.epub")
stepRequest({ code = 200, body = grant(SEALED_DAV) })
local skipped = stepDownload(true)
Assert.is_true(skipped.req.url:find("/index/book/file", 1, true) ~= nil)
Assert.eq(result5().ok, true)

-- 401/403 代表凭据被拒绝，不应把相同 URL 缓存成不可达；下次授权仍应重探。
local _dest6, _handle6, result6 = start("f.epub")
stepRequest({ code = 200, body = grant(SEALED_LAN) })
local rejected = stepRequest({ code = 401, body = "" })
Assert.eq(rejected.req.method, "PROPFIND")
local rejected_proxy = stepDownload(true)
Assert.is_true(rejected_proxy.req.url:find("/index/book/file", 1, true) ~= nil)
Assert.eq(result6().ok, true)

local _dest7, _handle7, result7 = start("g.epub")
stepRequest({ code = 200, body = grant(SEALED_LAN) })
local rechecked = stepRequest({ code = 207, body = "" })
Assert.eq(rechecked.req.method, "PROPFIND")
Assert.is_true(rechecked.req.url:find("lan.example", 1, true) ~= nil)
local lan_direct = stepDownload(true)
Assert.is_true(lan_direct.req.url:find("https://lan.example", 1, true) == 1)
Assert.eq(result7().ok, true)

-- HTTP 已成功但本地落盘失败时也不能把 URL 记为不可达。
local _dest8, _handle8, result8 = start("h.epub")
stepRequest({ code = 200, body = grant(SEALED_LAN) })
local local_fail = stepDownload(false, "write failed", { code = 200 })
Assert.is_true(local_fail.req.url:find("lan.example", 1, true) ~= nil)
local local_proxy = stepDownload(true)
Assert.is_true(local_proxy.req.url:find("/index/book/file", 1, true) ~= nil)
Assert.eq(result8().ok, true)

local _dest9, _handle9, result9 = start("i.epub")
stepRequest({ code = 200, body = grant(SEALED_LAN) })
local local_retry_probe = stepRequest({ code = 207, body = "" })
Assert.eq(local_retry_probe.req.method, "PROPFIND")
local local_retry = stepDownload(true)
Assert.is_true(local_retry.req.url:find("https://lan.example", 1, true) == 1)
Assert.eq(result9().ok, true)

-- 旧服务没有 direct 接口（HTML 404）：仍走中转。
local _dest10, _handle10, result10 = start("j.epub")
stepRequest({ code = 404, body = "<!DOCTYPE html><html>missing</html>" })
local old = stepDownload(true)
Assert.is_true(old.req.url:find("/index/book/file", 1, true) ~= nil)
Assert.eq(result10().ok, true)

-- 信封解不开：中转，不把密文当地址。
local _dest11, _handle11, result11 = start("k.epub")
stepRequest({ code = 200, body = grant("AAAA") })
local bad = stepDownload(true)
Assert.is_true(bad.req.url:find("/index/book/file", 1, true) ~= nil)
Assert.eq(result11().ok, true)

-- 令牌失效：不要再打中转。
require("source.auth").reset()
local _dest12, _handle12, result12 = start("l.epub")
stepRequest({ code = 401, body = "{}" })
Assert.eq(#queue, 0)
Assert.eq(result12().ok, false)
Assert.matches(result12().err, "令牌")

-- 取消停在要信封那一步：回包到了也不再下。
local _dest13, handle13, result13 = start("m.epub")
handle13.cancel()
local dropped = take()
Assert.eq(dropped.kind, "request")
Assert.is_true(dropped.cancelled)
Assert.eq(#queue, 0)
Assert.is_nil(result13())

os.remove(_dest)
os.remove(_dest2)
os.remove(_dest3)
os.remove(_dest4)
os.remove(_dest5)
os.remove(_dest6)
os.remove(_dest7)
os.remove(_dest8)
os.remove(_dest9)
os.remove(_dest10)
os.remove(_dest11)
os.remove(_dest12)
os.remove(_dest13)
