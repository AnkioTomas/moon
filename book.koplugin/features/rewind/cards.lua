--[[--
把一年的聚合结果编成 5~6 张高密度卡片。缺数据的卡直接跳过。

@module koplugin.book.features.rewind.cards
--]]

require("l10n").apply()

local Catalog = require("book.catalog")
local Stats = require("features.rewind.stats")
local _ = require("gettext")
local T = require("ffi/util").template

local Cards = {}

local PERIODS = {
    { 5, 8, _("清晨") },
    { 9, 11, _("上午") },
    { 12, 13, _("午间") },
    { 14, 17, _("下午") },
    { 18, 21, _("晚上") },
    { 22, 4, _("深夜") },
}

---@param book table
---@return string
local function bookTitle(book)
    if type(book.title) == "string" and book.title ~= "" then
        return book.title
    end
    local id = tostring(book.stable_id or "")
    return id:match("([^/]+)$") or id
end

---@param hours table<integer, number>|nil
---@return string|nil label
---@return number seconds
local function peakPeriod(hours)
    if type(hours) ~= "table" then return nil, 0 end
    local best_label, best_sec = nil, 0
    for _idx, span in ipairs(PERIODS) do
        local sec = 0
        if span[1] <= span[2] then
            for h = span[1], span[2] do sec = sec + (hours[h] or 0) end
        else
            for h = span[1], 23 do sec = sec + (hours[h] or 0) end
            for h = 0, span[2] do sec = sec + (hours[h] or 0) end
        end
        if sec > best_sec then
            best_label, best_sec = span[3], sec
        end
    end
    return best_label, best_sec
end

--- 按全年真实数据提炼一个年度关键词 + 一句话解释（优先按最显著特征命中）。
---@param d table year_data
---@return { word: string, note: string }
function Cards.keyword(d)
    local total = d.total_seconds or 0
    local active = d.active_days or 0
    local streak = d.streak or 0
    local finished_n = #(d.finished or {})
    local book_n = d.book_count or 0
    local longest = d.longest_session_seconds or 0

    if active >= 180 or streak >= 30 then
        return {
            word = _("长跑"),
            note = streak >= 2
                and T(_("这一年有 %1 天都在翻开书，最长连续 %2 天，阅读成了日常节律。"), active, streak)
                or T(_("这一年有 %1 天都在翻开书，阅读早已融入日常。"), active),
        }
    end
    if total >= 150 * 3600 or longest >= 3 * 3600 then
        return {
            word = _("沉浸"),
            note = longest >= 20 * 60 and d.longest_session_text
                and T(_("一共读了 %1，最长一次连续沉浸 %2，总能一头扎进字里行间。"), d.total_text, d.longest_session_text)
                or T(_("这一年一共读了 %1，在文字里投入了足够长的时间。"), d.total_text),
        }
    end
    if finished_n >= 10 then
        return {
            word = _("完结"),
            note = T(_("这一年合上了 %1 本书的最后一页，有始有终，收获满满。"), finished_n),
        }
    end

    local hours = type(d.hours) == "table" and d.hours or {}
    local h_total, night, morning = 0, 0, 0
    for h = 0, 23 do
        local sec = hours[h] or 0
        h_total = h_total + sec
        if h >= 22 or h <= 4 then night = night + sec end
        if h >= 5 and h <= 8 then morning = morning + sec end
    end
    if h_total > 0 and night / h_total >= 0.35 then
        local pct = math.floor(night * 100 / h_total + 0.5)
        return {
            word = _("夜行"),
            note = T(_("深夜占了全年阅读的 %1%，喧嚣退去后，书页才真正翻开。"), pct),
        }
    end
    if h_total > 0 and morning / h_total >= 0.30 then
        local pct = math.floor(morning * 100 / h_total + 0.5)
        return {
            word = _("晨读"),
            note = T(_("清晨占了全年阅读的 %1%，用书香开启了许多天的第一小时。"), pct),
        }
    end
    if book_n >= 12 and #(d.top_authors or {}) >= 4 then
        return {
            word = _("广游"),
            note = T(_("这一年翻过 %1 本书，在不同作者与世界之间自由穿梭。"), book_n),
        }
    end
    local top = d.books and d.books[1]
    if top and total > 0 and (top.seconds or 0) / total >= 0.40 then
        local pct = math.floor((top.seconds or 0) * 100 / total + 0.5)
        return {
            word = _("深耕"),
            note = T(_("把 %1% 的时间留给了《%2》，喜欢沉下心把一本书读透。"), pct, bookTitle(top)),
        }
    end
    return {
        word = _("从容"),
        note = T(_("这一年读过 %1 本书、累计 %2，不紧不慢，按自己的步调往前走。"), book_n, d.total_text or ""),
    }
end

