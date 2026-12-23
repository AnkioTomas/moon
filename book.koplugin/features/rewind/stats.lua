--[[--
年度阅读聚合：只读月读 reading_stats / books / progress，复用 book.insight_calc 口径。

阈值：至少 MIN_YEAR_SECONDS 才出卡。默认打开「最近够门槛的一年」；元旦后 30 天优先上一年。

@module koplugin.book.features.rewind.stats
--]]

require("l10n").apply()

local Calc = require("book.insight_calc")
local Catalog = require("book.catalog")
local StatsDB = require("book.stats_db")
local _ = require("gettext")

local Stats = {}

--- 六个阅读时段（最后一段跨午夜回绕）。cards 提炼关键词与 ui 画节律图共用这一份。
Stats.PERIODS = {
    { 5, 8, _("清晨") },
    { 9, 11, _("上午") },
    { 12, 13, _("午间") },
    { 14, 17, _("下午") },
    { 18, 21, _("晚上") },
    { 22, 4, _("深夜") },
}

--- 书目的展示名：没有标题就取 stable_id 末段。cards 与 ui 共用。
---@param book table
---@return string
function Stats.bookTitle(book)
    if type(book.title) == "string" and book.title ~= "" then
        return book.title
    end
    local id = tostring(book.stable_id or "")
    return id:match("([^/]+)$") or id
end

