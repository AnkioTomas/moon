--[[--
主体：当日阅读。显示阅读月历选中那天读过的书（封面、书名、作者、时长与进度），点按打开；放不下的折成「另有 N 本」。

@module koplugin.book.desktop.pages.home.calendar_day
--]]

local Geom = require("ui/geometry")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local LeftContainer = require("ui/widget/container/leftcontainer")
local RightContainer = require("ui/widget/container/rightcontainer")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local Book = require("ui.widgets.book")
local BookDB = require("book.books_db")
local Calendar = require("desktop.pages.home.calendar")
local Catalog = require("book.catalog")
local StatsData = require("desktop.pages.home.stats_data")
local Theme = require("ui.themes")
local Tap = require("ui.themes.widgets.tap")
local Text = require("ui.themes.widgets.text")
local _ = require("gettext")
local T = require("ffi/util").template

---@class BookHomeCalendarDay : BookHomeComponent
local M = {
    id = "calendar_day",
    label = _("当日阅读"),
    icon = "event_note",
    category = "stats",
    hint = _("阅读月历选中的那天读了哪些书"),
}
setmetatable(M, require("desktop.pages.home.base"))
M.__index = M

local COVER_W, COVER_H, ROW_GAP = 40, 58, 8

---@return BookHomeHeightSpec
function M:heightRange()
    local title_h = Text.line("body", "0"):getSize().h
    local row = Theme.px(COVER_H) + Theme.px(ROW_GAP)
    return { height = title_h + Theme.px(ROW_GAP) + row * 3, shrink = true }
end

---@return table
function M:createWidget()
    local t = Theme.current()
    local w, h = self.opts.width, self.opts.height
    local ymd = Calendar.pick(self).ymd
    local rows = StatsData.dayBooks(self.ctx)[ymd] or {}
    local total = 0
    for _idx, row in ipairs(rows) do total = total + row.seconds end
    local head = ymd
    if #rows > 0 then head = T(_("%1 · %2"), ymd, Catalog.formatDuration(total)) end

    local gap, cw, ch = Theme.px(ROW_GAP), Theme.px(COVER_W), Theme.px(COVER_H)
    local title = Text.line("body", head, { width = w, bold = true })
    local col = VerticalGroup:new{ align = "left", title }
    if #rows == 0 then
        col[#col + 1] = VerticalSpan:new{ width = gap }
        col[#col + 1] = Text.line("caption", _("这一天没有阅读记录"), { width = w, color = t.color.muted })
        return col
    end

    local more_h = Text.line("caption", "0"):getSize().h
    local room = h - title:getSize().h
    local desktop = self.desktop
    local side_w = Theme.px(88)
    local meta_w = math.max(1, w - cw - side_w - gap * 2)
    local shown = 0
    for i, row in ipairs(rows) do
        local reserve = i < #rows and (gap + more_h) or 0
        if shown > 0 and (shown + 1) * (ch + gap) + reserve > room then break end
        local meta = BookDB.get(row.source_id, row.stable_id)
        local book = {
            source_id = row.source_id, stable_id = row.stable_id,
            title = meta and meta.title or (row.stable_id:match("([^/]+)$") or row.stable_id),
            authors = meta and meta.authors, percent = meta and meta.percent,
        }
        local pct = row.max_total_pages > 0 and row.max_page * 100 / row.max_total_pages or tonumber(book.percent) or 0
        local cover = Book.cover(self.ctx.plugin or (desktop and desktop.plugin), self.ctx.source or (desktop and desktop.source),
            book, cw, ch, { badge = false, show_parent = desktop })
        local info = VerticalGroup:new{
            align = "left",
            Text.line("body", book.title, { width = meta_w }),
            Text.line("caption", (book.authors and book.authors ~= "") and book.authors or _("未知作者"),
                { width = meta_w, color = t.color.muted }),
        }
        local side = VerticalGroup:new{
            align = "right",
            Text.line("caption", Catalog.formatDuration(row.seconds), { width = side_w, color = t.color.muted }),
            Text.line("caption", string.format("%.1f%%", pct), { width = side_w, color = t.color.muted }),
        }
        col[#col + 1] = VerticalSpan:new{ width = gap }
        col[#col + 1] = Tap.wrap(HorizontalGroup:new{
            align = "center",
            cover,
            HorizontalSpan:new{ width = gap },
            LeftContainer:new{ dimen = Geom:new{ w = meta_w, h = ch }, info },
            RightContainer:new{ dimen = Geom:new{ w = side_w, h = ch }, side },
        }, function() require("desktop.pages.home.base").openBook(self.ctx, book) end)
        shown = shown + 1
    end
    if #rows > shown then
        col[#col + 1] = VerticalSpan:new{ width = gap }
        col[#col + 1] = Text.line("caption", T(_("另有 %1 本"), #rows - shown), { width = w, color = t.color.muted })
    end
    return col
end

--- 选中变化、统计落库后重画。
---@param event string|table
function M:onEvent(event)
    if (event == "calendar_pick" or event == "stats_changed") and self.slot then self:refresh() end
end

return M
