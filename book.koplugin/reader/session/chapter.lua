--[[--
连续章节阅读编排：跨 switchDocument 的章节会话。

@module koplugin.book.reader.session.chapter
--]]

local Snapshot = require("reader.session.snapshot")
local logger = require("utils.log")
local _ = require("gettext")
local T = require("ffi/util").template

---@class ReaderChapterSession
---@field identity BookIdentity|nil 书籍身份与属主源
---@field toc BookChapter[]|nil 目录快照；冷启动异步恢复，后台刷新失败仍用这份
---@field fallback_fraction number|nil 目录未恢复时保留已知全书进度，不能把章内比例当全书比例
---@field open_refresh boolean|nil 本次开书仍待拉新；成功才清除，节流 / 离线 / 失败保留
---@field request { cancel: fun() }|nil 在途章节打开任务
---@field target { path: string, within: number|nil, direction: "prev"|"next"|nil, xpointer: string|nil }|nil 已下载、等待 ReaderReady 的目标
---@field toc_job { cancel: fun() }|nil 目录恢复 / 后台刷新任务
---@field refreshing_toc boolean|nil 用户手动刷新目录进行中（防连点）
---@field toc_refresh_dialog table|nil 手动刷新进度窗；关书时要顺手关掉
---@field switching boolean|nil 已进入 switchDocument，同步 CloseDocument 应保留本书会话
---@field travel "prev"|"next"|nil 上次切章方向；用来预排前进或后退的邻章

local Chapter = {}

local PREFETCH_AHEAD = 3
--- 目录剩余不超过这么多章时，翻页 / 切章后后台尝试拉新（连载追更）。
Chapter.REFRESH_REMAINING = 5
--- 切章（取章 + switchDocument）超过这么久按 warn 落盘。
Chapter.SLOW_SWITCH_MS = 3000

---@type ReaderChapterSession|nil
local chapter_session
---@type { cancel: fun() }|nil
local prefetch_job
local transition_notice
local warm_tick

local function closeTransitionNotice()
    if transition_notice then
        require("ui/uimanager"):close(transition_notice)
        transition_notice = nil
    end
end

local function showTransitionNotice()
    closeTransitionNotice()
    if require("utils.settings").get("reader").chapter_switch_notice == false then return end
    transition_notice = require("ui.themes.widgets.toast"):new{
        text = _("正在切换章节，请稍候…"),
    }
    require("ui/uimanager"):show(transition_notice)
end

--- 取消在途的后续章预取任务。
--- 先清模块状态再 cancel，避免 cancel 回调重入时又看到已废弃的 job。
local function cancelPrefetch()
    local job = prefetch_job
    prefetch_job = nil
    if job and job.cancel then job.cancel() end
end

local function cancelWarmTick()
    local tick = warm_tick
    warm_tick = nil
    if tick then require("ui/uimanager"):unschedule(tick) end
end

--- 下一章（或刚往回翻时的上一章）的 HTML。文件还没落下就返回 nil。
---@param chapter ReaderChapterSession
---@return string|nil
local function neighborPath(chapter)
    local identity = chapter.identity
    local idx = identity and tonumber(identity.chapter_idx)
    if not idx or type(identity.stable_id) ~= "string" or type(identity.source_id) ~= "string" then
        return nil
    end
    local neighbor = idx + (chapter.travel == "prev" and -1 or 1)
    if neighbor < 1 then return nil end
    if type(chapter.toc) == "table" and neighbor > #chapter.toc then return nil end
    local path = require("utils.paths").chapterPath(identity.stable_id, neighbor, identity.source_id)
    local variant = require("utils.extension").call("reader.chapter_variant", identity, neighbor, path)
    if type(variant) == "string" and variant ~= "" then path = variant end
    if not path:match("%.html$") then return nil end
    if require("libs/libkoreader-lfs").attributes(path, "mode") ~= "file" then return nil end
    return path
end

--- 当前章已经排完再预排邻章。没有 crengine 文档（测试桩、PDF）直接跳过。
---@param chapter ReaderChapterSession
---@param ui table
local function scheduleWarm(chapter, ui)
    cancelWarmTick()
    if not (ui and ui.document and ui.document._document) then return end
    local tries = 0
    local function tick()
        if chapter_session ~= chapter or warm_tick ~= tick then return end
        local path = neighborPath(chapter)
        if path then
            warm_tick = nil
            require("reader.session.cre_cache").warm(ui, path)
            return
        end
        tries = tries + 1
        if tries >= 20 then
            warm_tick = nil
            return
        end
        require("ui/uimanager"):scheduleIn(1, tick)
    end
    warm_tick = tick
    require("ui/uimanager"):nextTick(tick)
