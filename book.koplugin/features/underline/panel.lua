--[[--
正文横线的阅读快捷面板开关。

@module koplugin.book.features.underline.panel
--]]

require("l10n").apply()

local _ = require("gettext")

local Panel = {}

---@return BookQuickPanelAction[]
function Panel.actions()
    return {
        {
            id = "underline",
            title = _("正文横线"),
            category = _("显示"),
            hint = _("在每行文字下画横线，辅助阅读"),
            icon = "format_underlined",
            scope = "reader",
            keep_open = true,
            available = function(ctx)
                return not (ctx and ctx.ui) or require("features.underline").supported(ctx.ui)
            end,
            active = function()
                return require("features.underline").config().enabled
            end,
            run = function()
                local Underline = require("features.underline")
                local settings = Underline.config()
                settings.enabled = not settings.enabled
                Underline.save()
            end,
        },
    }
end

return Panel
