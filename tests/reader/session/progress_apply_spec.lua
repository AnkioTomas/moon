--[[--
reader.session.progress 位置恢复：XPointer > 页码 > 比例的降级顺序。

比例会随字号排版漂移，只能当兜底；精确坐标不可用时才允许退回它。

@module tests.reader.session.progress_apply_spec
--]]

local Assert = require("support.assert")

local pending_row
local identity = { source_id = "moon", stable_id = "b1", chapter_idx = 3 }

package.preload["ui/uimanager"] = function()
    return {
        show = function() end,
        -- UIManager:nextTick(fn)：冒号调用时首参是 self。
        nextTick = function(_, fn) fn() end,
    }
end
package.preload["ui/widget/infomessage"] = function()
    return { new = function(_, opts) return opts end }
end
package.preload["ui/widget/confirmbox"] = function()
    return { new = function(_, opts) return opts end }
end
package.preload["ui/event"] = function()
    return { new = function(_, name, ...) return { name = name, args = { ... } } end }
end
package.preload["reader.session.toc"] = function()
    return {
        list = function() return {} end,
        current = function() return { title = "" } end,
        chapterFraction = function() return 0 end,
    }
end
package.preload["reader.session"] = function()
    return {
        current = function() return nil end,
        gotoChapter = function() return false end,
    }
end
package.preload["logger"] = function()
    return { dbg = function() end, warn = function() end, info = function() end }
end
package.preload["book.progress_db"] = function()
    return { get = function() return pending_row end }
end

for _, name in ipairs({
    "ui/uimanager", "reader.session", "reader.session.toc",
    "book.progress_db", "book.progress", "reader.session.progress",
}) do
    package.loaded[name] = nil
end

local Progress = require("reader.session.progress")