--- 按 Stats.PERIODS 把逐小时秒数归并成各时段用量。
---@param hours table<integer, number>|nil
---@return table[] points { label: string, value: number }[]（与 PERIODS 同序）
---@return number total
function Stats.periodPoints(hours)
    local out, total = {}, 0
    for _idx, span in ipairs(Stats.PERIODS) do
        local sec = 0
        if type(hours) == "table" then
            if span[1] <= span[2] then
                for h = span[1], span[2] do sec = sec + (hours[h] or 0) end
            else
                for h = span[1], 23 do sec = sec + (hours[h] or 0) end
                for h = 0, span[2] do sec = sec + (hours[h] or 0) end
            end
        end
        total = total + sec
        out[#out + 1] = { label = span[3], value = sec }
    end
    return out, total
end

--- 一年至少这么多秒才生成回顾（约 10 分钟）。
Stats.MIN_YEAR_SECONDS = 10 * 60
--- 元旦后这么多天内，默认打开刚结束的一年（若够门槛）。
Stats.NEW_YEAR_DAYS = 30

---@param year number
---@return number start_ts
---@return number end_ts 开区间上界
function Stats.yearBounds(year)
    year = math.floor(tonumber(year) or 0)
    local start_ts = os.time{ year = year, month = 1, day = 1, hour = 0, min = 0, sec = 0 }
    local end_ts = os.time{ year = year + 1, month = 1, day = 1, hour = 0, min = 0, sec = 0 }
    return start_ts, end_ts
end

---@return string|string[]
function Stats.scope()
    return Catalog.libraryScope(require("source.registry").activeId())
end

--- 有阅读记录的年份（升序），只含达到门槛的。
---@param scope string|string[]
---@return number[]
function Stats.availableYears(scope)
    local by_year = {}
    for _idx, row in ipairs(StatsDB.dailyBySource(scope)) do
        local y = tonumber((row.ymd or ""):match("^(%d%d%d%d)"))
        local sec = tonumber(row.seconds) or 0
        if y and sec > 0 then
            by_year[y] = (by_year[y] or 0) + sec
        end
    end
    local years = {}
    for y, seconds in pairs(by_year) do
        if seconds >= Stats.MIN_YEAR_SECONDS then
            years[#years + 1] = y
        end
    end
    table.sort(years)
    return years
end

--- 打开时默认年份。
---@param scope string|string[]
---@param now number|nil
---@return number|nil
function Stats.defaultYear(scope, now)
    now = tonumber(now) or os.time()
    local years = Stats.availableYears(scope)
    if #years == 0 then return nil end
    local y = tonumber(os.date("%Y", now))
    local yd = tonumber(os.date("%j", now))
    if yd and yd <= Stats.NEW_YEAR_DAYS then
        for i = #years, 1, -1 do
            if years[i] == y - 1 then return years[i] end
        end
    end
    for i = #years, 1, -1 do
        if years[i] == y then return years[i] end
    end
    return years[#years]
end

--- 最长连续阅读天数（日历日，走 Calc.addDays 避开夏令时跳变）。
---@param daily table[] { ymd, seconds }
---@return number
function Stats.longestStreak(daily)
    local days = {}
    for _idx, row in ipairs(daily or {}) do
        if type(row.ymd) == "string" and (tonumber(row.seconds) or 0) > 0 then
            days[#days + 1] = row.ymd
        end
    end
    table.sort(days)
    local best, run, prev = 0, 0, nil
    for _idx, ymd in ipairs(days) do
        if prev and ymd == Calc.addDays(prev, 1) then
            run = run + 1
        elseif ymd ~= prev then
            run = 1
        end
        if run > best then best = run end
        prev = ymd
    end
    return best
end

--- 聚合一年。不够门槛返回 nil + need_seconds。
---@param scope string|string[]
---@param year number
---@return table|nil year_data
---@return number|nil need_seconds 还差多少秒才够门槛
function Stats.year(scope, year)
    year = math.floor(tonumber(year) or 0)
    if year < 1970 or year > 2100 then return nil, Stats.MIN_YEAR_SECONDS end
    local start_ts, end_ts = Stats.yearBounds(year)
    local summary = StatsDB.periodSummary(scope, start_ts, end_ts)
    local total = tonumber(summary.total_seconds) or 0
    if total < Stats.MIN_YEAR_SECONDS then
        return nil, Stats.MIN_YEAR_SECONDS - total
    end

    local daily = StatsDB.dailyBySource(scope, start_ts, end_ts)
    local books = StatsDB.periodBooks(scope, start_ts, end_ts, 50)
    local finished = Calc.finishedIn(StatsDB.progressBooks(scope, true) or {}, start_ts, end_ts)

    local book_map = {}
    for _idx, b in ipairs(books) do
        local key = tostring(b.source_id or "") .. "\0" .. tostring(b.stable_id or "")
        book_map[key] = b
    end
    for _idx, b in ipairs(finished) do
        local key = tostring(b.source_id or "") .. "\0" .. tostring(b.stable_id or "")
        if not book_map[key] then book_map[key] = b end
    end

    local raw_rows = StatsDB.sessionRows(scope, start_ts) or {}
    local in_year_rows = {}
    local rollup_days, rollup_day_count, all_rollups_noon = {}, 0, true
    for _idx, r in ipairs(raw_rows) do
        if (tonumber(r.start_time) or 0) < end_ts then
            in_year_rows[#in_year_rows + 1] = r
            if r.record_type == "page_rollup" then
                local dt = os.date("*t", r.start_time)
                if dt then
                    local ymd = string.format("%04d-%02d-%02d", dt.year, dt.month, dt.day)
                    if not rollup_days[ymd] then
                        rollup_days[ymd] = true
                        rollup_day_count = rollup_day_count + 1
                    end
                    if dt.hour ~= 12 or dt.min ~= 0 or dt.sec ~= 0 then
                        all_rollups_noon = false
                    end
                end
            end
        end
    end
    -- 同步来的整天 page_rollup 没有真实时段，常以当天 12:00:00 占位（last_time 为空/等于 start_time，
    -- 或整年多天的 page_rollup 全部落在 12:00:00）。它们仍计入首本与最忘我一天，但不污染时段与深夜瞬间。
    local treat_noon_rollups_as_placeholder = rollup_day_count >= 2 and all_rollups_noon
    local timed_rows = {}
    for _idx, r in ipairs(in_year_rows) do
        local is_placeholder = false
        if r.record_type == "page_rollup" then
            local dt = os.date("*t", r.start_time)
            if dt and dt.hour == 12 and dt.min == 0 and dt.sec == 0 then
                local last = tonumber(r.last_time) or 0
                if treat_noon_rollups_as_placeholder or last == 0 or last == r.start_time then
                    is_placeholder = true
                end
            end
        end
        if not is_placeholder then
            timed_rows[#timed_rows + 1] = r
        end
    end

    local sessions = {}
    local hours, weekdays = {}, {}
    for i = 0, 23 do hours[i] = 0 end
    for i = 0, 6 do weekdays[i] = 0 end
    local longest, first_moment, latest_night = nil, nil, nil
    local latest_night_score = -1
    for _idx, s in ipairs(Calc.sessions(in_year_rows)) do
        if s.start < end_ts then
            sessions[#sessions + 1] = s
            if not first_moment then
                local dt = os.date("*t", s.start)
                if dt then
                    local bkey = tostring(s.source_id or "") .. "\0" .. tostring(s.stable_id or "")
                    local book = book_map[bkey] or { source_id = s.source_id, stable_id = s.stable_id }
                    first_moment = {
                        ymd = string.format("%04d-%02d-%02d", dt.year, dt.month, dt.day),
                        book = book,
                    }
                end
            end
        end
    end
    for _idx, s in ipairs(Calc.sessions(timed_rows)) do
        if s.start < end_ts then
            local dt = os.date("*t", s.start)
            if dt then
                hours[dt.hour] = hours[dt.hour] + s.seconds
                if dt.hour >= 22 or dt.hour <= 4 then
                    local score = (dt.hour < 5 and dt.hour + 24 or dt.hour) * 60 + dt.min
                    if score > latest_night_score then
                        latest_night_score = score
                        local bkey = tostring(s.source_id or "") .. "\0" .. tostring(s.stable_id or "")
                        local book = book_map[bkey] or { source_id = s.source_id, stable_id = s.stable_id }
                        latest_night = {
                            ymd = string.format("%04d-%02d-%02d", dt.year, dt.month, dt.day),
                            time_text = string.format("%02d:%02d", dt.hour, dt.min),
                            book = book,
                        }
                    end
                end
            end
            if not longest or s.seconds > longest.seconds then longest = s end
        end
    end

    local active_days, best_day, best_day_sec = 0, nil, 0
    local months = {}
    for i = 1, 12 do months[i] = 0 end
    for _idx, row in ipairs(daily) do
        local sec = tonumber(row.seconds) or 0
        if sec > 0 then
            active_days = active_days + 1
            if sec > best_day_sec then
                best_day_sec, best_day = sec, row.ymd
            end
            local y, m, d = (row.ymd or ""):match("^(%d%d%d%d)%-(%d%d)%-(%d%d)$")
            local mn = tonumber(m)
            if mn then months[mn] = months[mn] + sec end
            if y and mn and tonumber(d) then
                local w = tonumber(os.date("%w", os.time{ year = tonumber(y), month = mn, day = tonumber(d), hour = 12 }))
                if w then weekdays[w] = weekdays[w] + sec end
            end
        end
    end
    local best_month, best_month_sec = 1, 0
    for m = 1, 12 do
        if months[m] > best_month_sec then
            best_month, best_month_sec = m, months[m]
        end
    end
    local best_weekday, best_w_sec = 0, -1
    for w = 0, 6 do
        if weekdays[w] > best_w_sec then
            best_weekday, best_w_sec = w, weekdays[w]
        end
    end
    local best_day_book = nil
    if best_day then
        local day_sec, best_s = {}, 0
        for _idx, s in ipairs(sessions) do
            if os.date("%Y-%m-%d", s.start) == best_day then
                local bkey = tostring(s.source_id or "") .. "\0" .. tostring(s.stable_id or "")
                day_sec[bkey] = (day_sec[bkey] or 0) + s.seconds
                if day_sec[bkey] > best_s then
                    best_s = day_sec[bkey]
                    best_day_book = book_map[bkey] or { source_id = s.source_id, stable_id = s.stable_id }
                end
            end
        end
    end

    local pages = tonumber(summary.pages) or 0

    return {
        year = year,
        total_seconds = total,
        total_pages = pages,
        pages_per_hour = (total > 0 and pages > 0) and math.floor(pages / (total / 3600) + 0.5) or 0,
        book_count = tonumber(summary.book_count) or 0,
        active_days = active_days,
        daily = daily,
        books = books,
        finished = finished,
        first_moment = first_moment,
        latest_night = latest_night,
        best_day_book = best_day_book,
        hours = hours,
        weekdays = weekdays,
        best_weekday = best_weekday,
        months = months,
        streak = Stats.longestStreak(daily),
        best_day = best_day,
        best_day_seconds = best_day_sec,
        best_month = best_month,
        best_month_seconds = best_month_sec,
        longest_session_seconds = longest and longest.seconds or 0,
        top_authors = Calc.top(books, "authors", 5),
        total_text = Catalog.formatDuration(total),
        best_day_text = Catalog.formatDuration(best_day_sec),
        best_month_text = Catalog.formatDuration(best_month_sec),
        longest_session_text = longest and Catalog.formatDuration(longest.seconds) or nil,
    }
end

return Stats
