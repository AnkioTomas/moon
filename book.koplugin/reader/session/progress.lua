--[[--
阅读期进度：从会话快照采样、落本地、开书拉云端并处理冲突、把选定位置应用到文档。
数据与上行同步在 ``book.progress``；这里只做阅读器侧的事。

@module koplugin.book.reader.session.progress
--]]

local logger = require("utils.log")
local ProgressDB = require("book.progress_db")
local Progress = require("book.progress")
local Position = require("reader.session.position")
local Text = require("utils.text")
local T = require("ffi/util").template
local _ = require("gettext")

local ReaderProgress = {}

--- 当前 ProgressPosition；位置完全来自 ReaderSession 快照。
---@param snapshot ReaderSessionSnapshot
---@param current BookChapter|false|nil 调用方已算出的 Toc.current（false = 不在任何章）；nil 现算
---@return ProgressPosition
function ReaderProgress.position(snapshot, current)
    local Toc = require("reader.session.toc")
    if current == nil then current = Toc.current(snapshot) end
    local position = Position.position(snapshot, Toc.list(snapshot), current and current.title or nil)
    if position.chapter_idx then
        position.chapter_fraction = Toc.chapterFraction(snapshot) or position.chapter_fraction
    end
    return position
end

--- 把跳转结果落到 sidecar，让原生阅读器下次开书就在这个位置。
---
--- 只写打开中的 ``ui.doc_settings``：``DocSettings:open`` 每次都从磁盘新建实例，
--- 另开一份写盘会在关书 flush 时被 ReaderUI 那份整体覆盖。
---@param ui table
---@param pct number 已 clamp 的文档内比例
local function saveDocSettings(ui, pct)
    local settings = ui.doc_settings
    if not settings then return end
    -- 阅读进度的 fraction 可能是占位 0。跳转已经落到真实页后，边车记文档自己的比例。
    local document = ui.document
    if document and type(document.getXPointer) == "function"
        and type(document.getProportionFromXPointer) == "function" then
        local ok, value = pcall(function()
            return document:getProportionFromXPointer(document:getXPointer())
        end)
        value = ok and tonumber(value) or nil
        if value and value > 0 then pct = value end
    end
    settings:saveSetting("percent_finished", pct)
    if ui.rolling and ui.rolling.xpointer then
        settings:saveSetting("last_xpointer", ui.rolling.xpointer)
    elseif ui.paging and ui.view then
        settings:saveSetting("last_page", ui.view.state and ui.view.state.page)
    end
    settings:flush()
end

--- 精确定位：rolling 文档的 XPointer。跳转成功返回 true。
---
--- 必须先验 ``isXPointerInDocument``：换源、换版本或章节文件变了之后，
--- 旧 XPointer 会把读者扔到文档里一个毫不相干的位置。
---@param ui table
---@param locator string|nil
---@return boolean
local function gotoLocator(ui, locator)
    if type(locator) ~= "string" or locator == "" then return false end
    local doc = ui.document
    if not doc or not doc.isXPointerInDocument then return false end
    local ok, inside = pcall(doc.isXPointerInDocument, doc, locator)
    if not ok or not inside then return false end
    if ui.rolling then
        ui.rolling:onGotoXPointer(locator)
    elseif ui.link then
        ui.link:onGotoXPointer(locator)
    else
        return false
    end
    return true
end

--- 精确定位：固定版式的页码。跳转成功返回 true。
---
--- 只有总页数与记录时一致才认页码：重新排版后同一个页码是另一个位置。
---@param ui table
---@param pos ProgressPosition|nil
---@return boolean
local function gotoPage(ui, pos)
    local page = pos and tonumber(pos.page)
    local recorded_total = pos and tonumber(pos.total_pages)
    local doc = ui.document
    if not page or not recorded_total or not doc or not doc.getPageCount then return false end
    local total = doc:getPageCount()
    if not total or total ~= recorded_total or page < 1 or page > total then return false end
    local Event = require("ui/event")
    ui:handleEvent(Event:new("GotoPage", math.floor(page)))
    return true
end

--- 按文档内比例跳转：流式文档走 XPointer，否则按页码。
---@param ui table
---@param pct number
function ReaderProgress.gotoFraction(ui, pct)
    pct = Progress.clampFraction(pct)
    local doc = ui.document
    local xptr = doc.getXPointerFromProportion and doc:getXPointerFromProportion(pct)
    if xptr and ui.rolling then
        ui.rolling:onGotoXPointer(xptr)
    elseif xptr and ui.link then
        ui.link:onGotoXPointer(xptr)
    else
        local total = doc:getPageCount() or 1
        local Event = require("ui/event")
        ui:handleEvent(Event:new("GotoPage", math.max(1, math.min(total, math.floor(pct * total + 0.5)))))
    end
end

