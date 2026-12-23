--[[-- features.rewind.ui：全屏 Stories 7 章（含 Logo / 热力图 / 票根）、翻页、海报 PNG 导出。 --]]
---@diagnostic disable: undefined-field, missing-fields, redundant-parameter, missing-parameter, inject-field, assign-type-mismatch, param-type-mismatch, cast-type-mismatch, return-type-mismatch, cast-local-type

local Assert = require("support.assert")

local function stubWidget(name)
    local W = { _name = name }
    W.__index = W
    function W:extend(cls)
        cls = cls or {}
        cls.__index = cls
        return setmetatable(cls, self)
    end
    function W:new(o)
        o = setmetatable(o or {}, self)
        return o
    end
    function W:getSize()
        return self.dimen or { w = self.width or 100, h = self.height or 32 }
    end
    function W:paintTo() end
    return W
end

local wrote_png = nil
package.preload["l10n"] = function() return { apply = function() end } end
package.preload["gettext"] = function() return function(s) return s end end
package.preload["ffi/util"] = function()
    return { template = function(fmt, ...)
        local args = { ... }
        return (tostring(fmt):gsub("%%(%d+)", function(i) return tostring(args[tonumber(i)]) end))
    end }
end
package.preload["ffi/blitbuffer"] = function()
    return {
        TYPE_BBRGB32 = 1,
        TYPE_BB8 = 2,
        isColor8 = function() return true end,
        new = function(w, h)
            return {
                w = w, h = h,
                writePNG = function(_self, path) wrote_png = path end,
                free = function() end,
            }
        end,
    }
end
package.preload["ui/geometry"] = function() return stubWidget("Geom") end
package.preload["ui/gesturerange"] = function() return stubWidget("GestureRange") end
package.preload["ui/widget/widget"] = function() return stubWidget("Widget") end
package.preload["ui/widget/verticalgroup"] = function()
    local VG = stubWidget("VerticalGroup")
    function VG:new(o)
        o = setmetatable(o or {}, self)
        for i, child in ipairs(o) do
            assert(type(child) == "table", "VerticalGroup child #" .. i .. " must be table, got " .. type(child))
        end
        return o
    end
    return VG
end
package.preload["ui/widget/horizontalgroup"] = function() return stubWidget("HorizontalGroup") end
package.preload["ui/widget/verticalspan"] = function() return stubWidget("VerticalSpan") end
package.preload["ui/widget/horizontalspan"] = function() return stubWidget("HorizontalSpan") end
package.preload["ui/widget/container/bottomcontainer"] = function() return stubWidget("BottomContainer") end
package.preload["ui/widget/container/centercontainer"] = function() return stubWidget("CenterContainer") end
package.preload["ui/widget/container/leftcontainer"] = function() return stubWidget("LeftContainer") end
package.preload["ui/widget/container/rightcontainer"] = function() return stubWidget("RightContainer") end
package.preload["ui/widget/overlapgroup"] = function() return stubWidget("OverlapGroup") end

local dirty_count = 0
local shown_widget = nil
package.preload["ui/uimanager"] = function()
    return {
        show = function(_self, w) shown_widget = w end,
        close = function() end,
        setDirty = function() dirty_count = dirty_count + 1 end,
    }
end

package.preload["ui.themes"] = function()
    return {
        px = function(n) return n end,
        color = function(v) return v end,
        colorful = function() return true end,
        current = function()
            return { space = { xs = 4, sm = 8, md = 12, lg = 16 }, color = { page = 0 } }
        end,
    }
end
package.preload["ui.themes.widgets.box"] = function() return stubWidget("Box") end
package.preload["ui.themes.widgets.icon"] = function()
    return {
        widget = function(opts)
            assert(type(opts) == "table" and type(opts.name) == "string", "Icon.widget requires opts table")
            local sz = opts.size or 20
            return setmetatable({ name = opts.name, dimen = { w = sz, h = sz } }, {
                __index = { getSize = function(s) return s.dimen end },
            })
        end,
    }
end
local logo_calls = 0
package.preload["ui.themes.widgets.image"] = function()
    return {
        widget = function(opts)
            if opts and opts.src == "logo.png" then logo_calls = logo_calls + 1 end
            return setmetatable({ opts = opts, dimen = { w = opts.width or 24, h = opts.height or 24 } }, {
                __index = { getSize = function(s) return s.dimen end },
            })
        end,
    }
end
package.preload["ui.themes.widgets.tap"] = function()
    return { wrap = function(w) return w end }