--- 造一个 rolling（重排版）文档：xpointer 有效性由 valid 集合决定。
---@param valid table<string, boolean>
local function rollingUI(valid)
    local log = { goto_xpointer = {}, from_proportion = 0, saved = {}, flushed = 0, restoring_during_goto = {} }
    local ui
    ui = {
        document = {
            isXPointerInDocument = function(_, xp) return valid[xp] == true end,
            getXPointerFromProportion = function(_, pct)
                log.from_proportion = log.from_proportion + 1
                return "xp:from_pct:" .. tostring(pct)
            end,
        },
        rolling = {
            xpointer = "xp:current",
            onGotoXPointer = function(_, xp)
                log.restoring_during_goto[#log.restoring_during_goto + 1] = ui._restoring_position == true
                log.goto_xpointer[#log.goto_xpointer + 1] = xp
            end,
        },
        doc_settings = {
            saveSetting = function(_, k, v) log.saved[k] = v end,
            flush = function() log.flushed = log.flushed + 1 end,
        },
    }
    return log, ui
end

--- 造一个 paging（固定版式）文档：只有页码，没有 xpointer。
---@param page_count integer
local function pagingUI(page_count)
    local log = { events = {}, saved = {}, flushed = 0 }
    return log, {
        document = { getPageCount = function() return page_count end },
        paging = {},
        view = { state = { page = 7 } },
        handleEvent = function(_, ev) log.events[#log.events + 1] = ev end,
        doc_settings = {
            saveSetting = function(_, k, v) log.saved[k] = v end,
            flush = function() log.flushed = log.flushed + 1 end,
        },
    }
end

-- ── locator 有效：直接用 XPointer，不碰比例折算 ──────────────
do
    local log, ui = rollingUI({ ["xp:saved"] = true })
    pending_row = { chapter_idx = 3, chapter_fraction = 0.5, locator = "xp:saved" }
    Progress.applyLocalPending({ identity = identity, ui = ui })

    Assert.len(log.goto_xpointer, 1)
    Assert.eq(log.goto_xpointer[1], "xp:saved")
    Assert.eq(log.from_proportion, 0, "有精确坐标就不该按比例折算")
    Assert.is_true(log.restoring_during_goto[1], "跳转时打上恢复标志，避免翻页动画")
    Assert.is_nil(ui._restoring_position, "nextTick 后清掉恢复标志")
    -- sidecar 同步落盘，供原生阅读器下次开书使用
    Assert.eq(log.saved.last_xpointer, "xp:current")
    Assert.eq(log.saved.percent_finished, 0.5)
    Assert.eq(log.flushed, 1)
end

-- ── locator 不属于本文档：回落比例，绝不乱跳 ─────────────────
do
    local log, ui = rollingUI({ ["xp:other"] = true })
    pending_row = { chapter_idx = 3, chapter_fraction = 0.25, locator = "xp:stale" }
    Progress.applyLocalPending({ identity = identity, ui = ui })

    Assert.eq(log.from_proportion, 1, "失效坐标应回落到比例")
    Assert.len(log.goto_xpointer, 1)
    Assert.eq(log.goto_xpointer[1], "xp:from_pct:0.25")
end

-- ── 固定版式：总页数一致时认页码 ────────────────────────────
do
    local log, ui = pagingUI(300)
    pending_row = { chapter_idx = 3, chapter_fraction = 0.9, page = 42, total_pages = 300 }
    Progress.applyLocalPending({ identity = identity, ui = ui })

    Assert.len(log.events, 1)
    Assert.eq(log.events[1].name, "GotoPage")
    Assert.eq(log.events[1].args[1], 42, "页数没变，页码就是精确坐标")
    Assert.eq(log.saved.last_page, 7)
end

-- ── 固定版式：总页数变了，页码失去意义，回落比例 ──────────────
do
    local log, ui = pagingUI(280)
    pending_row = { chapter_idx = 3, chapter_fraction = 0.5, page = 42, total_pages = 300 }
    Progress.applyLocalPending({ identity = identity, ui = ui })

    Assert.len(log.events, 1)
    Assert.eq(log.events[1].args[1], 140, "0.5 × 280 页")
end

-- ── 章序号不匹配：不恢复，locator 是章内坐标 ─────────────────
do
    local log, ui = rollingUI({ ["xp:saved"] = true })
    pending_row = { chapter_idx = 9, chapter_fraction = 0.5, locator = "xp:saved" }
    Progress.applyLocalPending({ identity = identity, ui = ui })

    Assert.len(log.goto_xpointer, 0)
    Assert.eq(log.from_proportion, 0)
    Assert.eq(log.flushed, 0)
end

-- ── 什么坐标都没有：不动文档 ─────────────────────────────────
do
    local log, ui = rollingUI({})
    pending_row = { chapter_idx = 3 }
    Progress.applyLocalPending({ identity = identity, ui = ui })

    Assert.len(log.goto_xpointer, 0)
    Assert.eq(log.flushed, 0)
end

-- ── 整本书：sidecar 缺失（停在开头）时用本地记录回落 ─────────
do
    local book_identity = { source_id = "moon", stable_id = "b9" }
    local log, ui = rollingUI({ ["xp:saved"] = true })
    pending_row = { fraction = 0.4, locator = "xp:saved" }
    Progress.applyLocalPending({ identity = book_identity, ui = ui, doc_fraction = 0 })

    Assert.len(log.goto_xpointer, 1)
    Assert.eq(log.goto_xpointer[1], "xp:saved")
    Assert.eq(log.saved.percent_finished, 0.4)
end

-- ── 整本书：给出了精确坐标，百分比接近也要跳过去 ─────────
do
    local book_identity = { source_id = "moon", stable_id = "b9" }
    local log, ui = rollingUI({ ["xp:saved"] = true })
    pending_row = { fraction = 0.4, locator = "xp:saved" }
    Progress.applyLocalPending({ identity = book_identity, ui = ui, doc_fraction = 0.4 })

    Assert.len(log.goto_xpointer, 1)
    Assert.eq(log.goto_xpointer[1], "xp:saved")
    Assert.eq(log.from_proportion, 0, "有精确坐标就不按百分比跳")
end

-- ── 整本书：页首 xpointer 和边车字符 xpointer 在同一页，不跳 ─
do
    local book_identity = { source_id = "moon", stable_id = "b9" }
    local log, ui = rollingUI({ ["xp:page"] = true, ["xp:current"] = true })
    ui.document.getPageFromXPointer = function(_, xp)
        if xp == "xp:page" or xp == "xp:current" then return 80 end
        return 1
    end
    pending_row = {
        fraction = 0, chapter_idx = 13, locator = "xp:page",
        extra = { offset = 2075, at_fraction = 0 },
    }
    Progress.applyLocalPending({ identity = book_identity, ui = ui, doc_fraction = 0.19 })

    Assert.len(log.goto_xpointer, 0, "同一页不因为坐标串不同就跳到 0%")
    Assert.eq(log.flushed, 0)
end

-- ── 整本书：XPointer 相同就是同一处，比例漂移也不跳 ─────────
do
    local book_identity = { source_id = "moon", stable_id = "b9" }
    local log, ui = rollingUI({ ["xp:saved"] = true })
    ui.rolling.xpointer = "xp:saved"
    pending_row = { fraction = 0.8, locator = "xp:saved" }
    Progress.applyLocalPending({ identity = book_identity, ui = ui, doc_fraction = 0.2 })

    Assert.len(log.goto_xpointer, 0)
    Assert.eq(log.flushed, 0)
end

-- ── 整本书：边车停在旧位置，pending 已被同步改写 → 跳到 pending ─
do
    local book_identity = { source_id = "moon", stable_id = "b9" }
    local log, ui = rollingUI({ ["xp:saved"] = true })
    pending_row = { fraction = 0.62, locator = "xp:saved" }
    Progress.applyLocalPending({ identity = book_identity, ui = ui, doc_fraction = 0.15 })

    Assert.len(log.goto_xpointer, 1)
    Assert.eq(log.goto_xpointer[1], "xp:saved")
    Assert.eq(log.saved.percent_finished, 0.62)
    Assert.eq(log.flushed, 1)
end

-- ── 整本书：旧 XPointer 不属于本文档，按 pending 比例回落 ───
do
    local book_identity = { source_id = "moon", stable_id = "b9" }
    local log, ui = rollingUI({})
    pending_row = { fraction = 0.55, locator = "xp:stale" }
    Progress.applyLocalPending({ identity = book_identity, ui = ui, doc_fraction = 0.1 })

    Assert.eq(log.from_proportion, 1)
    Assert.eq(log.goto_xpointer[1], "xp:from_pct:0.55")
    Assert.eq(log.flushed, 1)
end

-- ── 整本书：本地记录就在开头 → 不动文档 ─────────────────────
do
    local book_identity = { source_id = "moon", stable_id = "b9" }
    local log, ui = rollingUI({})
    pending_row = { fraction = 0 }
    Progress.applyLocalPending({ identity = book_identity, ui = ui, doc_fraction = 0 })

    Assert.len(log.goto_xpointer, 0)
    Assert.eq(log.flushed, 0)
end

-- ── 整本书（固定版式）：第 1 页的比例是 1/总页数，也算「停在开头」────
do
    local book_identity = { source_id = "moon", stable_id = "b9" }
    local log, ui = pagingUI(300)
    pending_row = { fraction = 0.5, page = 42, total_pages = 300 }
    Progress.applyLocalPending({
        identity = book_identity, ui = ui,
        page = 1, total_pages = 300, doc_fraction = 1 / 300,
    })

    Assert.len(log.events, 1)
    Assert.eq(log.events[1].name, "GotoPage")
    Assert.eq(log.events[1].args[1], 42)
end

-- ── 整本书：固定版式已在记录的那一页 → 不回落 ───────────────
do
    local book_identity = { source_id = "moon", stable_id = "b9" }
    local log, ui = pagingUI(300)
    pending_row = { fraction = 0.5, page = 42, total_pages = 300 }
    Progress.applyLocalPending({
        identity = book_identity, ui = ui,
        page = 42, total_pages = 300, doc_fraction = 0.14,
    })

    Assert.len(log.events, 0)
    Assert.eq(log.flushed, 0)
end

-- ── 整本书：固定版式边车停在旧页，总页数一致 → 跳到记录页 ───
do
    local book_identity = { source_id = "moon", stable_id = "b9" }
    local log, ui = pagingUI(300)
    pending_row = { fraction = 0.5, page = 42, total_pages = 300 }
    Progress.applyLocalPending({
        identity = book_identity, ui = ui,
        page = 10, total_pages = 300, doc_fraction = 10 / 300,
    })

    Assert.len(log.events, 1)
    Assert.eq(log.events[1].name, "GotoPage")
    Assert.eq(log.events[1].args[1], 42)
    Assert.eq(log.flushed, 1)
end

for _, name in ipairs({
    "ui/uimanager", "ui/widget/infomessage", "ui/widget/confirmbox", "ui/event",
    "reader.session.toc", "reader.session", "logger",
    "book.progress_db", "book.progress", "reader.session.progress",
}) do
    package.preload[name] = nil
    package.loaded[name] = nil
end