--- 把一个位置应用到当前文档，并同步落 sidecar。
---
--- 按精度降级：XPointer > 页码 > 比例。比例会随字号、边距、字体变化漂移，
--- 同一本书在两台设备上算出的比例根本对不齐，所以它只是最后的兜底手段。
---
--- 恢复位置会从开头跳到上次阅读处：paged / rolling 都会发 PageChangeAnimation，
--- 翻页动画补丁会当成前进翻页播一次（彩屏 HTML 上尤其明显）。临时打标让
--- features/animation 的 onPageChangeAnimation 跳过；下一拍清掉。
---@param ui table
---@param pos ProgressPosition|nil 位置；缺精确坐标时退回 pct
---@param pct number 文档内比例，最后手段
local function applyPosition(ui, pos, pct)
    pct = Progress.clampFraction(pct)
    ui._restoring_position = true
    -- 跳转抛错也要清标志，否则整个会话的翻页动画都被关掉；错误清完再抛。
    local ok, err = pcall(function()
        if not gotoLocator(ui, pos and pos.locator) and not gotoPage(ui, pos) then
            ReaderProgress.gotoFraction(ui, pct)
        end
        saveDocSettings(ui, pct)
    end)
    require("ui/uimanager"):nextTick(function()
        ui._restoring_position = nil
    end)
    if not ok then error(err, 0) end
end

--- 阅读器是否还停在文档开头（sidecar 没能给出位置）。
--- 固定版式的「第 1 页」换算出的比例是 1/总页数，不是 0，不能当成「已在别处」，
--- 否则整本 PDF / 未分页文档的回落永远不会触发。
---@param snapshot ReaderSessionSnapshot
---@return boolean
local function atDocumentStart(snapshot)
    if (tonumber(snapshot.page) or 1) > 1 then return false end
    local frac = Progress.clampFraction(snapshot.doc_fraction)
    local total = tonumber(snapshot.total_pages) or 0
    local eps = (total > 0 and 1 / total or 0) + 1e-9
    return frac <= eps
end

--- 百分比只认显示出来的一位小数。静读天下的 .po 也只存这一位，差不到这一位是舍入。
---@param fraction number|nil
---@return integer
local function percentTenth(fraction)
    return math.floor(Progress.clampFraction(fraction) * 1000 + 0.5)
end

local displayOffset = Progress.offsetOnly

--- 边车恢复出来的位置和交给进度的位置不是同一处。
--- 有精确坐标就只比坐标。没有坐标时，比事先算好的百分数，显示值变了才算不同。
---@param snapshot ReaderSessionSnapshot
---@param row ProgressPosition
---@return boolean
local function documentMissesPending(snapshot, row)
    local locator = row.locator
    if type(locator) == "string" and locator ~= "" then
        if not snapshot.ui.rolling then return true end
        local here = snapshot.ui.rolling.xpointer
        if here == locator then return false end
        -- 阅读把章内字符细化成页首 xpointer。和边车里的字符 xpointer 不是同一串，
        -- 但在同一页就是同一个位置，不能每次开书都跳一次。
        local doc = snapshot.ui.document
        if type(here) == "string" and here ~= "" and doc and type(doc.getPageFromXPointer) == "function" then
            local ok_here, page_here = pcall(doc.getPageFromXPointer, doc, here)
            local ok_there, page_there = pcall(doc.getPageFromXPointer, doc, locator)
            if ok_here and ok_there and tonumber(page_here) and tonumber(page_here) == tonumber(page_there) then
                return false
            end
        end
        return true
    end
    local saved_page = tonumber(row.page)
    local saved_total = tonumber(row.total_pages)
    if saved_page and saved_total then
        local page = tonumber(snapshot.page)
        local total = tonumber(snapshot.total_pages)
        if not page or not total then return true end
        return total ~= saved_total or page ~= saved_page
    end
    return percentTenth(snapshot.doc_fraction) ~= percentTenth(row.fraction)
end

--- 冷打开：用已经准备好的位置恢复阅读。
--- prepared 由开书方传入。缺省才读库，给不经过开书准备的调用。
--- 按章书：pending 章序号与当前身份一致时恢复章内位置——locator 是章节文件内的坐标，跨章无意义。
--- 整本书：有精确坐标就按坐标；没有时用行里已经算好的百分比。
---@param snapshot ReaderSessionSnapshot
---@param prepared ProgressPosition|nil
function ReaderProgress.applyLocalPending(snapshot, prepared)
    local id = snapshot and snapshot.identity
    if not id or not snapshot.ui then return end
    local row = prepared
    if row == nil then row = ProgressDB.get(id.source_id, id.stable_id) end
    if not row then return end
    if id.chapter_idx then
        if tonumber(row.chapter_idx) ~= tonumber(id.chapter_idx) then return end
        if row.locator == nil and row.chapter_fraction == nil then return end
        applyPosition(snapshot.ui, row, row.chapter_fraction or 0)
        return
    end
    local pct = Progress.clampFraction(row.fraction)
    local precise = (type(row.locator) == "string" and row.locator ~= "")
        or (tonumber(row.page) and tonumber(row.total_pages))
    if not precise and pct <= 0 then
        logger.dbg("book.progress apply local skip: no local position", id.source_id, id.stable_id)
        return
    end
    if precise then
        if not documentMissesPending(snapshot, row) then
            logger.dbg("book.progress apply local skip: precise position", id.source_id, id.stable_id)
            return
        end
    elseif not atDocumentStart(snapshot) and not documentMissesPending(snapshot, row) then
        logger.dbg("book.progress apply local skip: document positioned", id.source_id, id.stable_id)
        return
    end
    logger.dbg("book.progress apply local", id.source_id, id.stable_id, "pct", pct)
    applyPosition(snapshot.ui, row, pct)
