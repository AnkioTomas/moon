--[[--
reader.book_notes 离线用例：全书笔记汇总（按章排序、当前章用内存注解）、
章节模式接管原生书签列表、点击跳转（本章定位 / 他章切章带 xpointer）。

@module tests.reader.book_notes_spec
--]]

local Assert = require("support.assert")

local state = { rows = {}, snapshot = nil, goto_calls = {}, shown = nil, closed = 0 }

package.preload["utils.json"] = function()
    local JsonStub = require("support.json_stub")
    return { encode = JsonStub.encode, decode = JsonStub.decode }
end
package.preload["l10n"] = function() return { apply = function() end } end
package.preload["gettext"] = function() return function(s) return s end end
package.preload["book.note_db"] = function()
    return {
        all = function(source_id, stable_id)
            local out = {}
            for _, row in ipairs(state.rows) do
                if row.source_id == source_id and row.stable_id == stable_id then out[#out + 1] = row end
            end
            return out
        end,
    }
end
package.preload["reader.session"] = function()
    return {
        current = function() return state.snapshot end,
        gotoChapter = function(idx, opts)
            state.goto_calls[#state.goto_calls + 1] = { idx = idx, opts = opts }
            return true
        end,
    }
end
package.preload["ui/uimanager"] = function()
    return {
        show = function(_, w) state.shown = w end,
        close = function() state.closed = state.closed + 1 end,
    }
end
package.preload["ui/event"] = function()
    return { new = function(_, name, a) return { name = name, arg = a } end }
end
package.preload["ui.themes.widgets.list"] = function()
    return { new = function(_, o)
        function o:show() state.shown = self end
        function o:close() state.closed = state.closed + 1 end
        return o
    end }
end
package.preload["ui.guard"] = function()
    return { wrap = function(_, fn) return fn end }
end
for _, name in ipairs({ "utils.json", "l10n", "gettext", "book.note_db", "reader.session", "ui/uimanager",
    "ui/event", "ui.themes.widgets.list", "ui.guard", "reader.book_notes" }) do
    package.loaded[name] = nil
end

local BookNotes = require("reader.book_notes")

state.rows = {
    { source_id = "wechat", stable_id = "b1", chapter_idx = 5,
      payload = '[{"text":"五章划线","page":"/body/p[3]/text().0","note":"想法五"}]' },
    { source_id = "wechat", stable_id = "b1", chapter_idx = 2,
      payload = '{"authoritative":true,"items":[{"text":"二章远端","wr_range":"1-2"},{"text":""}]}' },
    { source_id = "wechat", stable_id = "b1", chapter_idx = 3,
      payload = '[{"text":"三章库里旧快照"}]' },
    { source_id = "wechat", stable_id = "other", chapter_idx = 1, payload = '[{"text":"别的书"}]' },
}

-- 汇总：按章序排列，当前章（3）用内存注解替换库里旧快照，空文本与别的书丢掉。
do
    local live = { { text = "三章新划线", pos0 = "/body/p[1]/text().4" } }
    local out = BookNotes.collect("wechat", "b1", 3, live, { [2] = "第二章", [3] = "第三章" })
    Assert.eq(#out, 3)
    Assert.eq(out[1].chapter_idx, 2)
    Assert.eq(out[1].chapter, "第二章")
    Assert.is_nil(out[1].xpointer, "远端未开过章的条目没有位置")
    Assert.eq(out[2].text, "三章新划线")
    Assert.eq(out[2].xpointer, "/body/p[1]/text().4")
    Assert.eq(out[3].chapter_idx, 5)
    Assert.eq(out[3].note, "想法五")
    Assert.eq(out[3].xpointer, "/body/p[3]/text().0")
end

-- 当前章没有库行也照样出现。
do
    local out = BookNotes.collect("wechat", "b1", 9, { { text = "九章" } }, {})
    Assert.eq(out[#out].chapter_idx, 9)
    Assert.eq(out[#out].text, "九章")
end

-- 侧栏书签 / 书摘共用这份汇总，靠 match_table 按类型拆开。空串 drawer / note 当缺省。
do
    local live = {
        { text = "页书签", page = "1" },
        { text = "一段划线", drawer = "lighten", page = "2" },
        { text = "带想法", drawer = "lighten", note = "批注", page = "3" },
        { text = "空抽屉", drawer = "", note = "不算笔记", page = "4" },
        { text = "空备注", drawer = "lighten", note = "", page = "5" },
        { text = "", drawer = "lighten", page = "6" },
    }
    local function texts(match)
        local out = BookNotes.collect("filter", "x", 1, live, {}, match)
        local parts = {}
        for _idx, entry in ipairs(out) do parts[#parts + 1] = entry.text end
        return table.concat(parts, ",")
    end
    Assert.eq(texts(nil), "页书签,一段划线,带想法,空抽屉,空备注", "不过滤时丢掉空文本")
    Assert.eq(texts({ bookmark = true }), "页书签,空抽屉")
    Assert.eq(texts({ highlight = true, note = true }), "一段划线,带想法,空备注")
    Assert.eq(texts({ highlight = true }), "一段划线,空备注")
    Assert.eq(texts({ note = true }), "带想法")
end

local function fakeUi(live)
    local ui = { events = {}, annotation = { annotations = live } }
    function ui:handleEvent(ev) self.events[#self.events + 1] = ev end
    local native_calls = 0
    ui.bookmark = { onShowBookmark = function() native_calls = native_calls + 1 end }
    return ui, function() return native_calls end
end

-- 非章节模式：原样走 KOReader 原生列表。
do
    local ui, native = fakeUi({})
    BookNotes.install(ui)
    state.snapshot = { identity = { source_id = "wechat", stable_id = "b1" } }
    ui.bookmark:onShowBookmark()
    Assert.eq(native(), 1)
    BookNotes.install(ui)
    ui.bookmark:onShowBookmark()
    Assert.eq(native(), 2, "重复 install 不会套两层")
end

-- 章节模式：弹全书列表；本章条目直接定位，他章条目切章并带 xpointer，左键回原生列表。
do
    local ui, native = fakeUi({ { text = "三章新划线", pos0 = "/body/p[1]/text().4" } })
    BookNotes.install(ui)
    state.snapshot = {
        identity = { source_id = "wechat", stable_id = "b1", chapter_idx = 3 },
        chapter = { toc = { { idx = 2, title = "第二章" }, { idx = 3, title = "第三章" }, { idx = 5, title = "第五章" } } },
    }
    state.goto_calls = {}
    ui.bookmark:onShowBookmark()
    Assert.eq(native(), 0)
    local menu = state.shown
    menu.item_table = menu.items
    Assert.eq(#menu.item_table, 3)
    Assert.matches(menu.title, "3")
    Assert.eq(menu.item_table[2].mandatory, "第三章")
    Assert.is_nil(menu.item_table[2].icon)
    Assert.eq(menu.item_table[3].text, "五章划线")
    Assert.eq(menu.item_table[3].icon, "edit_note", "有想法的条目带笔记图标")

    menu.item_table[2].callback()
    Assert.eq(ui.events[1].name, "GotoXPointer")
    Assert.eq(ui.events[1].arg, "/body/p[1]/text().4")
    Assert.eq(#state.goto_calls, 0)

    menu.item_table[3].callback()
    Assert.eq(state.goto_calls[1].idx, 5)
    Assert.eq(state.goto_calls[1].opts.xpointer, "/body/p[3]/text().0")

    menu.item_table[1].callback()
    Assert.eq(state.goto_calls[2].idx, 2)
    Assert.is_nil(state.goto_calls[2].opts.xpointer, "没有位置时落到章首")

    menu.left_callback()
    Assert.eq(state.closed, 1)
    Assert.eq(native(), 1)
end

-- 章节模式：书签和书摘按 match_table 各看各的；带查询的搜索仍走原生列表。
do
    local ui, native = fakeUi({
        { text = "页书签", page = "1" },
        { text = "一段划线", drawer = "lighten", page = "2" },
        { text = "带想法", drawer = "lighten", note = "批注", page = "3" },
    })
    BookNotes.install(ui)
    state.snapshot = {
        identity = { source_id = "filter", stable_id = "x", chapter_idx = 1 },
        chapter = { toc = { { idx = 1, title = "第一章" } } },
    }
    ui.bookmark.match_table = { bookmark = true }
    ui.bookmark:onShowBookmark()
    Assert.eq(native(), 0)
    Assert.eq(#state.shown.items, 1)
    Assert.eq(state.shown.items[1].text, "页书签")
    Assert.matches(state.shown.title, "全书书签")

    ui.bookmark.match_table = { highlight = true, note = true }
    ui.bookmark:onShowBookmark()
    Assert.eq(#state.shown.items, 2)
    Assert.eq(state.shown.items[1].text, "一段划线")
    Assert.is_nil(state.shown.items[1].icon)
    Assert.eq(state.shown.items[2].text, "带想法")
    Assert.eq(state.shown.items[2].icon, "edit_note")
    Assert.matches(state.shown.title, "全书书摘")
    Assert.eq(native(), 0, "书摘过滤后仍是全书列表")

    ui.bookmark.match_table = { search_str = "页", bookmark = true, highlight = true, note = true }
    ui.bookmark:onShowBookmark()
    Assert.eq(native(), 1, "带查询的搜索交给原生列表")
end


-- 有 note.item_actions 时点条目先出动作菜单，不直接跳转。
do
    local Ext = require("utils.extension")
    local ran = {}
    Ext.add("note.item_actions", {
        text = "书摘",
        icon = "share",
        run = function(entry, ctx)
            ran[#ran + 1] = { text = entry.text, has_snapshot = ctx.snapshot ~= nil }
        end,
    })
    local ui, native = fakeUi({ { text = "三章新划线", pos0 = "/body/p[1]/text().4" } })
    BookNotes.install(ui)
    state.rows = {}
    state.snapshot = {
        identity = { source_id = "wechat", stable_id = "b1", chapter_idx = 3 },
        chapter = { toc = { { idx = 3, title = "第三章" } } },
    }
    state.goto_calls = {}
    ui.events = {}
    ui.bookmark:onShowBookmark()
    local menu = state.shown
    menu.items[1].callback()
    Assert.eq(#state.goto_calls, 0, "先不跳转")
    Assert.eq(#ui.events, 0)
    local sheet = state.shown
    Assert.is_true(sheet.centered)
    Assert.eq(sheet.items[1].text, "跳转到原文")
    Assert.eq(sheet.items[2].text, "书摘")
    sheet.on_select("jump")
    Assert.eq(ui.events[1].name, "GotoXPointer")
    sheet.on_select("action:1")
    Assert.eq(ran[1].text, "三章新划线")
    Assert.is_true(ran[1].has_snapshot)
    Assert.eq(native(), 0)
end
