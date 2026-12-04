--[[--
正文横线设置入口。页内容由 features.underline.page 画。

字段名直接沿用 grid.lua 读取的名字（enabled / style / ...），配置整表就是绘制用的 settings。

@module koplugin.book.features.underline.setting
--]]

local _ = require("gettext")

local Setting = {}

Setting.defaults = {
    enabled = false,
    style = "dashed",
    line_mode = "full",
    line_length_adjust = 0,
    line_position = 0,
    line_width_level = 1,
    line_darkness = 0,
    line_color = "off",
    include_headings = false,
}

---@param desktop BookDesktop
---@return BookSettingEntry[]
function Setting.entries(desktop)
    local on = require("utils.settings").get("features.underline").enabled
    return {
        {
            id = "main",
            group = "reader",
            order = 82,
            icon = "format_underlined",
            title = _("正文横线"),
            subtitle = _("仅 EPUB / TXT 等排版文档"),
            status = on and _("开") or _("关"),
            status_on = on,
            page = {
                title = _("正文横线"),
                sections = function()
                    return require("features.underline.page").sections(desktop)
                end,
            },
        },
    }
end

return Setting
