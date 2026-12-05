--[[--
网页协议书源的 User-Agent 选择。

每个源在 settings/<id>.lua 里存 `user_agent`（预设键或 "custom"）和 `user_agent_custom`；
没选就用源自己的默认 UA。源的 client 在拼请求头时调 `UserAgent.get(source_id, default)`。
只给「本来就伪装成浏览器」的网页协议源用；App 协议、与 Cookie / 签名绑死的 UA 不要接。

@module koplugin.book.http.user_agent
--]]

local UserAgent = {}

---@class UserAgentPreset
---@field key string
---@field label string
---@field mobile boolean
---@field ua string

--- 常用浏览器。label 是展示名（不翻译，都是品牌名）。
---@type UserAgentPreset[]
UserAgent.PRESETS = {
    { key = "chrome_win", label = "Chrome · Windows", mobile = false,
      ua = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36" },
    { key = "chrome_mac", label = "Chrome · macOS", mobile = false,
      ua = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36" },
    { key = "edge_win", label = "Edge · Windows", mobile = false,
      ua = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36 Edg/131.0.0.0" },
    { key = "firefox_win", label = "Firefox · Windows", mobile = false,
      ua = "Mozilla/5.0 (Windows NT 10.0; Win64; x64; rv:133.0) Gecko/20100101 Firefox/133.0" },
    { key = "safari_mac", label = "Safari · macOS", mobile = false,
      ua = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.1 Safari/605.1.15" },
    { key = "chrome_android", label = "Chrome · Android", mobile = true,
      ua = "Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36" },
    { key = "firefox_android", label = "Firefox · Android", mobile = true,
      ua = "Mozilla/5.0 (Android 14; Mobile; rv:133.0) Gecko/133.0 Firefox/133.0" },
    { key = "safari_ios", label = "Safari · iPhone", mobile = true,
      ua = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_6 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.6 Mobile/15E148 Safari/604.1" },
}

local BY_KEY = {}
for _idx, preset in ipairs(UserAgent.PRESETS) do BY_KEY[preset.key] = preset end

--- 头里不能有换行；空白串视为没填。
---@param text any
---@return string|nil
local function clean(text)
    if type(text) ~= "string" then return nil end
    text = text:gsub("^%s+", ""):gsub("%s+$", "")
    if text == "" or text:find("[\r\n]") then return nil end
    return text
end

---@param key string
---@return UserAgentPreset|nil
function UserAgent.preset(key)
    return BY_KEY[key]
end

--- 当前选择：预设键、"custom"，没选返回 nil（用源默认）。
---@param source_id string
---@return string|nil
function UserAgent.choice(source_id)
    local cfg = require("utils.settings").getSource(source_id)
    local key = cfg.user_agent
    if key == "custom" then return clean(cfg.user_agent_custom) and "custom" or nil end
    return BY_KEY[key] and key or nil
end

--- 请求要带的 UA：用户选的优先，否则源默认。
---@param source_id string
---@param default string
---@return string
function UserAgent.get(source_id, default)
    local cfg = require("utils.settings").getSource(source_id)
    if cfg.user_agent == "custom" then return clean(cfg.user_agent_custom) or default end
    local preset = BY_KEY[cfg.user_agent]
    return preset and preset.ua or default
end

--- 保存选择。key 为 nil 恢复源默认；"custom" 必须带合法文本，否则不改并返回 false。
---@param source_id string
---@param key string|nil
---@param custom string|nil
---@return boolean ok
function UserAgent.set(source_id, key, custom)
    local settings = require("utils.settings")
    local cfg = settings.getSource(source_id)
    if key == nil then
        cfg.user_agent, cfg.user_agent_custom = nil, nil
    elseif key == "custom" then
        local text = clean(custom)
        if not text then return false end
        cfg.user_agent, cfg.user_agent_custom = "custom", text
    elseif BY_KEY[key] then
        cfg.user_agent = key
    else
        return false
    end
    settings.saveSource(source_id, cfg)
    return true
end

return UserAgent
