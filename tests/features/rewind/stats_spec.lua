--[[-- features.rewind.stats：门槛、默认年、连读（含重复日）、聚合（复用 insight_calc）。 --]]
---@diagnostic disable: undefined-field, missing-fields, redundant-parameter, missing-parameter, inject-field, assign-type-mismatch, param-type-mismatch, cast-type-mismatch, return-type-mismatch, cast-local-type

local Assert = require("support.assert")

package.preload["l10n"] = function() return { apply = function() end } end
package.preload["gettext"] = function() return function(s) return s end end
package.preload["source.registry"] = function()
    return { activeId = function() return "local" end }
end
package.preload["book.catalog"] = function()
    return {
        libraryScope = function(id) return id or "local" end,
        formatDuration = function(sec)
            sec = math.floor(tonumber(sec) or 0)
            return tostring(math.floor(sec / 60)) .. "分钟"
        end,
    }
end

local fake = {
    daily = {},
    summary = { total_seconds = 0, pages = 0, book_count = 0 },
    books = {},
    sessions = {},
    progress = {},
}
package.preload["book.stats_db"] = function()
    return {
        dailyBySource = function() return fake.daily end,
        periodSummary = function() return fake.summary end,
        periodBooks = function() return fake.books end,
        sessionRows = function() return fake.sessions end,
        progressBooks = function() return fake.progress end,
    }
end

package.loaded["features.rewind.stats"] = nil
local Stats = require("features.rewind.stats")

do -- yearBounds
    local a, b = Stats.yearBounds(2024)
    Assert.eq(os.date("%Y-%m-%d", a), "2024-01-01")
    Assert.eq(os.date("%Y-%m-%d", b), "2025-01-01")
end

do -- availableYears 门槛
    fake.daily = {
        { ymd = "2023-01-01", seconds = 60 },
        { ymd = "2024-06-01", seconds = 600 },
        { ymd = "2024-06-02", seconds = 120 },
    }
    local years = Stats.availableYears("local")
    Assert.eq(#years, 1)
    Assert.eq(years[1], 2024)
end

do -- defaultYear：元旦窗口优先上一年
    fake.daily = {
        { ymd = "2024-01-01", seconds = 700 },
        { ymd = "2025-01-02", seconds = 700 },
    }
    local jan10 = os.time{ year = 2025, month = 1, day = 10, hour = 12 }
    Assert.eq(Stats.defaultYear("local", jan10), 2024)
    local mar1 = os.time{ year = 2025, month = 3, day = 1, hour = 12 }
    Assert.eq(Stats.defaultYear("local", mar1), 2025)
end

do -- longestStreak（含重复日期）
    Assert.eq(Stats.longestStreak({
        { ymd = "2024-01-01", seconds = 10 },
        { ymd = "2024-01-02", seconds = 10 },
        { ymd = "2024-01-02", seconds = 20 },
        { ymd = "2024-01-03", seconds = 10 },
        { ymd = "2024-01-05", seconds = 10 },
    }), 3)
end

do -- year 不够门槛
    fake.summary = { total_seconds = 100, pages = 0, book_count = 0 }
    fake.daily, fake.books, fake.sessions, fake.progress = {}, {}, {}, {}
    local data, need = Stats.year("local", 2024)
    Assert.is_nil(data)
    Assert.eq(need, Stats.MIN_YEAR_SECONDS - 100)
end

do -- year 聚合：多作者拆分 + 跨书会话不串台
    local t0 = os.time{ year = 2024, month = 3, day = 1, hour = 22, min = 0, sec = 0 }
    fake.summary = { total_seconds = 7200, pages = 120, book_count = 2 }
    fake.daily = {
        { ymd = "2024-03-01", seconds = 3600 },
        { ymd = "2024-03-02", seconds = 3600 },
    }
    fake.books = {
        { stable_id = "a", title = "A", authors = "Alice、Bob", seconds = 5000 },
        { stable_id = "b", title = "B", authors = "Alice", seconds = 2200 },
    }
    -- 两本书紧挨着读：应各自成段，不合并成 7200s
    fake.sessions = {
        { start_time = t0, duration = 3600, pages = 60, source_id = "local", stable_id = "a" },
        { start_time = t0 + 3610, duration = 1800, pages = 30, source_id = "local", stable_id = "b" },
    }
    fake.progress = {
        { source_id = "local", stable_id = "a", title = "A", last_time = t0 + 100 },
    }
    local data = Stats.year("local", 2024)
    Assert.eq(type(data), "table")
    Assert.eq(data.year, 2024)
    Assert.eq(data.total_seconds, 7200)
    Assert.eq(data.active_days, 2)
    Assert.eq(data.streak, 2)
    Assert.eq(data.longest_session_seconds, 3600)
    Assert.eq(data.top_authors[1].name, "Alice")
    Assert.eq(data.top_authors[1].count, 2)
    Assert.eq(#data.finished, 1)
end

print("features/rewind/stats_spec OK")
