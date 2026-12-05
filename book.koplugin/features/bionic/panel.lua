--[[-- 仿生阅读快捷动作。
@module koplugin.book.features.bionic.panel
--]]

require("l10n").apply()
local _ = require("gettext")

local Panel = {}

---@return BookQuickPanelAction[]
function Panel.actions()
    return {{
        id = "bionic",
        title = _("仿生阅读"),
        category = _("排版"),
        hint = _("加粗每个词的开头，帮助快速扫读；另存一版，原书保留"),
        icon = "format_bold",
        scope = "reader",
        ---@param ctx BookQuickPanelContext|nil
        ---@return boolean
        available = function(ctx)
            local ui = ctx and ctx.ui
            return not ui or require("features.bionic").available(ui)
        end,
        ---@param ctx BookQuickPanelContext
        ---@return boolean
        active = function(ctx)
            return require("features.bionic").active(ctx.ui)
        end,
        ---@param ctx BookQuickPanelContext
        run = function(ctx)
            require("features.bionic").show(ctx.ui)
        end,
    }}
end

return Panel
