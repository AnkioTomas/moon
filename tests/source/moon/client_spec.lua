---@diagnostic disable: undefined-field, missing-fields, redundant-parameter, missing-parameter, inject-field, assign-type-mismatch, param-type-mismatch, cast-type-mismatch, return-type-mismatch, cast-local-type

--[[-- moon client 的回包判定：HTTP 状态码与业务 code 都要算。 --]]

local Assert = require("support.assert")

local response
local cache_keys = {}
package.preload["http.request"] = function()
    return {
        request = function(_req, cb)
            cb(response.res, response.err)
            return { cancel = function() end }
        end,
        download = function() return { cancel = function() end } end,
    }
end
package.preload["http.cache"] = function()
    return {
        key = function(...)
            cache_keys[#cache_keys + 1] = { ... }
            return "cache-" .. #cache_keys
        end,
        fetch = function(_key, _ttl, load, cb) return load(cb) end,
    }
end
-- 环境里的 json 是桩，decode 不真解析：这里按 body 字面量查表返回
local decoded = {
    ['{"code":200,"data":{"ok":true}}'] = { code = 200, data = { ok = true } },
    ['{"code":500,"msg":"服务器炸了"}'] = { code = 500, msg = "服务器炸了" },
    ['{"error":"bad gateway"}'] = { error = "bad gateway" },
    ["{}"] = {},
}
package.preload["utils.json"] = function()
    return {
        encode = function() return "{}" end,
        decode = function(raw)
            local value = decoded[raw]
            if value == nil then error("unexpected body: " .. tostring(raw)) end
            return value
        end,
    }
end
package.loaded["utils.json"] = nil
package.loaded["http.request"] = nil
package.loaded["http.cache"] = nil
package.loaded["source.moon.client"] = nil

local Client = require("source.moon.client")
local client = Client:new({ base_url = "https://example.com", token = "t" })

---@param res table|nil
---@param err string|nil
---@return table|nil, string|nil
local function post(res, err)
    response = { res = res, err = err }
    local out_data, out_err
    client:_jsonAsync("POST", "/api/report", { body = { a = 1 } }, function(data, e)
        out_data, out_err = data, e
    end)
    return out_data, out_err
end

-- 正常路径
local data, data_err = post({ code = 200, body = '{"code":200,"data":{"ok":true}}' })
Assert.is_nil(data_err)
Assert.eq(data.code, 200)

-- 业务 code 非 200
local _d, err = post({ code = 200, body = '{"code":500,"msg":"服务器炸了"}' })
Assert.is_nil(_d)
Assert.eq(err, "服务器炸了")

-- HTTP 5xx 但回包是不带业务 code 的 JSON：以前会被当成功，
-- 上报类调用据此清掉脏标记，数据静默丢失。
local d2, err2 = post({ code = 502, body = '{"error":"bad gateway"}' })
Assert.is_nil(d2, "非 2xx 不能算成功")
Assert.matches(err2, "502")

-- HTTP 404 + 空 JSON 对象同理
local d3, err3 = post({ code = 404, body = "{}" })
Assert.is_nil(d3)
Assert.matches(err3, "404")

-- 401 仍走令牌失效分支
local d4, err4 = post({ code = 401, body = "{}" })
Assert.is_nil(d4)
Assert.matches(err4, "令牌")
Assert.is_true(require("source.auth").expired("moon"), "401 标记登录失效")
-- 成功请求清掉失效标记
response = { res = { code = 200, body = "{}" } }
client:_jsonAsync("POST", "/x", nil, function() end)
Assert.is_false(require("source.auth").expired("moon"))

-- 非 JSON 回包（服务端重定向到登录页时返回整页 HTML）：错误只给短句，
-- HTML 原文不得进 err——同步层会把它直接 toast 出来；细节只进日志。
local d6, err6 = post({ code = 200, body = "<!DOCTYPE html><html><title>login</title></html>" })
Assert.is_nil(d6)
Assert.eq(err6, "响应不是 JSON (HTTP 200)")
Assert.is_nil(err6:find("<"), "err 不能夹带回包原文")

-- 传输失败
local d5, err5 = post(nil, "timeout")
Assert.is_nil(d5)
Assert.eq(err5, "timeout")

-- GET 缓存必须按令牌隔离，但缓存键中不能落明文令牌。
response = { res = { code = 200, body = "{}" } }
client:_jsonAsync("GET", "/api/private", { cache_ttl = 60 }, function() end)
client._cfg.token = "another-token"
client:_jsonAsync("GET", "/api/private", { cache_ttl = 60 }, function() end)
Assert.eq(#cache_keys, 2)
Assert.not_nil(cache_keys[1][4])
Assert.not_nil(cache_keys[2][4])
Assert.is_true(cache_keys[1][4] ~= cache_keys[2][4])
Assert.is_true(cache_keys[1][4] ~= "t")
Assert.is_true(cache_keys[2][4] ~= "another-token")

-- 地址缺键（nil）但令牌还在：不能当成已配置去拼接 URL。
-- 配置表被同步重读时会把缺的键清掉，以前这里直接崩在 base_url .. path。
local bare_cfg = { token = "t" }
local bare = Client:new(bare_cfg)
Assert.is_false(bare:configured())
Assert.is_nil(getmetatable(bare_cfg))
Assert.is_nil(bare_cfg.base_url)
local bare_url, bare_err = bare:_url("/index/stats/daily")
Assert.is_nil(bare_url)
Assert.eq(bare_err, "未配置服务器或令牌")
bare_cfg.base_url = "https://example.com/"
Assert.is_true(bare:configured())
local live_url = bare:_url("/index/stats/daily")
Assert.eq(live_url, "https://example.com/index/stats/daily")
bare_cfg.base_url = nil
Assert.is_false(bare:configured())
