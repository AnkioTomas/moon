--[[--
段评的阅读快捷面板：显示开关、刷新本章、给本地书关联可借段评的书目。

显示开关写当前页实际用的那份 `show_paragraph_reviews`：本章属主源自己有段评就写它，
否则写借段评的来源（本地书、京东读书借段评）。和书源设置页是同一处，不另存一份。

@module koplugin.book.features.reviews.panel
--]]

require("l10n").apply()

local _ = require("gettext")
local T = require("ffi/util").template

local Panel = {}

--- 当前阅读页段评画线由哪个源的开关控制。
--- 第二个返回值：true = 本章属主源自己的段评，false = 借微信读书。
---@return string|nil
---@return boolean
local function sourceId()
    local cur = require("reader.session").current()
    local identity = cur and cur.identity
    if not identity or identity.ephemeral then return nil, false end
    local source = identity.source --[[@as ParagraphReviewSource|nil]]
    if source and (source.chapterReviewHotspotsAsync or (identity.chapter_idx and source.paragraphHotspotsAsync)) then
        return source.id, true
    end
    local Lender = require("features.reviews.lender")
    local Linked = require("features.reviews.linked")
    local link = identity.chapter_idx and Linked.getFor(identity) or nil
    local readerui = package.loaded["apps/reader/readerui"]
    local ui = readerui and readerui.instance
    link = link or (ui and Linked.get(ui))
    local lender = Lender.get(Lender.idOf(link))
    if lender and lender:configured() then return lender.id, false end
    return nil, false
end

---@param ctx BookQuickPanelContext|nil
---@return boolean
local function reviewAvailable(ctx)
    local ui = ctx and ctx.ui
    if not ui then return true end
    local id, own = sourceId()
    if not id then return false end
    if own then return true end
    return require("features.reviews.link").available(ui)
end

---@return BookQuickPanelAction[]
function Panel.actions()
    return {
        {
            id = "reviews_show",
            title = _("显示段评"),
            category = _("标注"),
            hint = _("在正文里标出他人段评，点击查看"),
            icon = "forum",
            scope = "reader",
            keep_open = true,
            available = reviewAvailable,
            active = function()
                local id = sourceId()
                return id ~= nil and require("source.review_setting").enabled(id)
            end,
            ---@param ctx BookQuickPanelContext
            run = function(ctx)
                local id = sourceId()
                if not id then return end
                local ReviewSetting = require("source.review_setting")
                ReviewSetting.set(id, not ReviewSetting.enabled(id))
                local ui = ctx.ui
                if ui and ui.dialog then
                    require("ui/uimanager"):setDirty(ui.dialog, "ui")
                end
            end,
        },
        {
            id = "reviews_link",
            title = _("关联段评"),
            category = _("标注"),
            hint = _("给本地书选一个来源，借它的段评显示"),
            icon = "forum",
            scope = "reader",
            ---@param ctx BookQuickPanelContext|nil
            ---@return boolean
            available = function(ctx)
                local ui = ctx and ctx.ui
                return not ui or require("features.reviews.link").available(ui)
            end,
            ---@param ctx BookQuickPanelContext
            run = function(ctx)
                require("features.reviews.link").open(ctx.ui)
            end,
        },
        {
            id = "reviews_refresh",
            title = _("刷新段评"),
            category = _("标注"),
            hint = _("重新拉取本章的他人段评"),
            icon = "sync",
            scope = "reader",
            available = function(ctx)
                if not reviewAvailable(ctx) then return false end
                local ui = ctx and ctx.ui
                if not ui then return true end
                local id = sourceId()
                return id ~= nil and require("source.review_setting").enabled(id)
            end,
            ---@param ctx BookQuickPanelContext
            run = function(ctx)
                local marks = ctx.ui and ctx.ui._book_reviews_marks
                if not marks then return end
                if not require("ui/network/manager"):isConnected() then
                    require("ui.themes.widgets.toast"):new{ text = _("未联网，无法加载段评") }:show()
                    return
                end
                marks:refresh()
                require("ui.themes.widgets.toast"):new{ text = _("正在刷新段评") }:show()
            end,
        },
    }
end

return Panel
