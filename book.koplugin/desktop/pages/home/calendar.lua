--[[--
主体：阅读月历。每天一格，深浅按当天阅读时长分 5 档，读过书的日子在格内写本数；点格选中，「当日阅读」组件跟着换。

选中的月份与日期存在首页实例上（home.calendar_pick），月历与「当日阅读」共用；点按经首页广播 calendar_pick 同步。
时长口径同统计页日历（StatsData.daily）。

@module koplugin.book.desktop.pages.home.calendar
--]]

local CenterContainer = require("ui/widget/container/centercontainer")
local Geom = require("ui/geometry")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local StatsData = require("desktop.pages.home.stats_data")
local Theme = require("ui.themes")
local Box = require("ui.themes.widgets.box")
local Button = require("ui.themes.widgets.button")
local Tap = require("ui.themes.widgets.tap")
local Text = require("ui.themes.widgets.text")
local _ = require("gettext")
local T = require("ffi/util").template

---@class BookHomeCalendar : BookHomeComponent
local M = {
    id = "calendar",
    label = _("阅读月历"),
    icon = "calendar_month",
    category = "stats",
    hint = _("按月看每天读了多久，点一天看读了哪些书"),
}
setmetatable(M, require("desktop.pages.home.base"))
M.__index = M

local DOW = { _("日"), _("一"), _("二"), _("三"), _("四"), _("五"), _("六") }
local CELL, MAX_CELL, GAP = 40, 56, 3

--- 选中状态：挂在首页上；没有首页（离屏预览 / 单测）时挂在组件自己身上。
---@param comp BookHomeComponent
---@return { ym: string, ymd: string }
function M.pick(comp)
    local owner = comp.home or comp
    owner.calendar_pick = owner.calendar_pick or { ym = os.date("%Y-%m"), ymd = os.date("%Y-%m-%d") }
    return owner.calendar_pick
end

--- 改选中状态并让月历与「当日阅读」同步重画。
---@param comp BookHomeComponent
---@param ym string|nil
---@param ymd string|nil
local function choose(comp, ym, ymd)
    local pick = M.pick(comp)
    pick.ym = ym or pick.ym
    pick.ymd = ymd or pick.ymd
    if comp.home then
        comp.home:onEvent("calendar_pick")
    else
        comp:refresh()
    end
end

---@param ym string
---@param delta integer
---@return string
local function shift(ym, delta)
    local y, m = ym:match("^(%d%d%d%d)%-(%d%d)$")
    local idx = tonumber(y) * 12 + tonumber(m) - 1 + delta
    return string.format("%04d-%02d", math.floor(idx / 12), idx % 12 + 1)
end

--- 月历格子序列：6 周以内，首格是该月 1 号所在周的周日。
---@param ym string
---@return { ymd: string, day: integer, out: boolean }[] cells
local function cellsOf(ym)
    local y, m = tonumber(ym:sub(1, 4)), tonumber(ym:sub(6, 7))
    local first_wday = tonumber(os.date("%w", os.time{ year = y, month = m, day = 1, hour = 12 }))
    local days = tonumber(os.date("%d", os.time{ year = y, month = m + 1, day = 0, hour = 12 }))
    local rows = math.ceil((first_wday + days) / 7)
    local cells = {}
    for i = 1, rows * 7 do
        local ts = os.time{ year = y, month = m, day = i - first_wday, hour = 12 }
        local d = os.date("*t", ts)
        cells[i] = { ymd = os.date("%Y-%m-%d", ts), day = d.day, out = d.month ~= m }
    end
    return cells
end

---@return BookHomeHeightSpec
function M:heightRange()
    local t = Theme.current()
    local rows = #cellsOf(M.pick(self).ym) / 7
    local head = Theme.px(t.control.height) + Theme.px(t.space.xs)
    local dow = Text.line("caption", "0"):getSize().h + Theme.px(GAP)
    return { height = head + dow + rows * (Theme.px(CELL) + Theme.px(GAP)) - Theme.px(GAP), shrink = true }
end