end

--- 保存当前文档进度。写入完成前不发网络请求，避免同步旧快照。
---@param snapshot ReaderSessionSnapshot
---@param cb fun(ok: boolean)|nil
function ReaderProgress.save(snapshot, cb)
    local id = snapshot and snapshot.identity
    -- ephemeral 源（订阅）不记进度
    if not id or not id.source_id or not id.stable_id or id.ephemeral then
        if cb then cb(false) end
        return
    end
    local pos = ReaderProgress.position(snapshot)
    local previous = ProgressDB.get(id.source_id, id.stable_id)
    local previous_extra = previous and previous.extra
    local previous_idx = previous_extra and tonumber(previous_extra.chapter_idx)
    if previous_idx and previous_idx == tonumber(pos.chapter_idx) then
        -- position 只包含通用阅读坐标；同章时保留源侧不透明 extra，
        -- 避免保存本地进度时丢失远端桥接坐标。
        pos.extra = previous_extra
    end
    if id.source and type(id.source.captureProgress) == "function" then
        id.source:captureProgress(pos, snapshot.ui)
    end
    pos.updated_at = Progress.nextRevision()
    local ok = ProgressDB.upsert(id.source_id, id.stable_id, pos)
    if not ok then logger.warn("book.progress save failed", id.stable_id) end
    if cb then cb(ok) end
end

--- 异步进度回调是否仍对同一本书有效（不比 chapter_idx，避免切章后丢弃拉取结果）。
---@param id BookIdentity|nil
---@return boolean
local function isSameBook(id)
    local current = require("reader.session").current()
    local cur = current and current.identity
    return cur ~= nil and id ~= nil
        and cur.source_id == id.source_id
        and cur.stable_id == id.stable_id
end

--- 连续章节会话的目录；整书或目录为空时为 nil（调用方已确认是同一本书）。
---@param snapshot ReaderSessionSnapshot|nil 缺省当前会话
---@return BookChapter[]|nil
local function chapterToc(snapshot)
    local snap = snapshot or require("reader.session").current()
    local toc = snap and snap.chapter and snap.chapter.toc
    return toc and #toc > 0 and toc or nil
end

--- 开书对比用的本地进度。库存行是上次落盘的位置；屏幕上的章已经走到它前面时，
--- 以打开的章为准，否则弹窗会拿旧章（版权页）去跟云端比，选「本地」还会跳回去。
---@param snapshot ReaderSessionSnapshot
---@param row PendingProgress|nil 本地库存行
---@return ProgressPosition
local function localProgressForPull(snapshot, row)
    local live = ReaderProgress.position(snapshot)
    if not row then
        return live
    end
    local pos = Progress.rowPosition(row)
    local live_idx = tonumber(live.chapter_idx)
    local saved_idx = tonumber(pos.chapter_idx)
    if live_idx and saved_idx and live_idx > saved_idx then
        return live
    end
    if live_idx and saved_idx and live_idx == saved_idx then
        if pos.chapter_fraction == nil and live.chapter_fraction ~= nil then
            pos.chapter_fraction = live.chapter_fraction
        end
    end
    return pos
end

--- 由全书比例推算第 idx 章的章内比例；比例落不到该章时返回 nil。
---@param fraction number
---@param count integer 目录章数（>0）
---@param idx integer
---@return number|nil
local function withinFromFraction(fraction, count, idx)
    local p = fraction * count
    if math.floor(p) + 1 == idx then
        return p - (idx - 1)
    end
end

