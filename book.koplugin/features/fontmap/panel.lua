--[[-- 当前书籍字体映射快捷入口。
@module koplugin.book.features.fontmap.panel
--]]

require("l10n").apply()
local _ = require("gettext")
local Panel = {}

function Panel.actions()
    return { {
        id = "fontmap", title = _("书内字体映射"), category = _("排版"), hint = _("把书里指定的字体替换成本机已有的字体"), icon = "font_download", scope = "reader",
        available = function(ctx)
            local FontMap = require("features.fontmap")
            return require("utils.settings").get("features.fontmap").enabled and FontMap.supported()
                and (not ctx or not ctx.ui or FontMap.available(ctx.ui))
        end,
        unavailable_reason = function()
            if not require("features.fontmap").supported() then
                return _("需 KOReader v2026.07.2-46+")
            end
            if not require("utils.settings").get("features.fontmap").enabled then
                return _("未开启功能总开关")
            end
        end,
        run = function(ctx)
            local FontMap = require("features.fontmap")
            if not FontMap.available(ctx.ui) then return end
            if not ctx.ui._book_fontmap then ctx.ui._book_fontmap = FontMap.new(ctx.ui) end
            ctx.ui._book_fontmap:start(true)
        end,
    } }
end

return Panel
