--[[--
首页阅读月历 / 当日阅读：月历按时长着色并写本数，点格选中后「当日阅读」列出那天的书。

@module tests.desktop.home.calendar_spec
--]]
local Assert = require("support.assert")
local Kit = require("support.widget_stubs")
Kit.install("paper")

local ymd = os.date("%Y-%m-%d")
package.preload["book.stats_db"] = function()
    return {
        dailyBySource = function() return { { ymd = ymd, seconds = 600 } } end,
        dailyBooksBySource = function()
            return { { ymd = ymd, source_id = "local", stable_id = "a.epub", seconds = 600, max_page = 5, max_total_pages = 10 } }
        end,
    }
end
package.preload["book.catalog"] = function()
    return { formatDuration = function(n) return tostring(n) end, libraryScope = function(id) return "scope:" .. id end }
end
package.preload["book.books_db"] = function()
    return { get = function() return { title = "书A", authors = "作者A" } end }
end
package.preload["ui.widgets.book"] = function()
    return { cover = function() return { getSize = function() return { w = 40, h = 58 } end } end }
end

local ctx = { desktop = {}, source = { id = "owner" } }
local cal = require("desktop.pages.home.calendar"):new()
local day = require("desktop.pages.home.calendar_day"):new()
local cal_slot = cal:build(ctx, { width = 400, height = 300 })
local day_slot = day:build(ctx, { width = 300, height = 300 })

Assert.matches(table.concat(Kit.texts(cal_slot), "|"), "1本", "读过书的日子写本数")
local text = table.concat(Kit.texts(day_slot), "|")
Assert.matches(text, "书A", "当日阅读列出那天的书")
Assert.matches(text, "50.0%%", "进度按页数比")

cal.calendar_pick = { ym = "2000-01", ymd = "2000-01-02" }
day.calendar_pick = cal.calendar_pick
day:refresh()
Assert.matches(table.concat(Kit.texts(day_slot), "|"), "没有阅读记录", "没读的日子给空提示")