end

---@param session ReaderSessionSnapshot|nil
function Chapter.clearActiveChapter(session)
    local chapter = chapter_session
    chapter_session = nil
    cancelPrefetch()
    cancelWarmTick()
    require("reader.session.cre_cache").stop()
    if session then session.chapter = nil end
    if chapter and chapter.request and chapter.request.cancel then chapter.request.cancel() end
    if chapter and chapter.toc_job and chapter.toc_job.cancel then chapter.toc_job.cancel() end
    if chapter then
        local dialog = chapter.toc_refresh_dialog
        chapter.toc_refresh_dialog, chapter.refreshing_toc = nil, nil
        if dialog and dialog.close then dialog:close() end
    end
    closeTransitionNotice()
end

---@param session ReaderSessionSnapshot|nil
---@return BookChapter[]|nil
function Chapter.toc(session)
    local chapter = session and session.chapter
    return chapter and chapter.toc or nil
end

---@param snapshot ReaderSessionSnapshot|nil
---@return string|nil
function Chapter.chapterTitle(snapshot)
    local toc = snapshot and snapshot.chapter and snapshot.chapter.toc
    local entry = toc and toc[snapshot.identity.chapter_idx]
    local title = entry and require("utils.text").trim(entry.title or "")
    return title ~= "" and title or nil
end

---@param chapter ReaderChapterSession
---@param ui table
local function applyChapterTarget(chapter, ui)
    local target = chapter.target
    chapter.target = nil
    chapter.switching = false
    if not target then return end
    if target.within == nil and target.direction == nil and target.xpointer == nil then return end
    local within, direction = target.within, target.direction

    require("ui/uimanager"):nextTick(require("ui.guard").wrap("chapter jump", function()
        if chapter_session ~= chapter or ui.document.file ~= target.path then return end
        if target.xpointer then
            ui:handleEvent(require("ui/event"):new("GotoXPointer", target.xpointer, target.xpointer))
            return
        end
        if within ~= nil then
            require("reader.session.progress").gotoFraction(ui, within)
            return
        end
        local page = 1
        if direction == "prev" then
            page = ui.document:getPageCount()
            if page <= 1 then return end
        end
        if ui.link then
            ui.link:addCurrentLocationToStack()
        end
        ui:handleEvent(require("ui/event"):new("GotoPage", page))
    end))
end

---@param view table|nil
---@param position fun(view: table): number
---@param atStart fun(before: number, after: number): boolean
local function wrapBoundary(view, position, atStart)
    if not view then return end
    local original = view.onGotoViewRel
    if type(original) ~= "function" then return end
    view.onGotoViewRel = function(self, diff)
        if not chapter_session then return original(self, diff) end
        local before = position(self)
        local result = original(self, diff)
        if diff < 0 and atStart(before, position(self)) then
            require("ui.guard").call("chapter boundary", Chapter.onChapterBoundary,
                require("reader.session").current(), -1)
        end
        return result
    end
end

---@param ui table
local function wrapChapterReaderUi(ui)
    if not ui or ui.name ~= "ReaderUI" or ui._book_chapters_wrapped then return end
    ui._book_chapters_wrapped = true
    wrapBoundary(ui.rolling, function(view)
        if view.view and view.view.view_mode == "scroll" then
            return view.current_pos
        end
        return view.current_page
    end, function(before, after)
        return before == after
    end)
    wrapBoundary(ui.paging, function(view)
        return view.getTopPage and view:getTopPage() or view.current_page
    end, function(before, after)
        return before == 1 and after == before
    end)
end

---@param chapter ReaderChapterSession
local function schedulePrefetch(chapter)
    cancelPrefetch()
    if not chapter or chapter.request or chapter.target or chapter.switching then return end
    local identity = chapter.identity
    local source = identity and identity.source
    if not source or not identity.chapter_idx
        or type(chapter.toc) ~= "table" or type(source.prefetchChaptersAsync) ~= "function" then
        return
    end
    prefetch_job = source:prefetchChaptersAsync(identity, chapter.toc, identity.chapter_idx, PREFETCH_AHEAD)