end
package.preload["ui.themes.widgets.text"] = function()
    local function mk(role, text, w)
        return setmetatable({ role = role, text = text, width = w }, {
            __index = { getSize = function() return { w = w or 80, h = 20 } end },
        })
    end
    return {
        face = function(role, size) return { role = role, size = size } end,
        box = function(role, text, width) return mk(role, text, width) end,
        line = function(role, text, opts) return mk(role, text, opts and opts.width) end,
    }
end
package.preload["ui.themes.widgets.modal"] = function()
    local Modal = {}
    Modal.__index = Modal
    function Modal:extend(cls)
        cls = cls or {}
        cls.__index = cls
        return setmetatable(cls, self)
    end
    function Modal:new(o)
        o = setmetatable(o or {}, self)
        o:init()
        return o
    end
    function Modal:init()
        self.dimen = { x = 0, y = 0, w = 540, h = 720 }
        self.theme = require("ui.themes").current()
        self.ges_events = { TapModal = {} }
    end
    function Modal:setPanel(panel) self[1] = panel end
    function Modal:show() require("ui/uimanager"):show(self) end
    function Modal:dismiss() end
    return Modal
end

local cover_calls = 0
package.preload["ui.widgets.book"] = function()
    return {
        cover = function(_p, _s, book, cw, ch)
            cover_calls = cover_calls + 1
            return setmetatable({ book = book, dimen = { w = cw, h = ch } }, {
                __index = { getSize = function(s) return s.dimen end },
            })
        end,
    }
end
package.preload["book.catalog"] = function()
    return { formatDuration = function(sec) return tostring(math.floor((sec or 0) / 60)) .. "分钟" end }
end
package.preload["utils.paths"] = function()
    return { ensureDir = function() return true end }
end
package.preload["ai"] = function()
    return { isConfigured = function() return false end }
end
package.preload["features.rewind.cards"] = function()
    return {
        load = function() return { year = 2024, years = { 2024 }, cards = {} } end,
        keyword = function() return { word = "长跑", note = "阅读成了日常节律。" } end,
    }
end

package.loaded["features.rewind.ui"] = nil
local RewindUI = require("features.rewind.ui")

do -- 7 章渲染 + Logo + 翻页 + 导出分享图 PNG
    local hours, months, weekdays = {}, {}, {}
    for i = 0, 23 do hours[i] = i == 21 and 7200 or 0 end
    for i = 1, 12 do months[i] = i * 600 end
    for i = 0, 6 do weekdays[i] = i == 6 and 3600 or 600 end
    local payload = {
        year = 2026,
        years = { 2025, 2026 },
        cards = {
            { id = "overview", title = "2026 年度回顾" },
            { id = "moments", title = "这一年的瞬间" },
            { id = "books", title = "读得最久的书" },
            { id = "finished", title = "读完的书" },
            { id = "heatmap", title = "阅读足迹" },
            { id = "rhythm", title = "阅读节律", value = "晚上", body = "累计 120分钟" },
            { id = "author", title = "最常读的作者" },
            { id = "summary", title = "2026 年度总结", value = "长跑", body = "阅读成了日常节律。" },
        },
        year_data = {
            year = 2026,
            total_seconds = 7200,
            total_text = "120分钟",
            total_pages = 300,
            pages_per_hour = 150,
            book_count = 3,
            active_days = 20,
            daily = {
                { ymd = "2026-01-02", seconds = 3600 },
                { ymd = "2026-02-01", seconds = 3600 },
            },
            first_moment = { ymd = "2026-01-02", book = { source_id = "local", stable_id = "a", title = "书一" } },
            latest_night = { ymd = "2026-01-10", time_text = "01:25", book = { source_id = "local", stable_id = "b", title = "书二" } },
            best_day_book = { source_id = "local", stable_id = "a", title = "书一" },
            books = {
                { source_id = "local", stable_id = "a", title = "书一", authors = "Alice", seconds = 4000 },
                { source_id = "local", stable_id = "b", title = "书二", authors = "Bob", seconds = 3200 },
            },
            finished = {
                { source_id = "local", stable_id = "a", title = "书一", last_time = os.time{ year = 2026, month = 2, day = 1 } },
            },
            hours = hours,
            weekdays = weekdays,
            best_weekday = 6,
            months = months,
            streak = 5,
            best_day = "2026-02-01",
            best_day_seconds = 3600,
            best_day_text = "60分钟",
            best_month = 12,
            best_month_seconds = 7200,
            best_month_text = "120分钟",
            longest_session_seconds = 3600,
            longest_session_text = "60分钟",
            top_authors = {
                { name = "Alice", count = 2, seconds = 5000 },
                { name = "Bob", count = 1, seconds = 2200 },
            },
        },
    }
    RewindUI.open(payload)
    Assert.is_true(shown_widget ~= nil)
    Assert.is_true(shown_widget.covers_fullscreen)
    Assert.eq(shown_widget[1]:getSize().w, 540)
    Assert.eq(shown_widget[1]:getSize().h, 720)

    for expected = 2, 8 do
        Assert.is_true(shown_widget:onSwipeCard(nil, { direction = "west" }))
        Assert.eq(shown_widget.index, expected)
    end
    Assert.is_true(cover_calls >= 5)
    Assert.is_true(logo_calls >= 2)
    Assert.is_true(dirty_count >= 6)

    -- 导出分享海报 PNG
    local path, err = shown_widget:exportShareImage("/tmp/test_rewind_share.png")
    Assert.is_nil(err)
    Assert.eq(path, "/tmp/test_rewind_share.png")
    Assert.eq(wrote_png, "/tmp/test_rewind_share.png")