--- 冲突弹窗用的可读进度标签（按章书优先章序号，整书优先页码，最后才用全书比例）。
---@param pos ProgressPosition|nil
---@param id BookIdentity
---@param snapshot ReaderSessionSnapshot|nil
---@return string
local function conflictLabel(pos, id, snapshot)
    pos = pos or {}
    local toc = chapterToc(snapshot)
    if toc then
        local count = #toc
        local idx = tonumber(pos.chapter_idx)
        if not idx and count > 0 and pos.fraction then
            idx = math.floor(pos.fraction * count) + 1
        end
        if idx then
            local title = pos.chapter_title
            if (type(title) ~= "string" or title == "") and toc[idx] then
                title = toc[idx].title
            end
            if type(title) == "string" then
                local trimmed = Text.trim(title)
                local clipped = Text.truncateUtf8(trimmed, 48)
                title = clipped ~= trimmed and clipped .. "…" or clipped
            else
                title = ""
            end
            local within = pos.chapter_fraction
            if within == nil and count > 0 and pos.fraction then
                within = withinFromFraction(pos.fraction, count, idx)
            end
            local within_pct = within and math.floor(within * 100 + 0.5) or nil
            if title ~= "" and within_pct then
                return T(_("第 %1 章 · %2 · 章内 %3%"), idx, title, within_pct)
            end
            if title ~= "" then
                return T(_("第 %1 章 · %2"), idx, title)
            end
            if within_pct then
                return T(_("第 %1 章 · 章内 %2%"), idx, within_pct)
            end
            return T(_("第 %1 章"), idx)
        end
    end
    local page = tonumber(pos.page)
    local total = tonumber(pos.total_pages)
    if page and total and total > 0 then
        return T(_("第 %1 / %2 页"), math.floor(page), math.floor(total))
    end
    -- 百分比是占位 0 时不能显示成「0.0%」：阅读的位置在章号和章内字符上。
    local idx = tonumber(pos.chapter_idx)
    local titled = type(pos.chapter_title) == "string" and Text.trim(pos.chapter_title) or ""
    if idx and idx > 0 and (tonumber(pos.fraction) or 0) == 0 and (titled ~= "" or displayOffset(pos)) then
        if titled ~= "" then
            return T(_("第 %1 章 · %2"), idx, titled)
        end
        return T(_("第 %1 章"), idx)
    end
    return T(_("%1%"), string.format("%.1f", (tonumber(pos.fraction) or 0) * 100))
end

--- 把选定的进度应用到当前文档（按章书跳章，整本书跳比例）。
--- 冲突弹窗两个方向都用它：选云端跳云端位置，选本地跳本地那份记录。
--- 调用前提：已确认 pos 与当前位置不一致且文档身份未变。
--- 只有活动的按章会话才允许切章；冷打开的章节文件按单文档处理。
---@param ui table
---@param id BookIdentity
---@param pos ProgressPosition
---@param pct number clamp 后的全书比例
---@param show_msg boolean|nil
local function applyChosenPos(ui, id, pos, pct, show_msg)
    local toc = chapterToc()
    if toc then
        local count = #toc
        local target_idx = tonumber(pos.chapter_idx)
        local within = pos.chapter_fraction
        if not target_idx then
            local p = pct * count
            target_idx = math.max(1, math.min(count, math.floor(p) + 1))
            if within == nil then
                within = p - (target_idx - 1)
            end
        elseif within == nil then
            within = withinFromFraction(pct, count, target_idx) or 0
        end
        if target_idx ~= id.chapter_idx then
            if not require("reader.session").gotoChapter(target_idx, { within = within, xpointer = pos.locator }) then
                require("ui.themes.widgets.toast"):new{
                    text = T(_("跳转到 %1 失败"), conflictLabel(pos, id)),
                    timeout = 3,
                }:show()
                return
            end
        else
            -- 已在目标章内：远端 locator 是这一章的坐标，可以直接用。
            applyPosition(ui, pos, within)
        end
    else
        applyPosition(ui, pos, pct)
    end
    if show_msg then
        require("ui.themes.widgets.toast"):new{
            text = T(_("已跳转到 %1"), conflictLabel(pos, id)),
            timeout = 2,
        }:show()
    end
end

--- xpointer 里的 `DocFragment[D]`（spine = D-1）；无返回 nil。
--- 页级源用它把本地位置与远端 pageNum 对齐到同一 spine。
---@param locator string|nil
---@return integer|nil
local function docFragmentIndex(locator)
    if type(locator) ~= "string" then return nil end
    local d = locator:match("DocFragment%[(%d+)%]")
    if d then return tonumber(d) - 1 end
    if locator:match("/DocFragment/") then return 0 end
    return nil
end

