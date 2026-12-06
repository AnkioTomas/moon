--[[--
转为 EPUB：阅读设置里的「打开 TXT 时提示」开关。

@module koplugin.book.features.reflow.setting
--]]

require("l10n").apply()
local _ = require("gettext")

local Setting = {}

Setting.defaults = {
    --- 打开 TXT 时提示转为 EPUB（TXT 无法做排版调整）。默认开。
    txt_prompt = true,
}

---@param desktop BookDesktop
---@return BookSettingEntry[]
function Setting.entries(desktop)
    return { {
        group = "reader", order = 20, id = "reflow_txt_prompt",
        row = function(iw)
            local Settings = require("utils.settings")
            local settings = Settings.get("features.reflow")
            return require("ui.themes.widgets.row").widget({
                width = iw, chevron = false, kind = "toggle", icon = "auto_fix_high",
                title = _("打开 TXT 时提示转 EPUB"),
                subtitle = _("TXT 无法进行排版调整"),
                status = settings.txt_prompt and _("开") or _("关"),
                status_on = settings.txt_prompt,
                callback = function()
                    settings.txt_prompt = not settings.txt_prompt
                    Settings.save("features.reflow")
                    desktop:updateView()
                end,
            })
        end,
    } }
end

return Setting