end

do -- AI 关键词解析
    package.loaded["features.rewind"] = nil
    local Rewind = require("features.rewind")
    Assert.is_nil(Rewind.parseKeyword(nil))
    Assert.is_nil(Rewind.parseKeyword({ word = "  ", note = "ok" }))
    local kw = Rewind.parseKeyword({ word = " 破界 ", note = " 从推理到科幻，自由穿梭。 " })
    Assert.eq(kw.word, "破界")
    Assert.eq(kw.note, "从推理到科幻，自由穿梭。")
end

do -- 设置显隐窗口（12/15 ~ 1/15）与 always_show 开关
    local cfg = { always_show = false }
    package.preload["utils.settings"] = function()
        return {
            get = function() return cfg end,
            save = function() end,
        }
    end
    package.loaded["features.rewind.setting"] = nil
    local Setting = require("features.rewind.setting")
    local function ts(y, m, d) return os.time{ year = y, month = m, day = d, hour = 12 } end

    Assert.is_false(Setting.inWindow(ts(2026, 12, 14)))
    Assert.is_true(Setting.inWindow(ts(2026, 12, 15)))
    Assert.is_true(Setting.inWindow(ts(2026, 12, 31)))
    Assert.is_true(Setting.inWindow(ts(2027, 1, 1)))
    Assert.is_true(Setting.inWindow(ts(2027, 1, 15)))
    Assert.is_false(Setting.inWindow(ts(2027, 1, 16)))
    Assert.is_false(Setting.visible(ts(2026, 6, 1)))

    cfg.always_show = true
    Assert.is_true(Setting.visible(ts(2026, 6, 1)))
    local entries = Setting.entries({})
    Assert.eq(#entries, 2)
    Assert.eq(entries[1].parent, "insight")
    Assert.eq(entries[2].id, "rewind")
end

do -- 瞬间标题随实际数量动态变化 + 无逐小时数据时节奏卡按月降级渲染
    Assert.eq(RewindUI.momentsTitle(1), "这一年的一个瞬间")
    Assert.eq(RewindUI.momentsTitle(2), "这一年的两个瞬间")
    Assert.eq(RewindUI.momentsTitle(3), "这一年的三个瞬间")
    Assert.eq(RewindUI.momentsTitle(0), "这一年的瞬间")

    local zero_hours = {}
    for h = 0, 23 do zero_hours[h] = 0 end
    local months = {}
    for m = 1, 12 do months[m] = m == 4 and 7200 or 0 end
    RewindUI.open({
        year = 2025,
        years = { 2025 },
        cards = {
            { id = "moments", title = "这一年的瞬间" },
            { id = "rhythm", title = "阅读节律", value = "4 月", body = "全年最活跃的月份（累计 120分钟）" },
        },
        year_data = {
            year = 2025,
            total_seconds = 7200,
            total_text = "120分钟",
            book_count = 1,
            active_days = 3,
            books = { { source_id = "local", stable_id = "a", title = "A", seconds = 7200 } },
            finished = {},
            first_moment = { ymd = "2025-04-01", book = { source_id = "local", stable_id = "a", title = "A" } },
            latest_night = nil,
            hours = zero_hours,
            months = months,
            best_day = "2025-04-01",
            best_day_seconds = 3600,
            best_day_text = "60分钟",
            best_month = 4,
            best_month_seconds = 7200,
            best_month_text = "120分钟",
            longest_session_seconds = 0,
        },
    })
    Assert.is_true(shown_widget ~= nil)
    Assert.is_true(shown_widget:onSwipeCard(nil, { direction = "west" }))
    Assert.eq(shown_widget.index, 2)
end

print("features/rewind/ui_spec OK")
