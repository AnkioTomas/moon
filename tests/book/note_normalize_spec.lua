--[[--
book.note.normalize 纯计算测试：注解形态按文档类型分派 + 跨端去重。

回归背景：renderable 曾只认字符串 page，于是分页文档（PDF/CBZ/DjVu）的划线
全被判成不可渲染；而 SessionNote.applyLocal 拿合并结果整体覆盖 doc_settings，
等于每次开书就把用户自己的划线删掉。

@module tests.book.note_normalize_spec
--]]

local Assert = require("support.assert")
local Normalize = require("book.note.normalize")

-- 分页文档（PDF/CBZ）：page 是数字，pos0/pos1 是坐标表
local paging_items = {
    {
        page = 12, datetime = "2026-01-01", drawer = "lighten",
        pos0 = { x = 1, y = 2, page = 12 }, pos1 = { x = 3, y = 4, page = 12 },
        text = "带划线",
    },
    { page = 13, datetime = "2026-01-02", text = "纯书签，无 drawer" },
}

-- rolling 文档（EPUB/TXT）：page 是 xpointer，pos0/pos1 是字符串
local rolling_items = {
    {
        page = "/body/DocFragment[3]/body/p[1]/text()[1].0",
        datetime = "2026-01-03", drawer = "lighten",
        pos0 = "/body/DocFragment[3]/body/p[1]/text()[1].0",
        pos1 = "/body/DocFragment[3]/body/p[1]/text()[1].9",
        text = "epub 划线",
    },
}

-- ── 分页文档的本地划线必须保留 ──
do
    local merged = Normalize.merge({}, paging_items, true)
    Assert.len(merged, 2, "分页文档的划线不能被丢弃")
    Assert.eq(merged[1].page, 12)
    Assert.is_true(Normalize.renderable(paging_items[1], true))
    -- 带 drawer 但缺坐标表的仍然不可渲染（drawSavedHighlight 会崩）
    Assert.is_false(Normalize.renderable(
        { page = 5, drawer = "lighten", pos0 = "str", pos1 = "str" }, true))
end

-- ── rolling 文档保持原有约束 ──
do
    Assert.len(Normalize.merge({}, rolling_items, false), 1)
    Assert.is_true(Normalize.renderable(rolling_items[1], false))
    -- 带 drawer 缺 pos0/pos1 → 不可渲染
    Assert.is_false(Normalize.renderable(
        { page = "/body/x", drawer = "lighten" }, false))
end

-- ── 异类不得混入：KOReader 按首条 page 类型判定整个数组归属 ──
do
    Assert.len(Normalize.merge(paging_items, {}, false), 0,
        "数字 page 混进 rolling 文档会让整份注解被搬走")
    Assert.len(Normalize.merge(rolling_items, {}, true), 0,
        "字符串 page 混进 paging 文档同理")
end

-- ── 跨端去重：远端与本地同一条只保留一条 ──
do
    local remote = { {
        page = "/body/a", datetime = "x", text = "同一句",
    } }
    local locals = { { page = "/body/a", datetime = "x", text = "同一句" } }
    Assert.len(Normalize.merge(remote, locals, false), 1, "同一条划线不应显示两遍")

    -- 本地独有的条目要保留
    local extra = { { page = "/body/b", datetime = "y", text = "本地独有" } }
    Assert.len(Normalize.merge(remote, extra, false), 2)

end

-- ── 无选中文本的纯书签不能互相判重 ──
do
    local remote = { { page = "/body/a", datetime = "r", text = "" } }
    local locals = {
        { page = "/body/b", datetime = "l1" },
        { page = "/body/c", datetime = "l2", text = "" },
    }
    Assert.len(Normalize.merge(remote, locals, false), 3,
        "无文本的书签彼此没有区分度，不该被当成同一条")
end

-- ── 本地已同步条目在远端未报时仍保留（宁可漏云端删除，不可清本地）──
do
    local locals = { {
        page = "/body/c", datetime = "z", text = "云端这次没报",
    } }
    Assert.len(Normalize.merge({}, locals, false), 1)
end

-- ── clean：total_pages 回填与必需字段过滤 ──
do
    local cleaned = Normalize.clean({
        { datetime = "d1", page = 3, text = "ok" },
        { text = "缺 datetime，丢弃" },
        { datetime = "d2", text = "缺定位字段，丢弃" },
    }, 100)
    Assert.len(cleaned, 1)
    Assert.eq(cleaned[1].total_pages, 100)