---@return table
function M:createWidget()
    local t = Theme.current()
    local w, h = self.opts.width, self.opts.height
    local pick = M.pick(self)
    local cells = cellsOf(pick.ym)
    local rows = #cells / 7
    local gap, xs = Theme.px(GAP), Theme.px(t.space.xs)

    local first, last = cells[1].ymd, cells[#cells].ymd
    local start_ts = os.time{ year = tonumber(first:sub(1, 4)), month = tonumber(first:sub(6, 7)), day = tonumber(first:sub(9, 10)), hour = 0 }
    local seconds, peak = {}, 0
    for _idx, row in ipairs(StatsData.daily(self.ctx, start_ts, start_ts + #cells * 86400)) do
        seconds[row.ymd] = row.seconds
        if row.ymd >= first and row.ymd <= last then peak = math.max(peak, row.seconds) end
    end
    local day_books = StatsData.dayBooks(self.ctx)

    local nav_h = Theme.px(t.control.height)
    local prev = Button:new{
        text = _("上月"), icon = "chevron_left", size = "small",
        callback = function() choose(self, shift(pick.ym, -1)) end,
    }
    local next_btn = Button:new{
        text = _("下月"), icon = "chevron_right", size = "small", trailing = true,
        callback = function() choose(self, shift(pick.ym, 1)) end,
    }
    local title_w = math.max(1, w - prev:getSize().w - next_btn:getSize().w)
    local nav = HorizontalGroup:new{
        align = "center",
        prev,
        CenterContainer:new{
            dimen = Geom:new{ w = title_w, h = nav_h },
            Text.line("body", T(_("%1年%2月"), tonumber(pick.ym:sub(1, 4)), tonumber(pick.ym:sub(6, 7))),
                { width = title_w, bold = true }),
        },
        next_btn,
    }

    local col_w = math.max(1, math.floor((w - gap * 6) / 7))
    local dow_h = Text.line("caption", "0"):getSize().h
    local dow = HorizontalGroup:new{ align = "center" }
    for i, name in ipairs(DOW) do
        if i > 1 then dow[#dow + 1] = HorizontalSpan:new{ width = gap } end
        dow[#dow + 1] = CenterContainer:new{
            dimen = Geom:new{ w = col_w, h = dow_h },
            Text.line("caption", name, { width = col_w, color = t.color.muted }),
        }
    end

    local used = nav_h + xs + dow_h + gap
    local cell_h = math.max(1, math.min(Theme.px(MAX_CELL), math.floor((h - used - gap * (rows - 1)) / rows)))
    local track, ink = t.progress.track, t.color.accent
    local grid = VerticalGroup:new{ align = "left" }
    for r = 1, rows do
        if r > 1 then grid[#grid + 1] = VerticalSpan:new{ width = gap } end
        local line = HorizontalGroup:new{ align = "top" }
        for c = 1, 7 do
            local cell = cells[(r - 1) * 7 + c]
            if c > 1 then line[#line + 1] = HorizontalSpan:new{ width = gap } end
            local sec = seconds[cell.ymd] or 0
            local level = (sec > 0 and peak > 0) and math.ceil(sec / peak * 4) or 0
            local books = day_books[cell.ymd]
            local color = cell.out and t.color.faint or (level >= 3 and t.color.page or t.color.ink)
            local kids = VerticalGroup:new{
                align = "center",
                Text.line("caption", tostring(cell.day), { color = color }),
            }
            if books and not cell.out then
                kids[#kids + 1] = Text.line("caption", T(_("%1本"), #books), { color = color })
            end
            local style = {
                bg = (not cell.out) and Theme.mix(track, ink, level / 4) or nil,
                radius = t.card.radius,
            }
            if cell.ymd == pick.ymd then
                style.border, style.border_color = 2, ink
            end
            local ymd = cell.ymd
            line[#line + 1] = Tap.wrap(Box:new{ style = style, width = col_w, height = cell_h, keep_bg = true, kids },
                function() choose(self, ymd:sub(1, 7), ymd) end)
        end
        grid[#grid + 1] = line
    end
    return VerticalGroup:new{ align = "left", nav, VerticalSpan:new{ width = xs }, dow, VerticalSpan:new{ width = gap }, grid }
end

--- 选中变化、统计落库后重画。
---@param event string|table
function M:onEvent(event)
    if (event == "calendar_pick" or event == "stats_changed") and self.slot then self:refresh() end
end

return M
