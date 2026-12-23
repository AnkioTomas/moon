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

do -- 同步来的整天 page_rollup（固定 12:00 占位）不污染时段与深夜瞬间，且纯 rollup 可降级
    local noon1 = os.time{ year = 2025, month = 4, day = 1, hour = 12, min = 0, sec = 0 }
    local noon2 = os.time{ year = 2025, month = 4, day = 2, hour = 12, min = 0, sec = 0 }
    local night = os.time{ year = 2025, month = 4, day = 3, hour = 23, min = 15, sec = 0 }
    fake.summary = { total_seconds = 9000, pages = 100, book_count = 1 }
    fake.daily = {
        { ymd = "2025-04-01", seconds = 3600 },
        { ymd = "2025-04-02", seconds = 3600 },
        { ymd = "2025-04-03", seconds = 1800 },
    }
    fake.books = {
        { source_id = "local", stable_id = "a", title = "A", authors = "Alice", seconds = 9000 },
    }
    -- 仅 12:00 占位 page_rollup：hours 全为 0、无深夜瞬间、首本与最忘我一天照常生成
    fake.sessions = {
        { start_time = noon1, duration = 3600, pages = 40, source_id = "local", stable_id = "a", record_type = "page_rollup", last_time = 0 },
        { start_time = noon2, duration = 3600, pages = 40, source_id = "local", stable_id = "a", record_type = "page_rollup", last_time = noon2 },
    }
    fake.progress = {}
    local only_rollup = Stats.year("local", 2025)
    local _pts, h_total = Stats.periodPoints(only_rollup.hours)
    Assert.eq(h_total, 0, "纯 12:00 占位 rollup 不计入时段分布")
    Assert.is_nil(only_rollup.latest_night, "纯 12:00 占位 rollup 不伪造深夜瞬间")
    Assert.eq(only_rollup.longest_session_seconds, 0, "纯整天 rollup 不当作最长单次")
    Assert.eq(only_rollup.first_moment.ymd, "2025-04-01", "序章第一本仍保留")
    Assert.eq(only_rollup.best_month, 4)

    -- 混有真实逐页记录时：12:00 占位不污染午间，真实深夜记录正常入时段与深夜瞬间
    fake.sessions[#fake.sessions + 1] = {
        start_time = night, duration = 1800, pages = 20, source_id = "local", stable_id = "a", record_type = "page",
    }
    local mixed = Stats.year("local", 2025)
    Assert.eq(mixed.hours[12], 0, "占位 12:00 不污染午间")
    Assert.eq(mixed.hours[23], 1800, "真实深夜记录计入 23 点")
    Assert.not_nil(mixed.latest_night, "真实深夜记录生成深夜瞬间")
    Assert.eq(mixed.latest_night.time_text, "23:15")
    Assert.eq(mixed.longest_session_seconds, 1800)
end

print("features/rewind/stats_spec OK")
