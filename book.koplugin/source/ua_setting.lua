--[[--
书源设置页的「浏览器标识（User-Agent）」一行：网页协议书源共用。

外部书源插件 API（勿因主仓无调用而删除）：旧版书源插件的 setting.lua 直接调用 require 本模块的 row()。

点开列出内置的桌面 / 手机浏览器，另有「书源默认」和「自定义」。选择只写 settings/<id>.lua，
下次请求起生效（client 每次拼头时读 http.user_agent）。

@module koplugin.book.source.ua_setting
--]]

local _ = require("gettext")

local UaSetting = {}

---@param source_id string
---@return string
local function statusText(source_id)
    local UserAgent = require("http.user_agent")
    local choice = UserAgent.choice(source_id)
    if choice == "custom" then return _("自定义") end
    local preset = choice and UserAgent.preset(choice)
    return preset and preset.label or _("书源默认")
end

---@param source_id string
---@param plugin table|nil
local function refresh(plugin)
    if plugin and plugin.desktop then plugin.desktop:updateView() end
end

---@param source_id string
---@param plugin table|nil
local function askCustom(source_id, plugin)
    local UserAgent = require("http.user_agent")
    local cfg = require("utils.settings").getSource(source_id)
    require("ui.themes.widgets.input"):new{
        title = _("自定义 User-Agent"),
        fields = { { text = cfg.user_agent_custom or "", hint = "Mozilla/5.0 …" } },
        callback = function(text)
            if UserAgent.set(source_id, "custom", text) then
                refresh(plugin)
            else
                require("ui.themes.widgets.toast"):new{ text = _("User-Agent 不能为空，也不能含换行") }:show()
            end
        end,
    }:show()
end

local DEFAULT, CUSTOM = "default", "custom"

--- 设置页的一行：单选列表（与其他设置的选择框一致），桌面 / 手机浏览器 + 书源默认 + 自定义。
---@param source_id string
---@param plugin table|nil
---@return fun(iw: integer): table
function UaSetting.row(source_id, plugin)
    return function(iw)
        local UserAgent = require("http.user_agent")
        local items = { { value = DEFAULT, text = _("书源默认") } }
        for _idx, mobile in ipairs({ false, true }) do
            for _idx2, preset in ipairs(UserAgent.PRESETS) do
                if preset.mobile == mobile then items[#items + 1] = { value = preset.key, text = preset.label } end
            end
        end
        items[#items + 1] = { value = CUSTOM, text = _("自定义…") }
        return require("ui.themes.widgets.row").choice({
            width = iw, icon = "language",
            title = _("浏览器标识（User-Agent）"),
            subtitle = _("站点拦截请求时可换一个；改动下次请求起生效"),
            items = items,
            current = UserAgent.choice(source_id) or DEFAULT,
            status = statusText(source_id), status_on = true,
            on_select = function(value)
                if value == CUSTOM then
                    askCustom(source_id, plugin)
                else
                    UserAgent.set(source_id, value ~= DEFAULT and value or nil)
                    refresh(plugin)
                end
            end,
        })
    end
end

return UaSetting