---@param year_data table
---@return table[] cards { id, title, eyebrow?, value?, body?, items?, actions? }
function Cards.build(year_data)
    local y = year_data.year
    local cards = {}

    local function add(card)
        cards[#cards + 1] = card
    end

    -- 1. 年度总览
    local overview_parts = {
        T(_("读过 %1 本"), year_data.book_count or 0),
        T(_("读完 %1 本"), #(year_data.finished or {})),
        T(_("%1 天有阅读"), year_data.active_days or 0),
    }
    if (year_data.total_pages or 0) > 0 then
        overview_parts[#overview_parts + 1] = T(_("约 %1 页"), year_data.total_pages)
    end
    add{
        id = "overview",
        eyebrow = _("月读"),
        title = T(_("%1 年度回顾"), y),
        value = year_data.total_text,
        body = table.concat(overview_parts, " · "),
    }

    -- 2. 记忆瞬间（序章第一本 / 最晚深夜 / 最忘我一天）
    if year_data.first_moment or year_data.latest_night then
        add{
            id = "moments",
            title = _("这一年的瞬间"),
        }
    end

    -- 3. 读得最久的书
    if #(year_data.books or {}) > 0 then
        local lines = {}
        for i, b in ipairs(year_data.books) do
            if i > 6 then break end
            lines[#lines + 1] = string.format("%s · %s", bookTitle(b), Catalog.formatDuration(b.seconds or 0))
        end
        add{
            id = "books",
            title = _("读得最久的书"),
            value = T(_("%1 本"), year_data.book_count or #year_data.books),
            items = lines,
        }
    end

    -- 3. 读完的书
    if #(year_data.finished or {}) > 0 then
        local lines = {}
        for i, b in ipairs(year_data.finished) do
            if i > 6 then break end
            local when = os.date("%m-%d", tonumber(b.last_time) or 0)
            lines[#lines + 1] = when .. "  " .. bookTitle(b)
        end
        add{
            id = "finished",
            title = _("读完的书"),
            value = T(_("%1 本"), #year_data.finished),
            items = lines,
        }
    end

    -- 4. 全年热力图足迹
    if (year_data.active_days or 0) >= 3 then
        add{
            id = "heatmap",
            title = _("阅读足迹"),
            value = T(_("%1 天"), year_data.active_days),
            body = (year_data.streak or 0) >= 2 and T(_("最长连续 %1 天"), year_data.streak) or nil,
        }
    end

    -- 5. 阅读节律（峰值时段 + 最长连续 + 最多一天 + 最多一月 + 最长单次）
    local rhythm_items = {}
    local peak_label, peak_sec = peakPeriod(year_data.hours)
    if (year_data.streak or 0) >= 2 then
        rhythm_items[#rhythm_items + 1] = T(_("最长连续：%1 天"), year_data.streak)
    end
    if year_data.best_day and (year_data.best_day_seconds or 0) > 0 then
        rhythm_items[#rhythm_items + 1] = T(_("最多一天：%1（%2）"), year_data.best_day, year_data.best_day_text)
    end
    if (year_data.best_month_seconds or 0) > 0 then
        rhythm_items[#rhythm_items + 1] = T(_("最多一月：%1 月（%2）"), year_data.best_month, year_data.best_month_text)
    end
    if (year_data.longest_session_seconds or 0) >= 20 * 60 and year_data.longest_session_text then
        rhythm_items[#rhythm_items + 1] = T(_("最长单次：%1"), year_data.longest_session_text)
    end
    if peak_label or #rhythm_items > 0 then
        add{
            id = "rhythm",
            title = _("阅读节律"),
            value = peak_label or T(_("%1 月"), year_data.best_month or 1),
            body = peak_label and T(_("最常在%1阅读（累计 %2）"), peak_label, Catalog.formatDuration(peak_sec)) or nil,
            items = #rhythm_items > 0 and rhythm_items or nil,
        }
    end

    -- 5. 最常读的作者
    local top_authors = year_data.top_authors or {}
    if #top_authors > 0 then
        local first = top_authors[1]
        local others = {}
        for i = 2, #top_authors do
            local a = top_authors[i]
            others[#others + 1] = T(_("%1（%2）"), a.name, Catalog.formatDuration(a.seconds))
        end
        add{
            id = "author",
            title = _("最常读的作者"),
            value = first.name,
            body = T(_("读过 %1 本 · 共 %2"), first.count, Catalog.formatDuration(first.seconds)),
            items = #others > 0 and others or nil,
        }
    end

    -- 6. 年度关键词与总结
    local kw = Cards.keyword(year_data)
    add{
        id = "summary",
        eyebrow = _("年度关键词"),
        title = T(_("%1 年度总结"), y),
        value = kw.word,
        body = kw.note,
        items = {
            table.concat({
                T(_("时长 %1"), year_data.total_text),
                T(_("书本 %1"), year_data.book_count or 0),
                T(_("读完 %1"), #(year_data.finished or {})),
            }, " · "),
        },
        actions = { "share" },
    }

    return cards
end

--- 一站式：scope + year → 卡片；不够门槛返回空 cards + need_seconds。
---@param preferred_id string|nil
---@param year number|nil
---@return table payload { year, years, cards, year_data?, need_seconds? }
function Cards.load(preferred_id, year)
    local scope = Stats.scope(preferred_id)
    local years = Stats.availableYears(scope)
    year = tonumber(year) or Stats.defaultYear(scope)
    if not year then
        return { year = nil, years = years, cards = {}, need_seconds = Stats.MIN_YEAR_SECONDS }
    end
    local data, need = Stats.year(scope, year)
    if not data then
        return { year = year, years = years, cards = {}, need_seconds = need or Stats.MIN_YEAR_SECONDS }
    end
    return {
        year = year,
        years = years,
        cards = Cards.build(data),
        year_data = data,
    }
end

return Cards
