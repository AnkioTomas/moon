--[[-- reader.context.pagesText：按页区间取全文（章节摘要用）；分页文档可只取两头。 --]]

local Assert = require("support.assert")
package.preload["reader.session"] = function()
    return { current = function() return { page = 1 } end }
end
local Context = require("reader.context")

-- 滚动文档：逐页取本页与下一页起点 xpointer 之间的文字
local asked = {}
local rolling = {
    rolling = {},
    document = {
        getPageXPointer = function(_doc, page) return "xp" .. page end,
        getTextFromXPointers = function(_doc, from, to)
            asked[#asked + 1] = from .. "-" .. to
            return "  " .. from .. "\r\n段  "
        end,
    },
}
Assert.eq(Context.pagesText(rolling, 3, 5), "xp3\n段\n\nxp4\n段")
Assert.eq(table.concat(asked, ","), "xp3-xp4,xp4-xp5")
-- 给了开头 / 结尾上限：大章不再整段读进内存，只取两头几页
asked = {}
Assert.eq(Context.pagesText(rolling, 1, 1001, 4, 4), "xp1\n段\n……\nxp1000\n段")
Assert.eq(table.concat(asked, ","), "xp1-xp2,xp1000-xp1001", "1000 页的章只取了 2 页")

-- 分页文档：逐页拼接，跳过空页，不含 end_page
local paging = {
    document = {
        getTextBoxes = function(_doc, page)
            if page == 2 then return {} end
            return { { { word = "p" .. page } } }
        end,
    },
}
Assert.eq(Context.pagesText(paging, 1, 4), "p1\n\np3")

-- 分页文档给了开头 / 结尾上限：只取够两头，中间的页不碰
local touched = {}
paging.document.getTextBoxes = function(_doc, page)
    touched[#touched + 1] = page
    return { { { word = "p" .. page } } }
end
Assert.eq(Context.pagesText(paging, 1, 41, 4, 3), "p1\n\np2\n……\np40")
Assert.eq(table.concat(touched, ","), "1,2,40", "40 页的章只取了 3 页")
-- 两头相接：不加省略号，每页只取一次
touched = {}
Assert.eq(Context.pagesText(paging, 1, 4, 4, 100), "p1\n\np2\n\np3")
Assert.eq(table.concat(touched, ","), "1,2,3")

-- 空区间
Assert.eq(Context.pagesText(paging, 5, 5), "")
Assert.eq(Context.pagesText(rolling, 6, 2), "")

-- 文档取字抛错：当作没有文字
rolling.document.getTextFromXPointers = function() error("boom") end
Assert.eq(Context.pagesText(rolling, 1, 3), "")

-- 208 页无目录扫描版 PDF：只走 getPageTextBoxes，不碰 getTextBoxes；前 3 页 + 中点 + 末页均为空立即判定纯图文档
local scanned_pages = 0
local scanned_ui = {
    document = {
        getPageCount = function() return 208 end,
        getPageTextBoxes = function()
            scanned_pages = scanned_pages + 1
            return {}
        end,
        getTextBoxes = function()
            error("must not call kopt getTextBoxes")
        end,
    },
}
Assert.is_nil(Context.chapterText(scanned_ui, 1, 0))
Assert.eq(scanned_pages, 5, "208 页扫描版 PDF 抽样 5 页即停，不整本扫穿")

-- 扉页 / 插图连续几页为空、后面有正文：未达连续 16 页阈值时继续取字，遇到正文重置空页计数
local frontmatter_ui = {
    document = {
        getPageTextBoxes = function(_doc, page)
            if page <= 5 then return {} end
            return { { { word = "正文" .. page } } }
        end,
        getTextBoxes = function()
            error("must not call kopt getTextBoxes")
        end,
    },
}
Assert.eq(Context.pagesText(frontmatter_ui, 1, 20, 8, 8), "正文6\n\n正文7\n……\n正文19")

-- 章起止页：有目录时按章切；固定版式末章算上末页；无目录 = 整本。
local toc_ui = {
    document = { getPageCount = function() return 12 end },
    toc = {
        toc = { { title = "a" }, { title = "b" } },
        isChapterStart = function(_self, page) return page == 1 or page == 6 or page == 10 end,
        getPreviousChapter = function(_self, page)
            if page < 6 then return 1 end
            if page < 10 then return 6 end
            return 10
        end,
        getNextChapter = function(_self, page)
            if page == 1 then return 6 end
            if page == 6 then return 10 end
        end,
    },
}
local rs, re
rs, re = Context.chapterRange(toc_ui, 7, 0)
Assert.eq(rs, 6, "第 7 页所在章从第 6 页起")
Assert.eq(re, 10)
rs, re = Context.chapterRange(toc_ui, 7, 1)
Assert.eq(rs, 10, "下一章从第 10 页起")
Assert.eq(re, 13, "末章到文档末页之后（固定版式含末页）")
Assert.is_nil(Context.chapterRange(toc_ui, 11, 1), "最后一章没有下一章")
rs, re = Context.chapterRange(scanned_ui, 3, 0)
Assert.eq(rs, 1, "无目录 = 整本")
Assert.eq(re, 209, "固定版式含末页")

-- 时间片版：首批走 scheduleIn，回调必在句柄返回之后；冲刷后与同步版同一份文字。
local Stubs = require("support.stubs")
local async_ui = {
    document = {
        getTextBoxes = function(_doc, page) return { { { word = "p" .. page } } } end,
    },
}
local got
local handle = Context.pagesTextAsync(async_ui, 1, 4, nil, nil, function(text) got = text end)
Assert.is_nil(got, "首批不同步跑，句柄先返回")
Stubs.flush()
Assert.eq(got, "p1\n\np2\n\np3")

local got2
local h2 = Context.pagesTextAsync(async_ui, 1, 4, nil, nil, function(text) got2 = text end)
h2.cancel()
Stubs.flush()
Assert.is_nil(got2, "取消后不再回调")

-- chapterTextAsync：无文字层的扫描版给 nil（与 chapterText 同语义）。
local async_nil
Context.chapterTextAsync(scanned_ui, 1, 209, function(text) async_nil = text end)
Stubs.flush()
Assert.is_nil(async_nil, "扫描版无文字层给 nil")

-- 文档被关了：当空结果收尾（chapterTextAsync 归一成 nil），不让调用方永远等。
local closed_ui = { document = { getTextBoxes = function() return { { { word = "x" } } } end } }
local closed_cb
local closed_handle = Context.chapterTextAsync(closed_ui, 1, 3, function(text) closed_cb = text end)
closed_ui.document = nil
Stubs.flush()
Assert.is_nil(closed_cb)
Assert.is_true(type(closed_handle.cancel) == "function")

return true
