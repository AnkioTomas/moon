--[[--
AI JSON 解码：剥离 Markdown fence，再解析对象。

@module koplugin.book.ai.json
--]]

require("l10n").apply()

local JSON = require("utils.json")
local Text = require("utils.text")
local logger = require("utils.log")
local _ = require("gettext")

local AiJson = {}

--- 剥离 Markdown fence 后解码 JSON 对象。
---@param content string|nil
---@return table|nil, string|nil
function AiJson.decode(content)
    content = Text.trim(content)
    if content == "" then
        return nil, _("AI 没有返回内容")
    end
    content = content:gsub("^```[%w_%-]*%s*", ""):gsub("%s*```$", "")
    local ok, result = pcall(JSON.decode, content)
    if not ok then
        local first = content:find("{", 1, true)
        local last = content:match(".*()}")
        if first and last and last >= first then
            ok, result = pcall(JSON.decode, content:sub(first, last))
        end
    end
    if not ok or type(result) ~= "table" then
        local s = content:gsub("%s+", " ")
        logger.warn("ai.json: not JSON; err=", tostring(result), "content=", s:sub(1, 200), (#content > 200 and "…" or ""))
        return nil, _("AI 返回的内容无法解析")
    end
    return result
end

return AiJson