end

---@param plugin table
---@param session ReaderSessionSnapshot
---@return boolean nav_target 切章导航目标已指定，跳过 pending 本地进度
function Chapter.onReaderReady(plugin, session)
    local ui = plugin.ui
    local identity = session.identity
    local previous = chapter_session
    local same_book = previous
        and previous.identity
        and previous.identity.source_id == identity.source_id
        and previous.identity.stable_id == identity.stable_id
    local chapter
    if same_book then
        ---@cast previous ReaderChapterSession
        chapter = previous
        cancelPrefetch()
        if chapter.request and chapter.request.cancel then chapter.request.cancel() end
        chapter.request = nil
        chapter.identity = identity
    else
        Chapter.clearActiveChapter(nil)
        -- 有缓存就先装上：离线时它是唯一真相（目录展示、章末切章都靠它）。
        -- 拉新交给 afterBootstrap 后台静默做，失败不动这份。
        local toc = require("source.toc").peek(identity.source_id, identity.stable_id)
        chapter = {
            identity = identity,
            toc = toc,
            open_refresh = true,
            switching = false,
        }
        if not toc or #toc == 0 then
            local progress = require("book.progress_db").get(identity.source_id, identity.stable_id)
            chapter.fallback_fraction = progress and progress.fraction or 0
        end
        chapter_session = chapter
    end

    local target = chapter.target
    local nav_target = target ~= nil and target.path == ui.document.file
    if target and not nav_target then
        chapter.target = nil
        chapter.switching = false
        closeTransitionNotice()
    end
    session.chapter = chapter
    if nav_target then closeTransitionNotice() end
    scheduleWarm(chapter, ui)
    applyChapterTarget(chapter, ui)
    wrapChapterReaderUi(ui)
    Snapshot.refresh(session)
    if not nav_target then
        local ready = require("book.progress_db").get(identity.source_id, identity.stable_id)
        if ready then ready = require("reader.session").resolvePosition(identity, ready, ui) end
        require("reader.session.progress").applyLocalPending(session, ready)
        Snapshot.refresh(session)
    end
    return nav_target
end

--- 源强制拉目录：优先 refreshTocAsync，否则 loadTocAsync(..., true)。
---@param source BookSource
---@return fun(src: BookSource, identity: BookIdentity, cb: fun(toc: BookChapter[]|nil, err: string|nil)): table|nil
local function tocRefreshFn(source)
    local refresh = source.refreshTocAsync
    if type(refresh) == "function" then return refresh end
    local load = source.loadTocAsync
    if type(load) ~= "function" then return nil end
    return function(src, id, cb)
        return load(src, id, cb, true)
    end
end

---@param plugin table
---@param session ReaderSessionSnapshot
function Chapter.afterBootstrap(plugin, session)
    local chapter = session.chapter
    -- 属主源可能已不在（第三方源插件被卸载）：章节照读，只是不发源事件、不预取。
    local source = chapter and session.identity.source
    if not source then return end
    if chapter.toc == nil then
        if chapter.toc_job then return end
        local identity = chapter.identity
        chapter.toc_job = require("source.toc").readAsync(identity.source_id, identity.stable_id, function(toc, err)
            chapter.toc_job = nil
            if chapter_session ~= chapter or session.chapter ~= chapter then return end
            chapter.toc = toc or {}
            if toc and #toc > 0 then chapter.fallback_fraction = nil end
            Snapshot.refresh(session)
            require("ui/uimanager"):setDirty(plugin.ui.dialog, "ui")
            if err or toc and #toc > 0 then
                require("reader.session.progress").onTocReady(session, err)
            end
            -- 读库失败也往下走：toc 已是空表，refreshTocIfNeeded 会联网重拉，不用用户手动刷新。
            Chapter.afterBootstrap(plugin, session)
        end)
        return
    end
    source:onEvent("chapter_changed", {
        identity = session.identity,
        position = require("reader.session.progress").position(session),
    })
    local has_toc = type(chapter.toc) == "table" and #chapter.toc > 0
    local format_ok = type(source.isTocCurrent) ~= "function" or source:isTocCurrent(chapter.toc)
    -- 格式仍认的旧目录先预取；格式过期的等刷新成功再预取，避免按旧 uid 下章。
    if has_toc and format_ok then schedulePrefetch(chapter) end
    Chapter.refreshTocIfNeeded(session)
