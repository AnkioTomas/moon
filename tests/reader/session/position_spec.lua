--[[--
reader.session.position 纯计算测试。

@module tests.book.progress_position_spec
--]]

local Assert = require("support.assert")
local Position = require("reader.session.position")

do
    local snapshot = {
        doc_fraction = 0.5,
        identity = { chapter_idx = 2 },
        reading_chapter_idx = 2,
        page = 4,
        total_pages = 10,
        ui = { rolling = { xpointer = "xp" } },
    }
    local toc = { {}, {}, {}, {} }
    local pos = Position.position(snapshot, toc, "第二章")
    Assert.eq(pos.fraction, 0.375)
    Assert.eq(pos.chapter_idx, 2)
    Assert.eq(pos.chapter_title, "第二章")
    Assert.eq(pos.chapter_fraction, 0.5)
    Assert.eq(pos.page, 4)
    Assert.eq(pos.total_pages, 10)
    Assert.eq(pos.locator, "xp")
end

-- 整书文档：目录章序号只标位置，全书比例就是文档比例，不能再按章数折算。
do
    local toc = { {}, {}, {}, {}, {}, {}, {}, {}, {}, {} }
    local pos = Position.position({
        doc_fraction = 0.8, chapter_fraction = 0.3,
        identity = {}, reading_chapter_idx = 5,
    }, toc, "第五章")
    Assert.eq(pos.fraction, 0.8)
    Assert.eq(pos.chapter_idx, 5)
    Assert.eq(pos.chapter_fraction, 0.3)
end

Assert.eq(Position.fraction({ doc_fraction = -1 }, nil), 0)
Assert.eq(Position.fraction({ doc_fraction = 2 }, nil), 1)

-- 源进度：(1, 100] 当百分数；浮点误差略大于 1 仍是读完，不能变成 1%。
local Progress = require("book.progress")
Assert.eq(Progress.clampFraction(1.0000001), 1)
Assert.eq(Progress.clampFraction(1), 1)
Assert.eq(Progress.clampFraction(42), 0.42)
Assert.eq(Progress.clampFraction(1.5), 0.015)
Assert.eq(Progress.clampFraction(101), 1)
Assert.eq(Progress.clampFraction(-0.1), 0)
Assert.eq(Progress.clampFraction("x"), 0)

-- 冷恢复期间仍保存当前章 / 精确位置，但章末不能把全书误标为已读。
do
    local snapshot = {
        doc_fraction = 1, identity = { chapter_idx = 3 },
        chapter = { fallback_fraction = 0.05 },
        ui = { rolling = { xpointer = "last-line" } },
    }
    local pos = Position.position(snapshot, nil)
    Assert.eq(pos.fraction, 0.05)
    Assert.eq(pos.chapter_idx, 3)
    Assert.eq(pos.chapter_fraction, 1)
    Assert.eq(pos.locator, "last-line")
    Assert.eq(Position.fraction(snapshot, {}), 0.05)
    Assert.eq(Position.fraction(snapshot, { {}, {}, {}, {} }), 0.75, "目录恢复后立即用实际章数折算")
    snapshot.identity = {}
    Assert.eq(Position.fraction(snapshot, nil), 1, "整书文档不受冷目录状态影响")
end

-- 全书进度按字数加权（默认）/ 按章数等权。
do
    local toc = { { words = 100 }, { words = 300 }, {} }
    local snap = { doc_fraction = 0.5, identity = { chapter_idx = 2 } }
    -- 缺字数的章取平均 200：(100 + 300*0.5) / 600
    Assert.eq(Position.fraction(snap, toc), 250 / 600)
    require("utils.settings").get("reader").progress_basis = "chapters"
    Assert.eq(Position.fraction(snap, toc), 1.5 / 3)
    require("utils.settings").get("reader").progress_basis = "words"
    Assert.eq(Position.fraction(snap, { {}, {}, {}, {} }), 1.5 / 4, "没有字数退回章数")
end

-- 全书字数校准：缺字数的章均摊「全书字数 - 已知章之和」。
do
    local toc = { { words = 100 }, {}, {} }
    local snap = { doc_fraction = 0.5, identity = { chapter_idx = 3, book = { meta = { words = 500 } } } }
    -- 缺字数章各 200：(100 + 200 + 200*0.5) / 500
    Assert.eq(Position.fraction(snap, toc), 400 / 500)
    snap.identity.book.meta.words = 50
    Assert.eq(Position.fraction(snap, toc), (100 + 100 + 50) / 300, "全书字数小于已知之和时取平均")
end
