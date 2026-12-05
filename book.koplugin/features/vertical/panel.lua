--[[-- 竖排阅读快捷动作。
@module koplugin.book.features.vertical.panel
--]]

require("l10n").apply()
local _ = require("gettext")

local Panel = {}

---@return BookQuickPanelAction[]
function Panel.actions()
    return {{
        id = "vertical",
        title = _("竖排阅读"),
        category = _("排版"),
        hint = _("页面旋转 90° 竖着读，需选用旋转 90° 的字体"),
        icon = "text_rotate_vertical",
        scope = "reader",
        ---@param ctx BookQuickPanelContext|nil
        ---@return boolean
        available = function(ctx)
            local ui = ctx and ctx.ui
            return not ui or require("features.vertical").available(ui)
        end,
        ---@param ctx BookQuickPanelContext
        ---@return boolean
        active = function(ctx)
            return require("features.vertical").enabled(ctx.ui)
        end,
        ---@param ctx BookQuickPanelContext
        run = function(ctx)
            require("features.vertical").toggle(ctx.ui)
        end,
    }}
end

return Panel