end

--- 开书、翻页与联网恢复共用的静默拉新；失败保留开书重试意图。
---@param session ReaderSessionSnapshot|nil
function Chapter.refreshTocIfNeeded(session)
    local chapter = session and session.chapter
    local identity = chapter and chapter.identity
    local source = identity and identity.source
    if not source or chapter.toc == nil or chapter.toc_job
        or chapter.request or chapter.target or chapter.switching or chapter.refreshing_toc then
        return
    end
    local has_toc = #chapter.toc > 0
    local format_ok = type(source.isTocCurrent) ~= "function" or source:isTocCurrent(chapter.toc)
    local idx = tonumber(identity.chapter_idx)
    local remaining = has_toc and idx and (#chapter.toc - idx) or nil
    local near_end = remaining ~= nil and remaining <= Chapter.REFRESH_REMAINING
    -- 开书 / 缺目录 / 格式过期 / 剩余 ≤5 章：才打网拉新。中间章不刷。
    if not (chapter.open_refresh or not has_toc or not format_ok or near_end) then
        return
    end
    -- 有 refreshTocAsync 走强制；否则 loadTocAsync(..., true) 跳过缓存打网。
    -- 以前「有目录且无 refresh」直接 return：起点等源永久卡在旧目录，「已是最后一页」。
    local refresh = tocRefreshFn(source)
    if not refresh then
        chapter.open_refresh = nil
        if not has_toc then require("reader.session.progress").onTocReady(session, _("目录为空")) end
        return
    end
    if not require("ui/network/manager"):isConnected() then
        if not has_toc then
            require("reader.session.progress").onTocReady(session, _("网络不可用，请先连接 Wi-Fi"))
        end
        return
    end
    -- 节流挡住时保留 open_refresh，后续翻页或联网再试。
    -- 没有目录时用短间隔：空目录没有可保护的旧数据要尽快拉回来，但失败不能每次翻页都重打。
    local Toc = require("source.toc")
    if not Toc.allowRefresh(identity.source_id, identity.stable_id, not has_toc and Toc.EMPTY_RETRY_INTERVAL or nil) then
        if not has_toc then require("reader.session.progress").onTocReady(session, _("目录为空")) end
        return
    end
    local completed = false
    local job = refresh(source, identity, function(toc, err)
        completed = true
        chapter.toc_job = nil
        if chapter_session ~= chapter then return end
        local current = require("reader.session").current()
        if not current or current.chapter ~= chapter then return end
        if type(toc) ~= "table" or #toc == 0 then
            if not has_toc then require("reader.session.progress").onTocReady(current, err or _("目录为空")) end
            -- 失败：旧目录不动、不提示；有旧目录就继续预取。
            if has_toc and format_ok then schedulePrefetch(chapter) end
            return
        end
        chapter.open_refresh = nil
        chapter.toc = toc
        chapter.fallback_fraction = nil
        Snapshot.refresh(current)
        require("ui/uimanager"):setDirty(current.ui.dialog, "ui")
        require("reader.session.progress").onTocReady(current)
        schedulePrefetch(chapter)
    end)
    if not completed then chapter.toc_job = job end
end

---@param session ReaderSessionSnapshot|nil
---@return boolean clear_conflicts 是否清除进度冲突记忆
function Chapter.onCloseDocument(session)
    if not (chapter_session and chapter_session.switching) then
        Chapter.clearActiveChapter(session)
        return true
    end
    return false
end

--- 切章失败：收起提示、报错并恢复预取。
---@param chapter ReaderChapterSession
---@param text string
local function failRequest(chapter, text)
    closeTransitionNotice()
    require("ui.themes.widgets.toast"):new{ text = text, timeout = 3 }:show()
    schedulePrefetch(chapter)
end

---@param chapter ReaderChapterSession
---@param idx integer
---@param opts { within: number|nil, direction: "prev"|"next"|nil, xpointer: string|nil }
local function requestChapter(chapter, idx, opts)
    cancelPrefetch()
    showTransitionNotice()
    local identity = chapter.identity
    if not identity then return end
    local source = identity.source
    if not source then return end
    -- 切章 = 取章（网络 / 缓存）+ switchDocument（同步阻塞）；之后 ReaderReady 自己有 reader.ready 一段。
    local span = require("utils.perf").begin("chapter.switch")
    chapter.request = source:openBookAsync(identity, { chapter_idx = idx }, function(path, err, meta)
        chapter.request = nil
        span:lap("fetch")
        if chapter_session ~= chapter then return end
        -- 用户把准备窗转到后台：章节接着下，但不把正在读的书切走。
        if meta and meta.handled then
            closeTransitionNotice()
            schedulePrefetch(chapter)
            span:finish(Chapter.SLOW_SWITCH_MS, idx, "background")
            return
        end
        if not path then
            span:finish(Chapter.SLOW_SWITCH_MS, idx, "failed")
            failRequest(chapter, err or _("章节打开失败"))
            return
        end

        -- 目录跳转不带方向：一律落到章首；只有翻页越界（显式 prev）才回上一章尾部
        local within = opts.within
        local direction = within == nil and (opts.direction or "next") or nil
        chapter.target = {
            path = path,
            within = within,
            direction = direction,
            xpointer = opts.xpointer,
        }
        chapter.travel = direction

        local ReaderUI = require("apps/reader/readerui")
        local UIManager = require("ui/uimanager")
        -- 先把提示实际刷到屏幕，再让出一个 tick 启动 KOReader 的阻塞式 HTML 打开。
        -- 直接调用 switchDocument 会立刻被 ReaderUI 的 invisible opening message 覆盖，
        -- 用户看不到“正在切换”提示。
        if UIManager.forceRePaint then
            UIManager:forceRePaint()
        end
        UIManager:nextTick(function()
            if chapter_session ~= chapter then return end
            -- showReader 对不存在的文件只弹提示、不开新书；此时旧书已关，窗口栈清空后 KOReader 直接退出。
            if require("libs/libkoreader-lfs").attributes(path, "mode") ~= "file" then
                chapter.target = nil
                logger.warn("chapter switch missing file", idx, path)
                failRequest(chapter, _("章节文件不存在"))
                return
            end
            chapter.switching = true
            -- 邻章若已在子进程排完，这里等它把缓存落盘。switchDocument 随后按缓存打开。
            require("reader.session.cre_cache").finish(path)
            local ok, switch_err = pcall(function()
                if ReaderUI.instance then
                    ReaderUI.instance:switchDocument(path, true)
                else
                    ReaderUI:showReader(path, nil, true)
                end
            end)
            span:lap("switch"):finish(Chapter.SLOW_SWITCH_MS, idx)
            if not ok and chapter_session == chapter then
                chapter.switching = false
                chapter.target = nil
                logger.warn("chapter switch failed", idx, tostring(switch_err))
                failRequest(chapter, tostring(switch_err or _("章节打开失败")))
                -- 旧书可能已在 switchDocument 里关掉：没有阅读器了就回桌面，否则窗口栈清空会退出 KOReader。
                if not ReaderUI.instance then
                    local Desktop = require("desktop")
                    local fm = Desktop.ensureFileManager()
                    local host = Desktop.hostPlugin(fm)
                    if host then Desktop.open(host) end
                end
            end
        end)
    end)
end

---@param session ReaderSessionSnapshot|nil
---@param idx integer
---@param opts { within: number|nil, direction: "prev"|"next"|nil, xpointer: string|nil }|nil
---@return boolean
function Chapter.gotoChapter(session, idx, opts)
    if not session then return false end
    local chapter = session.chapter
    local current_idx = session.identity.chapter_idx
    if not chapter or type(chapter.toc) ~= "table"
        or chapter.request or chapter.target or chapter.switching
        or idx < 1 or idx > #chapter.toc then
        return false
    end
    if current_idx and idx == current_idx then
        local xpointer = opts and opts.xpointer
        if not xpointer then return false end
        session.ui:handleEvent(require("ui/event"):new("GotoXPointer", xpointer, xpointer))
        return true
    end
    requestChapter(chapter, idx, opts or {})
    return true
end

--- 手动强制刷新目录：绕过开书节流，只服务连续章节会话。断网 / 不支持 / 正在切章时直接失败提示。
---@param session ReaderSessionSnapshot|nil
---@return boolean started
function Chapter.refreshToc(session)
    local chapter = session and session.chapter
    local identity = session and session.identity
    if not chapter or not identity or identity.chapter_idx == nil then return false end
    if chapter.request or chapter.target or chapter.switching or chapter.refreshing_toc then return false end
    if not require("ui/network/manager"):isConnected() then
        require("ui.themes.widgets.toast"):new{ text = _("网络不可用，请先连接 Wi-Fi"), timeout = 3 }:show()
        return false
    end
    local source = identity.source
    local refresh = source and tocRefreshFn(source)
    if not refresh then
        require("ui.themes.widgets.toast"):new{ text = _("当前书源不支持刷新目录"), timeout = 3 }:show()
        return false
    end
    if chapter.toc_job and chapter.toc_job.cancel then chapter.toc_job.cancel() end
    chapter.refreshing_toc = true
    local waiting = require("ui.themes.widgets.progress_dialog"):new{
        title = _("刷新目录"),
        text = _("正在拉取最新目录…"),
        dismissable = false,
        on_cancel = function()
            if chapter.toc_job and chapter.toc_job.cancel then chapter.toc_job.cancel() end
            chapter.toc_job, chapter.toc_refresh_dialog, chapter.refreshing_toc = nil, nil, nil
        end,
    }
    chapter.toc_refresh_dialog = waiting
    waiting:show()
    local completed = false
    local job = refresh(source, identity, function(toc, err)
        completed = true
        -- 取消 / 关书会清掉 toc_refresh_dialog；迟到回包不能再 toast 或改 toc。
        if chapter.toc_refresh_dialog ~= waiting then return end
        chapter.toc_job = nil
        chapter.toc_refresh_dialog, chapter.refreshing_toc = nil, nil
        waiting:close()
        -- 只认当前快照仍挂着这份 chapter；关书 / 换书会清掉 session.chapter。
        if session.chapter ~= chapter then return end
        if type(toc) ~= "table" or #toc == 0 then
            require("ui.themes.widgets.toast"):new{
                text = err or _("目录刷新失败"),
                timeout = 3,
            }:show()
            return
        end
        chapter.open_refresh = nil
        chapter.toc = toc
        chapter.fallback_fraction = nil
        Snapshot.refresh(session)
        if session.ui and session.ui.dialog then
            require("ui/uimanager"):setDirty(session.ui.dialog, "ui")
        end
        require("reader.session.progress").onTocReady(session)
        schedulePrefetch(chapter)
        require("ui.themes.widgets.toast"):new{
            text = T(_("目录已更新（%1 章）"), #toc),
            timeout = 2,
        }:show()
    end)
    if not completed then chapter.toc_job = job end
    return true
end

--- 重新下载当前章：删掉这一章的缓存文件，按同一章号重新打开，其它章不动。
--- 断网时不删（删了就读不了），正在切章 / 取章时忽略。
---@param session ReaderSessionSnapshot|nil
---@return boolean started
function Chapter.reloadChapter(session)
    local chapter = session and session.chapter
    local idx = session and session.identity.chapter_idx
    if not chapter or not idx or chapter.request or chapter.target or chapter.switching then return false end
    if not require("ui/network/manager"):isConnected() then
        require("ui.themes.widgets.toast"):new{ text = _("网络不可用，请先连接 Wi-Fi"), timeout = 3 }:show()
        return false
    end
    local identity = session.identity
    os.remove(require("utils.paths").chapterPath(identity.stable_id, idx, identity.source_id))
    local entry = chapter.toc and chapter.toc[idx]
    if entry and identity.source.dropChapterCache then identity.source:dropChapterCache(identity, entry) end
    requestChapter(chapter, idx, {})
    return true
end

---@param session ReaderSessionSnapshot|nil
---@param delta integer
---@return boolean
function Chapter.onChapterBoundary(session, delta)
    if not session then return false end
    local chapter = session.chapter
    if not chapter or type(chapter.toc) ~= "table" then
        return false
    end
    if chapter.request or chapter.target or chapter.switching then
        return true
    end
    local current = tonumber(session.identity.chapter_idx)
    if not current then return false end
    local target = current + delta
    if target > #chapter.toc then Chapter.refreshTocIfNeeded(session) end
    if target < 1 or target > #chapter.toc then return false end
    requestChapter(chapter, target, {
        direction = delta < 0 and "prev" or "next",
    })
    return true
end

return Chapter
