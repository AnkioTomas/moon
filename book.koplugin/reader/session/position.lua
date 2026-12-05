--[[--
阅读位置的纯计算：不访问 KOReader UI、数据库或网络。

@module koplugin.book.reader.session.position
--]]

local clampFraction = require("book.progress").clamp01

local Position = {}

--- 章内比例 → 全书比例。"words"：按目录字数加权（缺字数的章按全书字数的余量均摊，没有全书字数取已知章平均，一章字数都没有退回章数）；
--- "chapters"：每章等权。
---@param toc table[]
---@param idx integer
---@param frac number 章内比例，已 clamp
---@param basis string|nil
---@param book_words integer|nil 全书字数（books.meta.words），用来摊给缺字数的章
---@return number
local function weighted(toc, idx, frac, basis, book_words)
    local count = #toc
    if basis == "chapters" then return ((idx - 1) + frac) / count end
    local sum, known = 0, 0
    for _i, ch in ipairs(toc) do
        local w = tonumber(ch.words)
        if w and w > 0 then sum, known = sum + w, known + 1 end
    end
    if known == 0 then return ((idx - 1) + frac) / count end
    local avg = sum / known
    local missing = #toc - known
    -- 全书字数比已知章之和大，差额才是缺字数章共有的字数；否则只能取已知章平均。
    if missing > 0 and book_words and book_words > sum then avg = (book_words - sum) / missing end
    local before, total, cur = 0, 0, avg
    for i, ch in ipairs(toc) do
        local w = tonumber(ch.words)
        if not w or w <= 0 then w = avg end
        total = total + w
        if i < idx then before = before + w elseif i == idx then cur = w end
    end
    return (before + cur * frac) / total
end

--- 只有按章会话才折算：整书文档的 doc_frac 已是全书比例，
--- 目录章序号只标位置，再按章数折算会把进度算歪。
local function wholeFraction(doc_frac, identity, toc, fallback_fraction)
    local idx = identity and identity.chapter_idx
    if not idx then return clampFraction(doc_frac) end
    if not toc or #toc <= 0 then return clampFraction(fallback_fraction or doc_frac) end
    idx = tonumber(idx) or 1
    local basis = require("utils.settings").get("reader").progress_basis
    local meta = identity.book and identity.book.meta
    return clampFraction(weighted(toc, idx, clampFraction(doc_frac), basis, meta and tonumber(meta.words)))
end

---@param snapshot table|nil
---@param toc table[]|nil
---@return number
function Position.fraction(snapshot, toc)
    if not snapshot then return 0 end
    return wholeFraction(snapshot.doc_fraction, snapshot.identity, toc,
        snapshot.chapter and snapshot.chapter.fallback_fraction)
end

---@param snapshot table|nil
---@param toc table[]|nil
---@param chapter_title string|nil
---@return table
function Position.position(snapshot, toc, chapter_title)
    snapshot = snapshot or {}
    local identity = snapshot.identity or {}
    local chapter_idx = identity.chapter_idx or snapshot.reading_chapter_idx
    local chapter_fraction
    if chapter_idx then
        chapter_fraction = clampFraction(snapshot.chapter_fraction or snapshot.doc_fraction)
    end
    local page = tonumber(snapshot.page)
    local total_pages = tonumber(snapshot.total_pages)
    return {
        fraction = Position.fraction(snapshot, toc),
        chapter_idx = chapter_idx,
        chapter_title = chapter_title,
        chapter_fraction = chapter_fraction,
        page = page and page > 0 and math.floor(page) or nil,
        total_pages = total_pages and total_pages > 0 and math.floor(total_pages) or nil,
        locator = snapshot.ui and snapshot.ui.rolling and snapshot.ui.rolling.xpointer or nil,
    }
end

return Position
