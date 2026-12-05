--[[--
AI 阅读助手的阅读快捷面板开关：回顾前文、读书报告、问书。未配置 AI 时不出现。

@module koplugin.book.features.ai.panel
--]]

require("l10n").apply()

local _ = require("gettext")

local Panel = {}

---@return boolean
local function configured()
    return require("ai").isConfigured()
end

---@return BookQuickPanelAction[]
function Panel.actions()
    return {
        {
            id = "ai_recap",
            title = _("回顾前文"),
            category = _("AI"),
            hint = _("AI 概括读到这里之前的剧情，隔久了接着读"),
            icon = "history",
            scope = "reader",
            available = configured,
            run = function()
                require("features.ai.recap").show()
            end,
            hold = function()
                require("features.ai.summary").retryCurrent()
            end,
        },
        {
            id = "ai_report",
            title = _("读书报告"),
            category = _("AI"),
            hint = _("AI 根据阅读与笔记，生成这本书的读书报告"),
            icon = "description",
            scope = "reader",
            available = configured,
            ---@param ctx BookQuickPanelContext
            run = function(ctx)
                require("features.ai.report").open(ctx.ui)
            end,
        },
        {
            id = "ai_ask",
            title = _("问书"),
            category = _("AI"),
            hint = _("就这本书的内容向 AI 提问"),
            icon = "contact_support",
            scope = "reader",
            available = configured,
            ---@param ctx BookQuickPanelContext
            run = function(ctx)
                require("features.ai.explain").askBook(ctx.ui)
            end,
        },
    }
end

return Panel
