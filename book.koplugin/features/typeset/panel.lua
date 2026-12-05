--[[--
排版混搭的阅读快捷面板开关：点开选项弹窗，长按依次切换预设。

@module koplugin.book.features.typeset.panel
--]]

require("l10n").apply()

local _ = require("gettext")
local T = require("ffi/util").template

local Panel = {}

---@return BookQuickPanelAction[]
function Panel.actions()
    return {
        {
            id = "typeset",
            title = _("排版"),
            category = _("排版"),
            hint = _("混搭段落、行距、边距等样式，长按切换预设"),
            icon = "format_line_spacing",
            scope = "reader",
            keep_open = true,
            available = function(ctx)
                return not (ctx and ctx.ui) or ctx.ui.rolling ~= nil
            end,
            active = function()
                return require("features.typeset").active()
            end,
            run = function()
                require("features.typeset").show()
            end,
            hold = function()
                local name = require("features.typeset").nextPreset()
                require("ui.themes.widgets.toast"):new{ text = T(_("排版：%1"), name or _("保持原样")) }:show()
            end,
        },
    }
end

return Panel
