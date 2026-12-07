--[[-- features.rewind.cards：高密度卡片顺序、缺数据跳过、门槛空卡。 --]]
---@diagnostic disable: undefined-field, missing-fields, redundant-parameter, missing-parameter, inject-field, assign-type-mismatch, param-type-mismatch, cast-type-mismatch, return-type-mismatch, cast-local-type

local Assert = require("support.assert")

package.preload["l10n"] = function() return { apply = function() end } end
package.preload["gettext"] = function() return function(s) return s end end
package.preload["ffi/util"] = function()
    return { template = function(fmt, ...)
        local args = { ... }
        return (tostring(fmt):gsub("%%(%d+)", function(i) return tostring(args[tonumber(i)]) end))
    end }
end
package.preload["source.registry"] = function()
    return { activeId = function() return "local" end }
end
package.preload["book.catalog"] = function()
    return {
        libraryScope = function(id) return id or "local" end,
        formatDuration = function(sec)
            return tostring(math.floor((tonumber(sec) or 0) / 60)) .. "分钟"
        end,
    }
end

local year_data
package.preload["features.rewind.stats"] = function()
    return {
        MIN_YEAR_SECONDS = 600,
        scope = function() return "local" end,
        availableYears = function() return { 2024 } end,
        defaultYear = function() return 2024 end,
        year = function()
            if year_data then return year_data end
            return nil, 600
        end,
    }
end

package.loaded["features.rewind.cards"] = nil
local Cards = require("features.rewind.cards")

do -- 空数据
    year_data = nil
    local payload = Cards.load(nil, 2024)
    Assert.eq(#payload.cards, 0)
    Assert.eq(payload.need_seconds, 600)
end

do -- 完整数据：overview → books → finished → rhythm → author → summary（6 张）
    local hours = {}
    for i = 0, 23 do hours[i] = 0 end
    hours[23] = 7200
    year_data = {
        year = 2024,
        total_seconds = 7200,
        total_text = "120分钟",
        total_pages = 100,
        book_count = 2,
        active_days = 10,
        books = { { stable_id = "x", title = "X", authors = "Alice", seconds = 7200 } },
        finished = { { stable_id = "x", title = "X", last_time = os.time{ year = 2024, month = 6, day = 1 } } },
        hours = hours,
        streak = 5,
        best_day = "2024-06-01",
        best_day_seconds = 7200,
        best_day_text = "120分钟",
        best_month = 6,
        best_month_seconds = 7200,
        best_month_text = "120分钟",
        longest_session_seconds = 3600,
        longest_session_text = "60分钟",
        top_authors = {
            { name = "Alice", count = 2, seconds = 7200 },
            { name = "Bob", count = 1, seconds = 1800 },
        },
    }

    local cards = Cards.build(year_data)
    Assert.eq(#cards, 7)
    Assert.eq(cards[1].id, "overview")
    Assert.eq(cards[2].id, "books")
    Assert.eq(cards[3].id, "finished")
    Assert.eq(cards[4].id, "heatmap")
    Assert.eq(cards[5].id, "rhythm")
    Assert.eq(cards[5].value, "深夜")
    Assert.eq(cards[6].id, "author")
    Assert.eq(cards[6].value, "Alice")
    Assert.eq(cards[7].id, "summary")
    Assert.eq(cards[7].value, "夜行")
    Assert.is_true(type(cards[7].body) == "string" and #cards[7].body > 0)
    Assert.eq(cards[7].actions[1], "share")
end

do -- keyword 命中「长跑」与兜底「从容」
    local kw1 = Cards.keyword({ active_days = 200, streak = 14, total_seconds = 36000 })
    Assert.eq(kw1.word, "长跑")
    local kw2 = Cards.keyword({ active_days = 5, streak = 1, total_seconds = 3600, total_text = "60分钟", book_count = 2 })
    Assert.eq(kw2.word, "从容")
end

print("features/rewind/cards_spec OK")