--- xpointer 里 `DocFragment/body` 之后的元素路径（忽略 `text()` 与文本偏移）；取不到返回 nil。
---@param locator string|nil
---@return string|nil
local function locatorElementPath(locator)
    if type(locator) ~= "string" then return nil end
    local rest = locator:match("DocFragment%[%d+%]/body%[%d+%](.*)$")
        or locator:match("DocFragment%[%d+%]/body(.*)$")
        or locator:match("DocFragment/body(.*)$")
    if not rest or rest == "" then return nil end
    local parts = {}
    for seg in rest:gmatch("([^/]+)") do
        if not seg:match("^text%(") then
            local name, index = seg:match("^([%w:_%-]+)%[(%d+)%]$")
            if not name then name = seg:match("^([%w:_%-]+)") end
            if name then parts[#parts + 1] = name .. "[" .. (index or "1") .. "]" end
        end
    end
    if #parts == 0 then return nil end
    return table.concat(parts, "/")
end

--- 元素路径 a 是否在 b 之后（逐段比：同名同级按下标数值；前缀相同则更长者更靠后）。
--- 首段元素名就不同（如 `div[2]/p[5]` vs `p[190]`）属于不可比，返回 false。
---@param a string|nil
---@param b string|nil
---@return boolean
local function elementPathAfter(a, b)
    if not a or not b then return false end
    local sa, sb = {}, {}
    for seg in a:gmatch("[^/]+") do sa[#sa + 1] = seg end
    for seg in b:gmatch("[^/]+") do sb[#sb + 1] = seg end
    local n = math.min(#sa, #sb)
    for i = 1, n do
        if sa[i] ~= sb[i] then
            local na, ia = sa[i]:match("^([%w:_%-]+)%[(%d+)%]$")
            local nb, ib = sb[i]:match("^([%w:_%-]+)%[(%d+)%]$")
            if na and na == nb and ia and ib then
                return tonumber(ia) > tonumber(ib)
            end
            return false
        end
    end
    return #sa > #sb
end

--- 页级源位置比较（**只按 spine 序号 + spine 内元素路径**；比例是「第几个 spine」，
--- 与本地内容页比例口径不同，绝不能拿来比）。
--- 返回 1=远端更靠后，-1=本地更靠后，0=同位或同 spine 内判不出先后，nil=两端取不到 spine。
---@param local_pos ProgressPosition|nil
---@param remote_pos ProgressPosition
---@return integer|nil
local function spineCmp(local_pos, remote_pos)
    local ls = docFragmentIndex(local_pos and local_pos.locator)
    local rs = docFragmentIndex(remote_pos and remote_pos.locator)
    if not ls or not rs then return nil end
    if rs ~= ls then return rs > ls and 1 or -1 end
    local le = locatorElementPath(local_pos.locator)
    local re = locatorElementPath(remote_pos.locator)
    if elementPathAfter(re, le) then return 1 end
    if elementPathAfter(le, re) then return -1 end
    return 0
end

--- 按章书：打开的章序号比云端大。同章的章内先后仍走原来的冲突规则。
---@param local_pos ProgressPosition|nil
---@param remote_pos ProgressPosition
---@return boolean
local function chapterLocalAhead(local_pos, remote_pos)
    local li = tonumber(local_pos and local_pos.chapter_idx)
    local ri = tonumber(remote_pos and remote_pos.chapter_idx)
    if not li or not ri then return false end
    return li > ri
end

--- 当前阅读位置与 freshly pulled 远端进度是否冲突。
---@param local_pos ProgressPosition|nil
---@param remote_pos ProgressPosition
---@param id BookIdentity
---@param snapshot ReaderSessionSnapshot
---@param page_level boolean|nil 远端是页/spine 级：比例不参与比较
---@return boolean
local function progressDiffers(local_pos, remote_pos, id, snapshot, page_level)
    -- 精确坐标一致就是同一个位置，不必再拿会漂移的比例去比。
    local here = local_pos and local_pos.locator
    if here and here == remote_pos.locator then
        return false
    end
    if page_level then
        -- 页级源按 spine 序号 + spine 内元素路径判，绝不按百分比：
        -- 远端的比例是「第几个 spine」，本地是全书的渲染页比例，两者不可比。
        -- 同 spine 内判不出先后（远端只有 spine 粒度、或元素路径不可比）就算同一位置，交回本地。
        local cmp = spineCmp(local_pos, remote_pos)
        if cmp ~= nil then return cmp ~= 0 end
        -- 两端都取不到 spine 时，只按一页的比例兜底。没有总页数就比不了，不用百分比凑。
        local total = tonumber(remote_pos.total_pages)
        if not total or total <= 0 then return false end
        return math.abs((local_pos and local_pos.fraction or 0) - (remote_pos.fraction or 0)) >= (1 / total)
    end
    local toc = chapterToc(snapshot)
    if toc then
        local count = #toc
        local local_idx = local_pos and tonumber(local_pos.chapter_idx)
        local remote_idx = tonumber(remote_pos.chapter_idx)
            or math.floor(remote_pos.fraction * count) + 1
        if local_idx then
            if local_idx ~= remote_idx then
                return true
            end
            local doc = snapshot.ui.document
            if here and remote_pos.locator then
                -- 双方都有定位：只比页 / 比字符串。远端 chapter_fraction 可能是字符比，
                -- 本地是排版页比，拿百分比比会假冲突。
                if tonumber(id.chapter_idx) == local_idx
                    and doc.isXPointerInDocument and doc.getPageFromXPointer
                    and doc:isXPointerInDocument(here) and doc:isXPointerInDocument(remote_pos.locator) then
                    return doc:getPageFromXPointer(here) ~= doc:getPageFromXPointer(remote_pos.locator)
                end
                return here ~= remote_pos.locator
            end
            -- 只有一边有坐标：百分比不能把精确位置说成冲突，也不能把云端坐标吞掉。
            if here and here ~= "" then return false end
            if type(remote_pos.locator) == "string" and remote_pos.locator ~= "" then return true end
            -- 云端只记到章（京东 / 拷贝漫画等不回章内位置）：同章即一致，以本地章内位置为准。
            -- 拿全书比例反推只会落在章首，每次开书都假冲突。
            local remote_within = remote_pos.chapter_fraction
            if remote_within == nil then
                return false
            end
            return percentTenth(local_pos.chapter_fraction) ~= percentTenth(remote_within)
        end
    end
    -- 整本书：阅读 / 静读天下只记章号和章内字符，fraction 固定是 0。
    -- 细化出来的页 xpointer 每次都和边车字符坐标不同，拿 0% 去比就会每次开书提示跳到 0.0%。
    local remote_off = displayOffset(remote_pos)
    local local_off = displayOffset(local_pos)
    if remote_off or local_off then
        local local_idx = tonumber(local_pos and local_pos.chapter_idx)
        local remote_idx = tonumber(remote_pos.chapter_idx)
        if local_idx and remote_idx then
            if local_idx ~= remote_idx then return true end
            if local_off and remote_off then return local_off ~= remote_off end
            return false
        end
    end
    local remote_locator = remote_pos.locator
    if type(here) == "string" and here ~= "" and type(remote_locator) == "string" and remote_locator ~= "" then
        return true
    end
    if type(here) == "string" and here ~= "" then return false end
    if type(remote_locator) == "string" and remote_locator ~= "" then return true end
    return percentTenth(local_pos and local_pos.fraction) ~= percentTenth(remote_pos.fraction)
end

--- 采纳云端位置时的落库坐标：页级源的远端只有 spine 粒度，同 spine 时
--- 位置用远端（锚点可能更精确），但「已读% / 页码 / 章内比例」这些**内容页口径**的字段保留本地
--- ——远端的比例是 spine 比例，混进来会让书架百分比跳变、页码丢失，而本地这几个数描述的
--- 就是这条里的同一段；跨 spine 或取不到 spine 时整套用远端（本地那几个数描述的是别处）。
---@param local_pos ProgressPosition|nil
---@param remote_pos ProgressPosition
---@param page_level boolean|nil
---@return ProgressPosition
local function adoptPosition(local_pos, remote_pos, page_level)
    if not page_level or not local_pos then return remote_pos end
    local local_spine = docFragmentIndex(local_pos.locator)
    if not local_spine or local_spine ~= docFragmentIndex(remote_pos.locator) then return remote_pos end
    local pos = {}
    for k, v in pairs(remote_pos) do pos[k] = v end
    pos.fraction = local_pos.fraction or remote_pos.fraction
    pos.page = local_pos.page
    pos.total_pages = local_pos.total_pages
    pos.chapter_idx = local_pos.chapter_idx or remote_pos.chapter_idx
    pos.chapter_fraction = local_pos.chapter_fraction
    return pos
end

--- 采用云端进度：落库位置过 adoptPosition（页级源保本地内容页口径），然后跳过去。
---@param id BookIdentity
---@param remote_pos ProgressPosition
local function adoptCloud(id, remote_pos)
    local Session = require("reader.session")
    if not Session.current() or not isSameBook(id) then
        return
    end
    local remote = Progress.rowPosition(remote_pos)
    remote.updated_at = os.time()
    if not ProgressDB.adoptRemote(id.source_id, id.stable_id, remote) then
        logger.warn("book.progress adopt remote failed", id.stable_id)
        return
    end
    local live = Session.current()
    if live and isSameBook(id) then
        applyChosenPos(live.ui, live.identity, remote_pos, remote_pos.fraction, true)
    end
    return true
end

local function resolveDecision(id, state)
    if not ProgressDB.setDecisionPending(id.source_id, id.stable_id, false) then
        error("book.progress resolve decision failed: " .. id.stable_id)
    end
    state.phase, state.resolved, state.dialog = "ready", true, nil
end

--- 本地与云端进度不一致：询问用户用哪个（本次阅读会话只问一次）。
--- 选云端 → 跳转；选本地 → 把本地推上去收敛，避免下次再问。
---@param id BookIdentity
---@param snapshot ReaderSessionSnapshot
---@param local_pos ProgressPosition
---@param remote_pos ProgressPosition
local function askProgressConflict(id, snapshot, local_pos, remote_pos)
    local state = Progress.decision(id)
    if state.resolved then return end
    state.phase = "choosing"
    if not ProgressDB.get(id.source_id, id.stable_id) then
        local_pos.updated_at = Progress.nextRevision()
        if not ProgressDB.upsert(id.source_id, id.stable_id, local_pos) then
            error("book.progress preserve local decision failed: " .. id.stable_id)
        end
    end
    if not ProgressDB.setDecisionPending(id.source_id, id.stable_id, true) then
        error("book.progress preserve decision failed: " .. id.stable_id)
    end
    local local_desc = conflictLabel(local_pos, id, snapshot)
    local remote_desc = conflictLabel(remote_pos, id, snapshot)
    state.dialog = require("ui.themes.widgets.confirm"):new{
        text = T(_("这本书在本地和云端的阅读位置不同，要从哪里继续读？\n\n本地：%1\n云端：%2"), local_desc, remote_desc),
        ok_text = _("云端"),
        cancel_text = _("本地"),
        -- 两个按钮都是选择：主题 Confirm 点空白 / 返回键等同「取消」= 选本地并上推，必须关掉。
        dismissable = false,
        ok_callback = function()
            if not state.active then return end
            if adoptCloud(id, remote_pos) then resolveDecision(id, state) end
        end,
        cancel_callback = function()
            local Session = require("reader.session")
            if not state.active or not Session.current() or not isSameBook(id) then
                return
            end
            -- 落回弹窗上展示的那份本地进度，不能重新采样实时位置：冷打开的落点
            -- 可能比本地记录更靠前，那会把「保留本地」变成覆盖本地。
            local adopt = {}
            for k, v in pairs(local_pos) do adopt[k] = v end
            adopt.updated_at = Progress.nextRevision()
            if not ProgressDB.upsert(id.source_id, id.stable_id, adopt) then
                logger.warn("book.progress adopt local failed", id.stable_id)
                return
            end
            resolveDecision(id, state)
            local live = Session.current()
            if live and isSameBook(id) then
                applyChosenPos(live.ui, live.identity, adopt, adopt.fraction, false)
            end
            if id.source and id.source.syncProgressAsync then
                id.source:syncProgressAsync({ identity = id, dirty_only = true }, function() end)
            end
        end,
    }
    state.dialog:show()
end

---@param text string
local function toast(text)
    require("ui.themes.widgets.toast"):new{ text = text, timeout = 2 }:show()
end

---@param snapshot ReaderSessionSnapshot
---@param err string|nil
function ReaderProgress.onTocReady(snapshot, err)
    local id = snapshot.identity
    local state = Progress.decisions[id.source_id .. "\31" .. id.stable_id]
    if state and state.active and state.toc_ready then
        local ready = state.toc_ready
        state.toc_ready = nil
        require("ui/uimanager"):nextTick(require("ui.guard").wrap("book.progress toc ready", function()
            ready(err)
        end))
    end
end

--- 开书后拉远端进度并与当前阅读位置对比；冲突时弹窗，一致则直接收敛。
--- syncProgressAsync 只推不拉；本函数是进度 pull 的唯一入口。
--- manual（快捷面板手动拉取）：本次会话问过的冲突也再问一次，离线 / 无记录 / 失败 / 一致都提示。
---@param snapshot ReaderSessionSnapshot
---@param opts { manual?: boolean }|nil
function ReaderProgress.pull(snapshot, opts)
    local id = snapshot and snapshot.identity
    if not id then return end
    local source = id.source
    if not source or type(source.getProgressAsync) ~= "function" then
        return
    end
    local state = Progress.decision(id)
    if state.phase ~= "ready" then return end
    local manual = opts and opts.manual
    local tell = manual and toast or function() end
    if manual then
        if not require("ui/network/manager"):isConnected() then return toast(_("网络不可用，请先连接 Wi-Fi")) end
        state.resolved = nil
    end
    state.phase = "pulling"
    if snapshot.chapter and not chapterToc(snapshot) then
        if snapshot.chapter.toc ~= nil and not snapshot.chapter.toc_job then
            state.phase = "ready"
            logger.warn("book.progress waiting toc failed", id.stable_id, "empty toc")
            return tell(_("目录为空"))
        end
        state.toc_ready = function(err)
            state.toc_ready, state.phase = nil, "ready"
            if not state.active or not isSameBook(id) then return end
            if err then
                logger.warn("book.progress waiting toc failed", id.stable_id, err)
                return tell(T(_("拉取进度失败：%1"), err))
            end
            ReaderProgress.pull(require("reader.session").current(), opts)
        end
        return
    end
    -- 数字拷贝：回包前换章会改身份表上的 chapter_idx，不能拿回包时的值当起点。
    local started_idx = tonumber(id.chapter_idx)
    logger.dbg("book.progress reader pull start", id.source_id, id.stable_id,
        id.chapter_idx or "book")
    local job = source:getProgressAsync(id, function(remote_pos, err, meta)
        if not state.active then return end
        state.job, state.phase = nil, "ready"
        if not isSameBook(id) then
            logger.dbg("book.progress pull skip: document changed")
            return
        end
        -- 按章阅读时等回包期间可能已切章：拿现在的会话比，不用发起时的快照。
        snapshot = require("reader.session").current()
        id = snapshot.identity
        if type(meta) == "table" and meta.empty then
            logger.dbg("book.progress reader pull empty", id.source_id, id.stable_id)
            return tell(_("云端没有这本书的进度"))
        end
        if not remote_pos then
            -- 离线开缓存书是正常路径；拉不到云端进度只记日志，不能打断阅读。
            logger.warn("book.progress reader pull failed", id.source_id, id.stable_id, err)
            return tell(T(_("拉取进度失败：%1"), tostring(err or "")))
        end
        remote_pos = require("reader.session").resolvePosition(id, remote_pos, snapshot.ui) or remote_pos
        local row = ProgressDB.get(id.source_id, id.stable_id)
        local stored_precise = row and (
            (type(row.locator) == "string" and row.locator ~= "")
            or (tonumber(row.page) and tonumber(row.total_pages))
        )
        local now_idx = tonumber(id.chapter_idx)
        if not manual and started_idx and now_idx and started_idx ~= now_idx then
            -- 回包时人已经翻到别的章：这一次对比作废，别拿发起时的位置弹窗或把人拽走。
            logger.dbg("book.progress reader pull skip: chapter changed",
                id.stable_id, started_idx, now_idx)
            if row and row.sync_status == 0 and source.syncProgressAsync then
                source:syncProgressAsync({ identity = id, dirty_only = true }, function() end)
            end
            return
        end
        local local_position = localProgressForPull(snapshot, row)
        local page_level = type(meta) == "table" and meta.page_level == true
        if progressDiffers(local_position, remote_pos, id, snapshot, page_level) then
            -- 只有两边自上次同步后都动过才问；手动拉取是用户要看对比，照常问。
            local cloud_moved = not (row and row.synced)
                or progressDiffers(row.synced, remote_pos, id, snapshot, page_level)
            -- 本地读得更靠后时不往回拽：页级源比 spine，按章书比章序号。
            local local_ahead = (page_level and spineCmp(local_position, remote_pos) == -1)
                or (not page_level and chapterLocalAhead(local_position, remote_pos))
            if (row and row.decision_pending == 1) or manual
                or (cloud_moved and not (row and row.sync_status == 1) and not local_ahead) then
                logger.dbg("book.progress reader pull conflict", id.source_id, id.stable_id)
                askProgressConflict(id, snapshot, local_position, remote_pos)
            elseif cloud_moved and not local_ahead then
                logger.dbg("book.progress reader pull adopt", id.source_id, id.stable_id)
                adoptCloud(id, adoptPosition(local_position, remote_pos, page_level))
            elseif row and row.sync_status == 0 and source.syncProgressAsync then
                -- 云端还是本机上次同步的位置（或比本机更靠前），只是本地新读的还没推上去。
                logger.dbg("book.progress reader pull stale cloud", id.source_id, id.stable_id)
                source:syncProgressAsync({ identity = id, dirty_only = true }, function() end)
            else
                logger.dbg("book.progress reader pull keep-local", id.source_id, id.stable_id)
            end
            return
        end
        if row and row.decision_pending == 1 then resolveDecision(id, state) end
        tell(_("本地与云端进度一致"))
        if row and row.sync_status == 0 then
            -- 本地脏版本与云端基本一致时只推不拉；上面已经拿到了最新远端，
            -- 再跑完整同步只会产生第二次相同的 getProgress。
            if source.syncProgressAsync then
                source:syncProgressAsync({ identity = id, dirty_only = true }, function() end)
            end
        elseif remote_pos.chapter_fraction == nil and not remote_pos.locator and chapterToc(snapshot) then
            -- 云端只记到章（无定位、无章内比）：落库会把本地章内位置冲成章首，保留本地。
            -- 有 locator 时仍落库（如微信 localize 后字符比不进 chapter_fraction）。
            logger.dbg("book.progress reader pull done", id.source_id, id.stable_id, "chapter only")
            return
        elseif page_level and locatorElementPath(remote_pos.locator) == nil then
            -- 页级源同 spine 且远端只有 spine 粒度：别拿它盖掉本地页内坐标。
            logger.dbg("book.progress reader pull done", id.source_id, id.stable_id, "spine only")
            return
        elseif not ProgressDB.upsertRemote(id.source_id, id.stable_id, remote_pos) then
            logger.warn("book.progress save remote failed", id.stable_id)
            return
        elseif not stored_precise then
            -- 库里没有精确坐标时，用这次已经算好的位置。本地自己有坐标就不动。
            local live = require("reader.session").current()
            if live and isSameBook(id) and documentMissesPending(live, remote_pos) then
                applyPosition(live.ui, remote_pos, Progress.clampFraction(remote_pos.fraction))
            end
        end
        logger.dbg("book.progress reader pull done", id.source_id, id.stable_id, "matched")
    end)
    if state.phase == "pulling" then state.job = job end
end

--- 快捷面板手动推送：先把当前位置落本地（标脏），再推给属主源。
--- 离线照样落本地，联网后由脏行推送收敛。
---@param snapshot ReaderSessionSnapshot
function ReaderProgress.push(snapshot)
    local id = snapshot.identity
    ReaderProgress.save(snapshot, function(ok)
        if not ok then return toast(_("进度保存失败")) end
        if not Progress.canPush(id) then return toast(_("等待选择阅读进度")) end
        if not require("ui/network/manager"):isConnected() then
            return toast(_("已保存到本地，联网后自动同步"))
        end
        id.source:syncProgressAsync({ identity = id }, function(result, err)
            toast(result and _("进度已推送") or T(_("推送进度失败：%1"), tostring(err or "")))
        end)
    end)
end

--- 清空「已问过进度冲突」的记忆，下次开书会重新弹 ConfirmBox。
--- 由 Session.onCloseDocument 在真正关书（非切章）时调用。
function ReaderProgress.clearConflicts(identity)
    local snapshot = require("reader.session").current()
    identity = identity or (snapshot and snapshot.identity)
    if identity then Progress.closeDecision(identity) end
end

return ReaderProgress
