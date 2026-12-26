--[[--
Edge 翻译传输：语言码、解析、项目 HTTP 请求。
@module tests.features.translate.edge_spec
--]]
---@diagnostic disable: undefined-field, missing-fields, redundant-parameter, missing-parameter, inject-field, assign-type-mismatch, param-type-mismatch, cast-type-mismatch, return-type-mismatch, cast-local-type

local Assert = require("support.assert")

local encoded
package.preload["utils.json"] = function()
    local decode = setmetatable({ simple = true }, {
        __call = function(_, content)
            if type(content) == "string" and content:find('"language":"en"') then
                return {
                    {
                        translations = { { text = "你好" } },
                        detectedLanguage = { language = "en" },
                    },
                }
            end
            return {
                { translations = { { text = "你好" } } },
            }
        end,
    })
    return {
        encode = function(value)
            encoded = value
            return '["Hello"]'
        end,
        decode = decode,
    }
end

package.preload["logger"] = function()
    return { dbg = function() end, warn = function() end }
end

local Edge = require("features.translate.edge")
Assert.is_nil(Edge.install)
Assert.is_nil(Edge.showTranslation)

Assert.eq(Edge.languageCode("auto"), "")
Assert.eq(Edge.languageCode("zh"), "zh-Hans")
Assert.eq(Edge.languageCode("zh_cn"), "zh-Hans")
Assert.eq(Edge.languageCode("zh-CN"), "zh-Hans")
Assert.eq(Edge.languageCode("zh_TW"), "zh-Hant")
Assert.eq(Edge.languageCode("en"), "en")

local translated, detected_lang = Edge.parseList({
    {
        translations = { { text = "你好" } },
        detectedLanguage = { language = "zh-Hans" },
    },
    { translations = { { text = "世界" } } },
})
Assert.eq(table.concat(translated, "|"), "你好|世界")
Assert.eq(detected_lang, "zh-Hans")
Assert.is_nil(Edge.parseList({}))
Assert.is_nil(Edge.parseList({ 1 }))
Assert.is_nil(Edge.parseList({ { translations = {} } }))

local request_url, request_body, request_opts
package.preload["http.request"] = function()
    return {
        post = function(url, body, opts, callback)
            request_url, request_body, request_opts = url, body, opts
            callback('[{"translations":[{"text":"你好"}],"detectedLanguage":{"language":"en"}}]')
            return { cancel = function() end }
        end,
    }
end

local result, result_lang, result_err
local job = Edge.translateAsync("Hello", "zh_cn", "en", function(value, lang, err)
    result, result_lang, result_err = value, lang, err
end)
Assert.eq(encoded[1], "Hello")
Assert.eq(request_url,
    "https://edge.microsoft.com/translate/translatetext?from=en&to=zh-Hans&isEnterpriseClient=false")
Assert.eq(request_body, '["Hello"]')
Assert.eq(request_opts.content_type, "application/json")
Assert.eq(request_opts.connect_timeout, 60)
Assert.eq(request_opts.timeout, 120)
Assert.eq(result, "你好")
Assert.eq(result_lang, "en")
Assert.is_nil(result_err)
Assert.is_true(type(job.cancel) == "function")

-- 批量：逐条返回；条数和请求对不上整批算失败（不能错位插进书里）。
local list = Edge.parseList({ { translations = { { text = "一" } } }, { translations = { { text = "二" } } } })
Assert.eq(table.concat(list, "|"), "一|二")
local batch, batch_err
Edge.translateListAsync({ "One", "Two" }, "zh", nil, function(value, _lang, err)
    batch, batch_err = value, err
end)
Assert.eq(encoded[2], "Two")
Assert.matches(request_url, "%?from=&to=zh%-Hans&")
Assert.is_nil(batch)
Assert.eq(batch_err, "invalid translation response")
