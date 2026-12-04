--[[--
排版设置入口：一行导航，点开维度选项弹窗。

@module koplugin.book.features.typeset.setting
--]]

require("l10n").apply()

local _ = require("gettext")

local Setting = {}

Setting.defaults = {}
for _idx, group in ipairs(require("features.typeset.styles")) do
    for _jdx, dim in ipairs(group.dimensions) do Setting.defaults[dim.key] = "off" end
end

---@param desktop BookDesktop
---@return BookSettingEntry[]
function Setting.entries(desktop)
    return { {
        group = "reader", order = 19, id = "typeset",
        row = function(iw)
            return require("ui.themes.widgets.row").widget({
                width = iw, chevron = true, kind = "nav", icon = "format_line_spacing",
                title = _("排版"),
                subtitle = _("段落、行距、标题、边距等逐项自由混搭，不改书籍文件"),
                callback = function() require("features.typeset").show() end,
            })
        end,
    } }
end

return Setting