end

-- ── clean：空串 note/drawer → nil（月读源 PHP 缺省 ""；Lua 空串为真会把高亮判成笔记）──
do
    local cleaned = Normalize.clean({
        {
            datetime = "d1", page = "/body/a", drawer = "lighten",
            note = "", text = "纯高亮",
            pos0 = "/body/a.0", pos1 = "/body/a.1",
        },
        {
            datetime = "d2", page = "/body/b", drawer = "",
            note = "有备注", text = "",
        },
        {
            datetime = "d3", page = "/body/c", drawer = "lighten",
            note = "真笔记", text = "带备注的划线",
            pos0 = "/body/c.0", pos1 = "/body/c.1",
        },
    })
    Assert.len(cleaned, 3)
    Assert.is_nil(cleaned[1].note, "空备注必须变成 nil，否则 KOReader 判成笔记")
    Assert.eq(cleaned[1].drawer, "lighten")
    Assert.is_nil(cleaned[2].drawer, "空 drawer 必须变成 nil，否则书签被当成划线")
    Assert.eq(cleaned[2].note, "有备注")
    Assert.eq(cleaned[3].note, "真笔记")
    Assert.eq(cleaned[3].drawer, "lighten")
end

-- ── payload：权威快照带外层元数据；非权威为裸数组 ──
do
    local items = { { page = "/body/a" } }
    local wire = { packed = Normalize.pack(items, true), bare = Normalize.pack(items), num = 5 }
    package.loaded["utils.json"] = {
        decode = function(s)
            if wire[s] == nil then error("bad json") end
            return wire[s]
        end,
    }
    local unpacked, authoritative = Normalize.decode("packed")
    Assert.eq(unpacked, items)
    Assert.is_true(authoritative)
    local bare, bare_authoritative = Normalize.decode("bare")
    Assert.eq(bare, items)
    Assert.is_false(bare_authoritative)
    Assert.is_nil(Normalize.decode("broken"), "非法 JSON 返回 nil")
    Assert.is_nil(Normalize.decode("num"), "非表返回 nil")
    package.loaded["utils.json"] = nil
end

do -- 分页文档：远端与本地是两份不同的 pos 表，内容相同即去重
    local function hl() return { page = 3, drawer = "lighten", text = "t",
        pos0 = { page = 3, x = 10, y = 20 }, pos1 = { page = 3, x = 30, y = 20 } } end
    Assert.len(Normalize.merge({ hl() }, { hl() }, true), 1)
    local moved = hl(); moved.pos1.x = 31
    Assert.len(Normalize.merge({ hl() }, { moved }, true), 2)
end

-- ── 历史膨胀：同一条无文本位置记录重复数千次，清洗和合并都要压回去 ──
do
    local marker = {
        datetime = "2026-11-03 14:54:54",
        page = "/html/body/div[2]/p[431]/text()[1].37",
        pageno = 45,
        total_pages = 448,
    }
    local highlight = {
        datetime = "2026-11-03 15:00:00",
        page = "/html/body/div[2]/p[10]/text()[1].0",
        pos0 = "/html/body/div[2]/p[10]/text()[1].0",
        pos1 = "/html/body/div[2]/p[10]/text()[1].8",
        drawer = "lighten",
        text = "真正的高亮",
    }
    local bloated = {}
    for _i = 1, 4096 do bloated[#bloated + 1] = marker end
    bloated[#bloated + 1] = highlight
    bloated[#bloated + 1] = highlight

    local cleaned = Normalize.clean(bloated)
    Assert.len(cleaned, 2, "4096 份重复位置记录应压成 1 条，高亮保留")
    local _kept, cleaned_dups = Normalize.unique(bloated)
    Assert.eq(cleaned_dups, 4096, "4096 份位置拷贝 + 1 份重复高亮都应计入")
    Assert.len(_kept, 2)
    Assert.eq(cleaned[1].page, marker.page)
    Assert.eq(cleaned[2].text, "真正的高亮")

    local merged, dropped, deduped = Normalize.merge(bloated, bloated, false)
    Assert.eq(dropped, 0)
    Assert.len(merged, 2, "合并两侧各有一份膨胀拷贝时不能再翻倍")
    Assert.is_true(deduped >= 4096, "两侧重复都应计入 deduped，守卫才能放行清理")
    local again = Normalize.merge(merged, merged, false)
    Assert.len(again, 2, "把合并结果再合并一次不得膨胀")
end
