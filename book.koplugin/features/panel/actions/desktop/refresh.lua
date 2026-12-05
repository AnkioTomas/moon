--[[-- 全屏刷新快捷动作。
@module koplugin.book.features.panel.actions.desktop.refresh
--]]

local _ = require("gettext")

---@type BookQuickPanelAction
return {
    id = "refresh",
    title = _("全屏刷新"),
    hint = _("整屏刷新，清除墨水屏残影"),
    icon = "autorenew",
    scope = "desktop",
    event = "FullRefresh",
}
