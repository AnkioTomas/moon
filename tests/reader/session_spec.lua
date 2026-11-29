--[[--
reader.session 离线用例：身份自举 / 快照 / page_changed 分发 / 会话清理。

@module tests.reader.session_spec
--]]
---@diagnostic disable: undefined-field, missing-fields, redundant-parameter, missing-parameter, inject-field, assign-type-mismatch, param-type-mismatch, cast-type-mismatch, return-type-mismatch, cast-local-type

local Assert = require("support.assert")
local Stubs = require("support.stubs")
Stubs.install()
Stubs.reset()

-- 假章节路径 /cache/N.html 视作存在；切章前会校验目标文件。
do
    local lfs = require("libs/libkoreader-lfs")
    local attributes = lfs.attributes
    lfs.attributes = function(path, name)
        if tostring(path):find("^/cache/") and name == "mode" then return "file" end
        return attributes(path, name)
    end
end

local calls = { tracker = {}, progress = {}, chapter = {}, reader = {}, book = {} }
local progress_saves = 0
-- KOReader 全局设置桩：repairMetadataArc 读写
local ko_settings, ko_deleted = {}, {}
_G.G_reader_settings = {
    isTrue = function(_, key) return ko_settings[key] == true end,
    hasNot = function(_, key) return ko_settings[key] == nil end,
    delSetting = function(_, key) ko_settings[key] = nil; ko_deleted[#ko_deleted + 1] = key end,
    nilOrTrue = function() return true end,
    readSetting = function(_, key) return ko_settings[key] end,
}
local defer_tracker_stop = false
local tracker_stop_done
local resolved_source
local stored_toc = {}
local stale_toc = {}
local toc_reads = 0
local book_fraction = 0.25
local auto_mark_read = false
local emitted = {}
--- 测试源的 onEvent：记到最近一次 mkPlugin 返回的 emitted。
local SourceStub = { __index = { onEvent = function(self, ev, payload)
    emitted[#emitted + 1] = { ev = ev, payload = payload, source = self }
end } }
---@param source table
---@return table
local function withEvents(source)
    if not getmetatable(source) then setmetatable(source, SourceStub) end
    return source
end
local default_source = {
    id = "moon",
    type = "book",
    putProgressAsync = function() end,
    syncProgressAsync = function(_, opts, cb)
        calls.progress[#calls.progress + 1] = { "sync", opts.identity, opts.dirty_only }
        if cb then cb({}) end
    end,
    syncNotesAsync = function(_, opts, cb)
        calls.notes = calls.notes or {}
        calls.notes[#calls.notes + 1] = { opts.identity, opts.dirty_only and "dirty" or "sync" }
        if cb then cb({}) end
    end,
    syncStatsAsync = function(_, _, cb) if cb then cb({}) end end,
}
local chapter_default_source = {
    id = "moon",
    type = "chapter",
    putProgressAsync = default_source.putProgressAsync,
    syncProgressAsync = default_source.syncProgressAsync,
    syncNotesAsync = default_source.syncNotesAsync,
    syncStatsAsync = default_source.syncStatsAsync,
}

package.preload["book.store"] = function()
    local function identityFor(path)
            if path == "/x/book.epub" then
                return {
                    source_id = "moon",
                    stable_id = "b1",
                    chapter_idx = nil,
                    book = { title = "整本书" },
                    source = withEvents(resolved_source or default_source),
                }
            end
            if path == "/other/3.html" then
                return {
                    source_id = "moon",
                    stable_id = "b2",
                    chapter_idx = 3,
                    book = { title = "旧章书" },
                    source = withEvents(resolved_source or chapter_default_source),
                }
            end
            if path == "/other/9.html" then
                return {
                    source_id = "moon",
                    stable_id = "b2",
                    chapter_idx = 9,
                    book = { title = "旧章书" },
                    source = withEvents(resolved_source or chapter_default_source),
                }
            end
            if path == "/other/plain.epub" then
                return {
                    source_id = "local",
                    stable_id = "/other/plain.epub",
                    chapter_idx = nil,
                    book = { title = "plain" },
                    source = withEvents({ id = "local", type = "book" }),
                }
            end
            local cache_idx = path:match("^/cache/(%d+)%.html$")
            if cache_idx then
                return {
                    source_id = "moon",
                    stable_id = "chapters",
                    chapter_idx = tonumber(cache_idx),
                    book = { title = "章节书" },
                    source = withEvents(resolved_source or chapter_default_source),
                }
            end
            return nil
        end
        return {
            identityFor = identityFor,
            ensureIdentity = identityFor,
        }
end
local toc_allow_refresh = true
local toc_refresh_checks = 0
package.preload["source.toc"] = function()
    return {
        peek = function(_source_id, stable_id)
            toc_reads = toc_reads + 1
            return stored_toc[stable_id]
        end,
        readAsync = function(_source_id, stable_id, cb)
            local cancelled = false
            require("ui/uimanager"):nextTick(function()
                if not cancelled then cb(stored_toc[stable_id] or stale_toc[stable_id]) end
            end)
            return { cancel = function() cancelled = true end }
        end,
        read = function(_source_id, stable_id, stale)
            toc_reads = toc_reads + 1
            if stale then return stored_toc[stable_id] or stale_toc[stable_id] end
            return stored_toc[stable_id]
        end,
        allowRefresh = function()
            toc_refresh_checks = toc_refresh_checks + 1
            return toc_allow_refresh
        end,
    }
end

local injected = {}
package.preload["reader.prefs"] = function()
    return {
        inject = function(doc_settings) injected[#injected + 1] = "prefs:" .. doc_settings.id end,
        injectComic = function(doc_settings) injected[#injected + 1] = "comic:" .. doc_settings.id end,
        apply = function() end,
        captureAndSave = function() end,
    }
end

package.preload["book.books_db"] = function()
    return {
        markReadAutomatically = function(source_id, stable_id)
            calls.book[#calls.book + 1] = { "auto_read", source_id, stable_id }
            return true
        end,
        markReadComplete = function(source_id, stable_id)
            calls.book[#calls.book + 1] = { "complete", source_id, stable_id }
            return true
        end,
    }
end
package.preload["utils.settings"] = function()
    return {
        get = function()
            return { auto_mark_read_at_99 = auto_mark_read }
        end,
    }
end

package.preload["reader.session.stats"] = function()
    return {
        start = function(ui, identity)
            calls.tracker[#calls.tracker + 1] = { "start", ui, identity }
        end,
        stop = function(done)
            calls.tracker[#calls.tracker + 1] = { "stop" }
            if defer_tracker_stop then
                tracker_stop_done = done
            elseif done then
                done()
            end
        end,
        onPage = function(ui, page)
            calls.tracker[#calls.tracker + 1] = { "onPage", page }
        end,
    }
end

package.preload["reader.session.note"] = function()
    return {
        save = function(ui, identity, changed, cb)
            calls.notes = calls.notes or {}
            calls.notes[#calls.notes + 1] = { identity, ui, changed }
            if cb then cb(true) end
        end,
        applyLocal = function(ui, identity)
            calls.notes = calls.notes or {}
            calls.notes[#calls.notes + 1] = { identity, "apply_local" }
            return 0
        end,
        pull = function(ui, identity)
            calls.notes = calls.notes or {}
            calls.notes[#calls.notes + 1] = { identity, "pull" }
        end,
    }
end

package.preload["reader.session.progress"] = function()
    return {
        save = function(_snapshot, cb)
            progress_saves = progress_saves + 1
            if cb then cb(true) end
        end,
        pull = function(snapshot)
            calls.progress[#calls.progress + 1] = { "pull", snapshot and snapshot.identity }
        end,
        onTocReady = function(snapshot, err)
            calls.progress[#calls.progress + 1] = { "toc_ready", snapshot.identity, err }
        end,
        push = function(ui, identity)
            calls.progress[#calls.progress + 1] = { "push", identity }
        end,
        clearConflicts = function()
            calls.progress[#calls.progress + 1] = { "clearConflicts" }
        end,
        applyLocalPending = function(snapshot)
            calls.progress[#calls.progress + 1] = { "applyLocalPending", snapshot and snapshot.identity }
        end,
        position = function(snapshot)
            local identity = snapshot and snapshot.identity
            calls.progress_position_identity = identity
            local fraction = identity and identity.chapter_idx and 0.75 or book_fraction
            return {
                fraction = fraction,
                chapter_idx = identity and identity.chapter_idx,
                chapter_fraction = identity and identity.chapter_idx and 0.5 or nil,
            }
        end,
    }
end

package.loaded["reader.page"] = nil
package.preload["reader.page"] = function()
    return {
        onCreate = function(plugin)
            calls.reader[#calls.reader + 1] = { "onCreate" }
        end,
    }
end
local bar_apply_count = 0
local current_resume_plugin
-- 扩展点（真机由状态栏 feature 登记）
local Ext = require("utils.extension")
Ext.add("reader.preferences", function(ui)
    bar_apply_count = bar_apply_count + 1
    Assert.eq(ui, current_resume_plugin and current_resume_plugin.ui)
end)
Ext.add("reader.doc_settings", function(doc_settings) injected[#injected + 1] = "bars:" .. doc_settings.id end)
local Themed = require("support.theme_stubs")
Themed.install()
Themed.on_show = function(o) require("ui/uimanager"):show(o) end
local end_dialog_identity
package.preload["reader.end_dialog"] = function()
    return {
        show = function(_, identity)
            end_dialog_identity = identity
        end,
    }
end

local cover_saves = {}
package.preload["book.cover"] = function()
    return {
        save = function(doc, target) cover_saves[#cover_saves + 1] = { doc = doc, target = target } end,
    }
end

package.preload["book.stats_db"] = function()
    return {
        summaryByBook = function(source_id, stable_id)
            if source_id == "moon" and (stable_id == "b1" or stable_id == "chapters") then
                return { total_seconds = 6000, pages = 100, last_read = 0 }
            end
            return { total_seconds = 0, pages = 0, last_read = 0 }
        end,
    }
end

local Session = require("reader.session")

local function asyncChapter(path, cb)
    local cancelled = false
    require("ui/uimanager"):nextTick(function()
        if not cancelled then cb(path) end
    end)
    return { cancel = function() cancelled = true end }
end

---@param path string
local function mkPlugin(path)
    emitted = {}
    local plugin = {
        ui = {
            document = {
                file = path,
                getPageCount = function()
                    return 200
                end,
            },
            getCurrentPage = function()
                return 5
            end,
        },
    }
    return plugin, emitted
end

-- 唤醒阅读器时必须重新应用顶栏/底栏偏好，防止 KOReader 恢复流程覆盖关闭状态；
-- 并整页标脏，避免 screensaver 关掉后 eInk 留白。
do
    local plugin = mkPlugin("/other/plain.epub")
    plugin.ui.dialog = "reader-dialog"
    current_resume_plugin = plugin
    local UIManager = require("ui/uimanager")
    local dirty = {}
    local old_dirty = UIManager.setDirty
    UIManager.setDirty = function(_, widget, mode)
        dirty[#dirty + 1] = { widget = widget, mode = mode }
    end
    Session.onResume(plugin)
    UIManager.setDirty = old_dirty
    Assert.eq(bar_apply_count, 1)
    Assert.len(dirty, 1)
    Assert.eq(dirty[1].widget, "reader-dialog")
    Assert.eq(dirty[1].mode, "full")
    current_resume_plugin = nil
end

-- 首次路径由源解析；Session 只接管 ReaderReady 交接和后续切章。
do
    local callback
    local cancelled, opened = 0, 0
    local source = {
        type = "chapter",
        openBookAsync = function(_, _, _, cb)
            opened = opened + 1
            local active = true
            callback = function(...)
                if active then cb(...) end
            end
            return { cancel = function()
                active = false
                cancelled = cancelled + 1
            end }
        end,
        prefetchChaptersAsync = function(_, _, _, from_idx, count)
            calls.prefetch = { from_idx = from_idx, count = count }
            return { cancel = function() calls.prefetch_cancelled = true end }
        end,
    }
    package.preload["apps/reader/readerui"] = function()
        return {
            instance = {
                switchDocument = function(_, path)
                    calls.switched_path = path
                end,
            },
        }
    end
    local identity = { source_id = "moon", stable_id = "chapters", source = source,
        book = { source_id = "moon", stable_id = "chapters", title = "章节书" } }
    resolved_source = source
    local toc = { { idx = 1 }, { idx = 2 } }
    stored_toc.chapters = toc
    local plugin = mkPlugin("/cache/1.html")
    -- KOReader 归档坏状态（开关开、目录没了）在开书时修掉；目录在就不碰
    ko_settings.document_metadata_arc_on_closing = true
    Session.onReaderReady(plugin)
    Assert.eq(emitted[#emitted].ev, "reading_started")
    Assert.eq(emitted[#emitted].payload.identity.stable_id, "chapters")
    Assert.not_nil(emitted[#emitted].payload.position)
    Assert.eq(table.concat(ko_deleted, ","), "document_metadata_arc_on_closing")
    Assert.is_nil(ko_settings.document_metadata_arc_on_closing)
    ko_settings.document_metadata_arc_on_closing, ko_settings.document_metadata_arc_folder = true, "/mnt/us/arc"
    Session.repairMetadataArc()
    Assert.eq(#ko_deleted, 1)
    Assert.is_true(ko_settings.document_metadata_arc_on_closing)

    Assert.eq(calls.prefetch.from_idx, 1)
    Assert.eq(calls.prefetch.count, 3)

    -- 本章：无定位点不重开；带定位点（目录锚点 / 笔记）原地跳转
    local events = {}
    plugin.ui.handleEvent = function(_, ev) events[#events + 1] = ev end
    Assert.is_false(Session.gotoChapter(1))
    Assert.is_true(Session.gotoChapter(1, { xpointer = "#id_3" }))
    Assert.eq(opened, 0)
    Assert.len(events, 1)
    Assert.eq(events[1].handler, "onGotoXPointer")
    Assert.eq(events[1].args[1], "#id_3")

    local ChapterMode = require("reader.session.chapter")
    Assert.is_false(ChapterMode.onChapterBoundary(Session.current(), -1), "首章不能继续向前")
    Assert.is_true(ChapterMode.onChapterBoundary(Session.current(), 1), "章末触发下一章")
    Assert.eq(opened, 1)
    -- 在途期间重复边界事件仍算「已处理」（吞掉原生 EndOfBook 弹窗），但不再发起第二次请求
    Assert.is_true(ChapterMode.onChapterBoundary(Session.current(), 1), "请求在途时锁住重复边界事件")
    Assert.eq(opened, 1, "在途时不得重复发起切章请求")
    callback(nil, "download failed")
    Assert.is_true(Session.gotoChapter(2), "失败后允许再次切章")

    -- 手动打开其他文档会取消旧切章任务并丢弃迟到回调。
    local manual_plugin = mkPlugin("/other/3.html")
    Session.onReaderReady(manual_plugin)
    Assert.eq(cancelled, 1)
    callback("/cache/2.html")
    Assert.is_nil(calls.switched_path)
    Assert.is_false(Session.gotoChapter(1))
    Session.onCloseDocument(manual_plugin)
    resolved_source = nil
end

-- 异步源返回目标章后，Session 切换文档并在新 ReaderReady 继续沿用目录。
do
    local toc = { { idx = 1 }, { idx = 2 } }
    local UIManager = require("ui/uimanager")
    local old_show, old_close = UIManager.show, UIManager.close
    local transition_notice, transition_closes = nil, 0
    UIManager.show = function(self, widget)
        if widget and widget.text == "正在切换章节，请稍候…" then
            transition_notice = widget
        end
        return old_show(self, widget)
    end
    UIManager.close = function(self, widget)
        if widget == transition_notice then transition_closes = transition_closes + 1 end
        return old_close(self, widget)
    end
    local source = {
        type = "chapter",
        openBookAsync = function(_, _, opts, cb)
            local idx = opts.chapter_idx
            stored_toc.chapters = toc
            return asyncChapter("/cache/" .. idx .. ".html", cb)
        end,
        prefetchChaptersAsync = function(_, _, _, from_idx, count)
            calls.prefetch = { from_idx = from_idx, count = count }
            return { cancel = function() end }
        end,
    }
    local identity = { source_id = "moon", stable_id = "chapters", source = source,
        book = { source_id = "moon", stable_id = "chapters" } }
    resolved_source = source
    stored_toc.chapters = toc
    local function countPulls()
        local n = 0
        for _, entry in ipairs(calls.progress) do
            if entry[1] == "pull" then n = n + 1 end
        end
        return n
    end
    local plugin = mkPlugin("/cache/1.html")
    local pulls_before = countPulls()
    Session.onReaderReady(plugin)
    Assert.eq(countPulls(), pulls_before + 1, "冷打开只 pull 一次")
    Assert.is_true(Session.gotoChapter(2))
    Stubs.flush()
    Assert.eq(calls.switched_path, "/cache/2.html")
    Assert.not_nil(transition_notice)
    Assert.eq(transition_closes, 0, "新 ReaderReady 前切章提示继续显示")
    plugin.ui.document.file = "/cache/2.html"
    local toc_reads_before_switch_ready = toc_reads
    Session.onReaderReady(plugin)
    Assert.eq(transition_closes, 1, "目标章节 ReaderReady 后必须关闭切章提示")
    Assert.eq(countPulls(), pulls_before + 1, "连续切章不应再 pull")
    Assert.eq(toc_reads, toc_reads_before_switch_ready, "连续切章复用已加载目录")
    Assert.len(Session.toc(), 2)

    -- 目录回跳上一章落到章首，不是章尾
    local events = {}
    plugin.ui.handleEvent = function(_, ev) events[#events + 1] = ev end
    Assert.is_true(Session.gotoChapter(1))
    Stubs.flush()
    Assert.eq(calls.switched_path, "/cache/1.html")
    plugin.ui.document.file = "/cache/1.html"
    Session.onReaderReady(plugin)
    Stubs.flush()
    local ev = events[#events]
    Assert.eq(ev.handler, "onGotoPage")
    Assert.eq(ev.args[1], 1)
    plugin.ui.handleEvent = nil

    Session.onCloseDocument(plugin)
    resolved_source = nil
    UIManager.show, UIManager.close = old_show, old_close
end

-- .moon 外文档统一归 local，并按 local 属主源分发
do
    local plugin, emitted = mkPlugin("/other/plain.epub")
    local progress_before = #calls.progress
    Session.onReaderReady(plugin)
    Assert.not_nil(Session.current())
    Assert.eq(Session.current().identity.source_id, "local")
    Assert.eq(Session.current().identity.source.id, "local")
    Assert.eq(calls.tracker[#calls.tracker][1], "start")
    -- 整本书冷打开：先按本地记录回落位置，再拉云端对比。
    Assert.eq(calls.progress[progress_before + 1][1], "applyLocalPending")
    Assert.eq(calls.progress[progress_before + 2][1], "pull")
    Assert.eq(calls.reader[#calls.reader][1], "onCreate")
end

-- 注解事件：落盘后有网即 dirty push。
do
    local plugin = mkPlugin("/x/book.epub")
    plugin.ui.annotation = { annotations = { { text = "高亮" } } }
    Session.onReaderReady(plugin)
    local notes_before = #(calls.notes or {})
    local changed = { { text = "变更描述" }, nb_highlights_added = -1, index_modified = -3 }
    Session.onAnnotationsModified(plugin, changed)
    Stubs.flush()
    local saved = calls.notes[notes_before + 1]
    Assert.eq(saved[1].stable_id, "b1")
    Assert.eq(saved[2], plugin.ui)
    Assert.eq(saved[3], changed, "变更描述要透传给 SessionNote.save（删除墓碑靠它判 index_modified）")
    local pushed = calls.notes[notes_before + 2]
    Assert.eq(pushed[1].stable_id, "b1")
    Assert.eq(pushed[2], "dirty")
    Session.onCloseDocument(plugin)
end

-- 注解事件离线：只落盘，不 push，也不走 runWhenConnected 弹联网提示。
do
    local NetworkMgr = require("ui/network/manager")
    local old_connected, old_run = NetworkMgr.isConnected, NetworkMgr.runWhenConnected
    local prompted = false
    NetworkMgr.isConnected = function() return false end
    NetworkMgr.runWhenConnected = function() prompted = true end
    local plugin = mkPlugin("/x/book.epub")
    plugin.ui.annotation = { annotations = { { text = "高亮" } } }
    Session.onReaderReady(plugin)
    local notes_before = #(calls.notes or {})
    Session.onAnnotationsModified(plugin, { { text = "变更描述" } })
    Stubs.flush()
    Assert.eq(calls.notes[notes_before + 1][2], plugin.ui)
    Assert.is_nil(calls.notes[notes_before + 2], "离线不 push")
    Assert.is_false(prompted, "离线不弹联网提示")
    NetworkMgr.isConnected, NetworkMgr.runWhenConnected = old_connected, old_run
    Session.onCloseDocument(plugin)
end

-- ReaderReady 遇到整本书必须立即丢弃残留的章节会话。
do
    stored_toc.chapters = { { idx = 1 }, { idx = 2 } }
    Session.onReaderReady(mkPlugin("/cache/1.html"))
    local plugin = mkPlugin("/other/plain.epub")
    Session.onReaderReady(plugin)
    Assert.is_false(Session.gotoChapter(1), "整本书打开时清除旧章节会话")
    Session.onCloseDocument(plugin)
end

-- 库里没有路径登记的文件：弹 Confirm 引导从桌面打开，ok 关文档，不建会话
do
    local UIManager = require("ui/uimanager")
    local shown = {}
    local old_show = UIManager.show
    UIManager.show = function(_, widget)
        shown[#shown + 1] = widget
    end

    local plugin, emitted = mkPlugin(require("utils.paths").root() .. "/cache/moon/book/unknown/1.html")
    stored_toc.chapters = { { idx = 1 } }
    Session.onReaderReady(mkPlugin("/cache/1.html"))
    local closed = 0
    plugin.ui.onClose = function()
        closed = closed + 1
    end
    Session.onReaderReady(plugin)
    Assert.is_nil(Session.current(), "拒开不建会话")
    Assert.is_false(Session.gotoChapter(1), "无法识别的文档也清除章节会话")
    Assert.eq(#shown, 1)
    Assert.eq(shown[1].text, "无法识别此书，请从月读打开。")
    Assert.eq(shown[1].ok_text, "关闭文档")
    Assert.eq(shown[1].cancel_text, "仍要阅读")
    Assert.eq(#emitted, 0)
    shown[1].ok_callback()
    Assert.eq(closed, 1, "点 ok 调 ui:onClose()")
    Session.onCloseDocument(plugin)
    Assert.eq(#emitted, 0, "未知文档关闭时不通知当前源")
    UIManager.show = old_show
end

-- 有身份文档：建会话并快照页码/页数/百分比
do
    local plugin, emitted = mkPlugin("/x/book.epub")
    Session.onReaderReady(plugin)
    Assert.not_nil(Session.current())
    local cur = Session.current()
    Assert.eq(cur.identity.stable_id, "b1")
    Assert.eq(cur.page, 5)
    Assert.eq(cur.total_pages, 200)
    Assert.eq(cur.percent, 25)
    Assert.is_nil(Session.toc(), "整本书没有章节目录")
    Assert.is_nil(Session.chapterTitle(), "整本书无章节标题")
    Assert.eq(cur.identity.source.id, "moon", "属主源来自身份")
    -- 统计拿到的是内存身份（DB 写入异步，同 tick 查不到）
    local start_call = calls.tracker[#calls.tracker]
    Assert.eq(start_call[1], "start")
    Assert.eq(start_call[2].identity.stable_id, "b1")

    -- 翻页：更新快照 + 刷新 + 分发 page_changed
    local UIManager = require("ui/uimanager")
    local old_dirty, dirtied = UIManager.setDirty, false
    UIManager.setDirty = function() dirtied = true end
    Session.onPageUpdate(plugin, 6)
    UIManager.setDirty = old_dirty
    Assert.eq(Session.current().page, 6)
    Assert.is_true(not dirtied, "翻页不额外刷新：ReaderView 自己会重画，栏绘制时现取快照")
    local ev = emitted[#emitted]
    Assert.eq(ev.ev, "page_changed")
    Assert.eq(ev.payload.identity.stable_id, "b1")
    Assert.eq(ev.payload.page, 6)
    Assert.eq(ev.payload.total_pages, 200)
    Session.onPosUpdate(plugin, 1234, 7)
    Assert.eq(Session.current().page, 7, "滚动视图按页码走同一条路径")
    Session.onPageUpdate(plugin, 6)
    Assert.eq(ev.payload.percent, 25)

    -- 滚动视图同路径
    Session.onPageUpdate(plugin, 7)
    Assert.eq(emitted[#emitted].payload.page, 7)

    local book_calls = #calls.book
    book_fraction = 0.989
    Session.onPageUpdate(plugin, 198)
    Assert.eq(#calls.book, book_calls, "98.9% 不自动标记已读")
    book_fraction = 0.99
    Session.onPageUpdate(plugin, 199)
    Assert.eq(#calls.book, book_calls, "默认关闭时 99% 不自动标记已读")
    auto_mark_read = true
    Session.onPageUpdate(plugin, 199)
    Assert.eq(calls.book[#calls.book][1], "auto_read", "99% 自动标记已读")
    Assert.eq(cur.identity.book.read_state, 1)
    cur.identity.book.read_state = 2
    auto_mark_read = false
    book_fraction = 1
    Session.onPageUpdate(plugin, 200)
    Assert.eq(calls.book[#calls.book][1], "complete", "100% 必须覆盖手动未读")
    -- 没有 book 缓存可回写：末页反复翻页只写一次库。
    local saved_book = cur.identity.book
    cur.identity.book = nil
    local n = #calls.book
    Session.onPageUpdate(plugin, 200)
    Session.onPageUpdate(plugin, 200)
    Assert.eq(#calls.book, n + 1, "末页不在每次翻页时重复写库")
    cur.identity.book = saved_book
    Assert.eq(cur.identity.book.read_state, 1)
    book_fraction = 0.25

    -- 阅读中唤醒：通知源重启休眠时停掉的定时任务（微信时长心跳），带当前位置
    local emitted_before_resume = #emitted
    current_resume_plugin = plugin
    Session.onResume(plugin)
    current_resume_plugin = nil
    Assert.eq(#emitted, emitted_before_resume + 1)
    Assert.eq(emitted[#emitted].ev, "reading_resumed")
    Assert.eq(emitted[#emitted].payload.identity.stable_id, "b1")
    Assert.not_nil(emitted[#emitted].payload.position)

    local progress = require("book.progress")
    local decision = progress.decision(cur.identity)
    decision.phase = "choosing"
    local saves_before = #calls.progress
    local saved_before = progress_saves
    Session.onSuspend(plugin)
    local pushed = false
    for index = saves_before + 1, #calls.progress do
        if calls.progress[index][1] == "sync" then pushed = true end
    end
    Assert.is_true(progress_saves > saved_before, "未决时休眠仍保存本地进度")
    Assert.is_false(pushed, "休眠不替用户选择本地，也不上推")
    decision.phase = "ready"

    -- 关文档：推进度/结清/通知源/清会话（真关书还会清进度冲突记忆）
    defer_tracker_stop = true
    local emitted_before_close = #emitted
    Session.onCloseDocument(plugin)
    Assert.eq(calls.progress[#calls.progress][1], "clearConflicts")
    Assert.is_true(calls.progress[#calls.progress - 1][1] ~= "sync",
        "时长推完之前不推进度：微信时长上报会写云端位置")
    tracker_stop_done()
    tracker_stop_done = nil
    defer_tracker_stop = false
    Assert.is_nil(Session.current(), "关书清会话")
    Assert.eq(calls.progress[#calls.progress][1], "sync")
    Assert.is_true(calls.progress[#calls.progress][3],
        "关书进度只能上传，不能立即回拉旧云端值")
    Assert.eq(calls.tracker[#calls.tracker][1], "stop")
    Assert.eq(#emitted, emitted_before_close + 1, "关书只给源发 reading_stopped")
    Assert.eq(emitted[#emitted].ev, "reading_stopped")
    Assert.eq(calls.notes[#calls.notes][1].stable_id, "b1", "注解同步复用阅读身份")
    Assert.eq(calls.notes[#calls.notes][2], "dirty", "关书注解只推脏，完整 pull 留给下次开书")
    Assert.is_nil(Session.current(), "关闭文档清理阅读状态")

    -- 不活跃时翻页：统计照收，源不收事件
    local n = #emitted
    Session.onPageUpdate(plugin, 8)
    Assert.eq(#emitted, n, "不活跃不分发")
    Assert.eq(calls.tracker[#calls.tracker][1], "onPage")
end

-- 章节文件：chapter_idx 只来自物理路径身份，目录只在活动章节会话可见。
do
    local toc = {}
    for i = 1, 10 do toc[i] = { idx = i, title = tostring(i) } end
    stored_toc.b2 = toc
    local plugin, emitted = mkPlugin("/other/9.html")
    Session.onReaderReady(plugin)
    Assert.not_nil(Session.current(), "章会话活跃")
    local cur = Session.current()
    Assert.eq(cur.identity.stable_id, "b2")
    Assert.eq(cur.identity.chapter_idx, 9)
    Assert.len(Session.toc(), 10)
    Assert.eq(Session.chapterTitle(), "9", "章节标题来自 toc title")
    Assert.eq(cur.identity.book.title, "旧章书")
    Assert.eq(cur.identity.source.id, "moon")
    Assert.eq(cur.percent, 75, "章节快照使用当前会话身份计算全书进度")
    Assert.eq(calls.progress_position_identity, cur.identity)
    Assert.is_nil(calls.chapter[#calls.chapter], "章节落点不再由 chapters 门面处理")
    Session.onCloseDocument(plugin)
    Assert.is_false(Session.gotoChapter(1), "真关书清除目录状态")
end

-- 已停在末页的文档 ReaderReady 后无需再翻页，也必须收敛为已读。
do
    local plugin = mkPlugin("/x/book.epub")
    book_fraction = 1
    Session.onReaderReady(plugin)
    Assert.eq(calls.book[#calls.book][1], "complete")
    Assert.eq(Session.current().identity.book.read_state, 1)
    book_fraction = 0.25
    Session.onCloseDocument(plugin)
end

-- 缺目录时 afterBootstrap 走 refreshTocAsync（没有则 loadTocAsync）补上。
do
    stored_toc.chapters = nil
    toc_allow_refresh = true
    local loaded
    local source = {
        type = "chapter",
        refreshTocAsync = function(_, identity, cb)
            loaded = identity.stable_id
            cb({ { idx = 1, title = "新" }, { idx = 2 } })
            return { cancel = function() end }
        end,
        prefetchChaptersAsync = function()
            return { cancel = function() end }
        end,
        putProgressAsync = default_source.putProgressAsync,
        syncProgressAsync = default_source.syncProgressAsync,
        syncNotesAsync = default_source.syncNotesAsync,
        syncStatsAsync = default_source.syncStatsAsync,
    }
    resolved_source = source
    local plugin = mkPlugin("/cache/1.html")
    Session.onReaderReady(plugin)
    Assert.is_nil(loaded, "首绘不等待冷目录")
    Assert.not_nil(Session.current(), "目录未恢复时当前章节仍可阅读")
    require("support.stubs").flush()
    Assert.eq(loaded, "chapters")
    Assert.len(Session.toc(), 2)
    Assert.eq(Session.toc()[1].title, "新")
    Session.onCloseDocument(plugin)
    resolved_source = nil
end

-- 已有目录时开书仍后台 refresh；失败不动旧目录、不提示，章末照常切章。
do
    stored_toc.chapters = { { idx = 1, title = "一" }, { idx = 2, title = "二" }, { idx = 3, title = "三" } }
    toc_allow_refresh = true
    local refreshed, opened_idx = false, nil
    local source = {
        type = "chapter",
        isTocCurrent = function() return true end,
        refreshTocAsync = function(_, _, cb)
            refreshed = true
            cb(nil, "网络不可用")
            return { cancel = function() end }
        end,
        openBookAsync = function(_, _, opts, cb)
            opened_idx = opts.chapter_idx
            return asyncChapter("/cache/2.html", cb)
        end,
        prefetchChaptersAsync = function()
            return { cancel = function() end }
        end,
        putProgressAsync = default_source.putProgressAsync,
        syncProgressAsync = default_source.syncProgressAsync,
        syncNotesAsync = default_source.syncNotesAsync,
        syncStatsAsync = default_source.syncStatsAsync,
    }
    resolved_source = source
    end_dialog_identity = nil
    local plugin = mkPlugin("/cache/1.html")
    plugin.ui.status = { onEndOfBook = function() end }
    Session.onReaderReady(plugin)
    Assert.is_true(refreshed, "有目录也后台试拉新")
    Assert.len(Session.toc(), 3, "刷新失败仍保留旧目录")
    Assert.eq(Session.chapterTitle(), "一")
    plugin.ui.status.onEndOfBook(plugin.ui.status)
    Assert.eq(opened_idx, 2, "章末应切下一章")
    Assert.is_nil(end_dialog_identity, "未读完不弹本书已读完")
    Session.onCloseDocument(plugin)
    resolved_source = nil
end

-- 有目录且 refresh 成功：换成新目录。
do
    stored_toc.chapters = { { idx = 1, title = "旧一" }, { idx = 2, title = "旧二" } }
    toc_allow_refresh = true
    local source = {
        type = "chapter",
        isTocCurrent = function() return true end,
        refreshTocAsync = function(_, _, cb)
            cb({ { idx = 1, title = "新一" }, { idx = 2, title = "新二" }, { idx = 3, title = "新三" } })
            return { cancel = function() end }
        end,
        prefetchChaptersAsync = function()
            return { cancel = function() end }
        end,
        putProgressAsync = default_source.putProgressAsync,
        syncProgressAsync = default_source.syncProgressAsync,
        syncNotesAsync = default_source.syncNotesAsync,
        syncStatsAsync = default_source.syncStatsAsync,
    }
    resolved_source = source
    local plugin = mkPlugin("/cache/1.html")
    Session.onReaderReady(plugin)
    Assert.len(Session.toc(), 3)
    Assert.eq(Session.toc()[1].title, "新一")
    Session.onCloseDocument(plugin)
    resolved_source = nil
end

-- 没有 refreshTocAsync：有目录也走 loadTocAsync(..., force)，避免起点类源永久卡旧目录。
do
    stored_toc.chapters = { { idx = 1, title = "旧一" }, { idx = 2, title = "旧二" } }
    toc_allow_refresh = true
    local forced
    local source = {
        type = "chapter",
        isTocCurrent = function() return true end,
        loadTocAsync = function(_, _, cb, force)
            forced = force
            cb({ { idx = 1, title = "新一" }, { idx = 2, title = "新二" }, { idx = 3, title = "新三" } })
            return { cancel = function() end }
        end,
        prefetchChaptersAsync = function()
            return { cancel = function() end }
        end,
        putProgressAsync = default_source.putProgressAsync,
        syncProgressAsync = default_source.syncProgressAsync,
        syncNotesAsync = default_source.syncNotesAsync,
        syncStatsAsync = default_source.syncStatsAsync,
    }
    resolved_source = source
    local plugin = mkPlugin("/cache/1.html")
    Session.onReaderReady(plugin)
    Assert.is_true(forced, "无 refresh 时必须 force 跳过缓存")
    Assert.len(Session.toc(), 3)
    Assert.eq(Session.toc()[1].title, "新一")
    Session.onCloseDocument(plugin)
    resolved_source = nil
end

-- 节流：allowRefresh 为假时不打网。
do
    stored_toc.chapters = { { idx = 1, title = "一" } }
    toc_allow_refresh = false
    local refreshed = false
    local source = {
        type = "chapter",
        isTocCurrent = function() return true end,
        refreshTocAsync = function(_, _, cb)
            refreshed = true
            cb({ { idx = 1, title = "不该到这" } })
            return { cancel = function() end }
        end,
        prefetchChaptersAsync = function()
            return { cancel = function() end }
        end,
        putProgressAsync = default_source.putProgressAsync,
        syncProgressAsync = default_source.syncProgressAsync,
        syncNotesAsync = default_source.syncNotesAsync,
        syncStatsAsync = default_source.syncStatsAsync,
    }
    resolved_source = source
    local plugin = mkPlugin("/cache/1.html")
    Session.onReaderReady(plugin)
    Assert.is_false(refreshed)
    Assert.eq(Session.toc()[1].title, "一")
    Session.onCloseDocument(plugin)
    resolved_source = nil
    toc_allow_refresh = true
end

-- 中间章切章不刷目录；剩余 ≤5 章才再刷。
do
    local toc = {}
    for i = 1, 10 do toc[i] = { idx = i, title = "第" .. i } end
    stored_toc.chapters = toc
    toc_allow_refresh = true
    local refresh_count = 0
    local source = {
        type = "chapter",
        isTocCurrent = function() return true end,
        refreshTocAsync = function(_, _, cb)
            refresh_count = refresh_count + 1
            cb(toc)
            return { cancel = function() end }
        end,
        openBookAsync = function(_, _, opts, cb)
            return asyncChapter("/cache/" .. opts.chapter_idx .. ".html", cb)
        end,
        prefetchChaptersAsync = function()
            return { cancel = function() end }
        end,
        putProgressAsync = default_source.putProgressAsync,
        syncProgressAsync = default_source.syncProgressAsync,
        syncNotesAsync = default_source.syncNotesAsync,
        syncStatsAsync = default_source.syncStatsAsync,
    }
    resolved_source = source
    local plugin = mkPlugin("/cache/1.html")
    plugin.ui.handleEvent = function() end
    Session.onReaderReady(plugin)
    Assert.eq(refresh_count, 1, "开书刷一次")
    Assert.is_true(Session.gotoChapter(2))
    Stubs.flush()
    plugin.ui.document.file = "/cache/2.html"
    Session.onReaderReady(plugin)
    Stubs.flush()
    Assert.eq(refresh_count, 1, "中间章不刷")
    Assert.is_true(Session.gotoChapter(5))
    Stubs.flush()
    plugin.ui.document.file = "/cache/5.html"
    Session.onReaderReady(plugin)
    Stubs.flush()
    Assert.eq(refresh_count, 2, "剩余 5 章（10-5）再刷")
    Session.onCloseDocument(plugin)
    resolved_source = nil
end

-- 离线开书不消耗节流；联网补刷，失败后翻页重试，跨章回包更新当前快照。
do
    local toc = {}
    for i = 1, 10 do toc[i] = { idx = i, title = "第" .. i } end
    stored_toc.chapters = toc
    toc_allow_refresh = true
    local NetworkMgr = require("ui/network/manager")
    local old_connected = NetworkMgr.isConnected
    local connected = false
    NetworkMgr.isConnected = function() return connected end
    local refresh_count, callback = 0, nil
    resolved_source = {
        type = "chapter",
        refreshTocAsync = function(_self, _identity, done)
            refresh_count, callback = refresh_count + 1, done
            return { cancel = function() end }
        end,
        openBookAsync = function(_self, _identity, opts, done)
            return asyncChapter("/cache/" .. opts.chapter_idx .. ".html", done)
        end,
        putProgressAsync = default_source.putProgressAsync,
        syncProgressAsync = default_source.syncProgressAsync,
        syncNotesAsync = default_source.syncNotesAsync,
        syncStatsAsync = default_source.syncStatsAsync,
    }
    local plugin = mkPlugin("/cache/1.html")
    local checks_before = toc_refresh_checks
    Session.onReaderReady(plugin)
    Assert.eq(refresh_count, 0)
    Assert.eq(toc_refresh_checks, checks_before, "离线不记联网尝试")
    Assert.is_true(Session.current().chapter.open_refresh)
    connected = true
    Session.onNetworkConnected({ ui = {} })
    Assert.eq(refresh_count, 0, "文件管理器实例不触发阅读请求")
    Session.onNetworkConnected(plugin)
    Assert.eq(refresh_count, 1)
    Session.onPageUpdate(plugin)
    Session.onNetworkConnected(plugin)
    Assert.eq(refresh_count, 1, "在途请求不能被翻页或联网事件取消重启")
    callback(nil, "网络失败")
    Assert.is_nil(Session.current().chapter.toc_job)
    Assert.is_true(Session.current().chapter.open_refresh, "失败不丢重试意图")
    Assert.eq(Session.toc(), toc, "失败保留旧目录")
    toc_allow_refresh = false
    Session.onPageUpdate(plugin)
    Assert.eq(refresh_count, 1, "失败重试仍遵守节流")
    toc_allow_refresh = true
    Session.onPageUpdate(plugin)
    Assert.eq(refresh_count, 2, "节流结束后翻页补刷，不必等到末章")
    Assert.is_true(Session.gotoChapter(2))
    Stubs.flush()
    local next_plugin = mkPlugin("/cache/2.html")
    next_plugin.ui.handleEvent = function() end
    Session.onReaderReady(next_plugin)
    Stubs.flush()
    Assert.eq(refresh_count, 2, "跨章仍复用在途刷新")
    local refreshed = {}
    for i = 1, 11 do refreshed[i] = { idx = i, title = "新" .. i } end
    callback(refreshed)
    Assert.eq(Session.toc(), refreshed)
    Assert.is_nil(Session.current().chapter.open_refresh)
    Assert.is_nil(Session.current().chapter.toc_job)
    Assert.eq(calls.progress[#calls.progress][2], Session.current().identity,
        "回包通知当前章快照，不能继续用已关闭的上一章")
    Session.onPageUpdate(next_plugin)
    Session.onNetworkConnected(next_plugin)
    current_resume_plugin = next_plugin
    Session.onResume(next_plugin)
    current_resume_plugin = nil
    Assert.eq(refresh_count, 2, "成功后中间章不反复拉目录")
    Session.onCloseDocument(next_plugin)
    connected = false
    stored_toc.chapters, stale_toc.chapters = nil, nil
    plugin = mkPlugin("/cache/1.html")
    Session.onReaderReady(plugin)
    Stubs.flush()
    Assert.eq(refresh_count, 2, "离线且无目录也不发请求")
    Assert.eq(calls.progress[#calls.progress][1], "toc_ready")
    Assert.eq(calls.progress[#calls.progress][3], "网络不可用，请先连接 Wi-Fi",
        "无目录时必须解除进度恢复对目录的等待")
    Session.onCloseDocument(plugin)
    NetworkMgr.isConnected = old_connected
    resolved_source = nil
end

-- 留在旧目录末章，越过节流后翻到章末也会拉新，不需要重新开书。
do
    stored_toc.chapters = { { idx = 1, title = "旧末章" } }
    toc_allow_refresh = false
    local refresh_count, callback, opened_idx = 0, nil, nil
    resolved_source = {
        type = "chapter",
        refreshTocAsync = function(_self, _identity, done)
            refresh_count, callback = refresh_count + 1, done
            return { cancel = function() end }
        end,
        openBookAsync = function(_self, _identity, opts)
            opened_idx = opts.chapter_idx
            return { cancel = function() end }
        end,
        putProgressAsync = default_source.putProgressAsync,
        syncProgressAsync = default_source.syncProgressAsync,
        syncNotesAsync = default_source.syncNotesAsync,
        syncStatsAsync = default_source.syncStatsAsync,
    }
    local plugin = mkPlugin("/cache/1.html")
    plugin.ui.status = { onEndOfBook = function() end }
    Session.onReaderReady(plugin)
    plugin.ui.status:onEndOfBook()
    Assert.eq(refresh_count, 0, "末章也遵守节流")
    toc_allow_refresh = true
    plugin.ui.status:onEndOfBook()
    Assert.eq(refresh_count, 1, "末章越界不能直接跳过目录刷新")
    plugin.ui.status:onEndOfBook()
    Assert.eq(refresh_count, 1, "连翻末页共用在途请求")
    callback({ { idx = 1, title = "旧末章" }, { idx = 2, title = "新章" } })
    end_dialog_identity = nil
    plugin.ui.status:onEndOfBook()
    Assert.eq(opened_idx, 2, "刷新后可继续进入新章")
    Assert.is_nil(end_dialog_identity)
    Session.onCloseDocument(plugin)
    resolved_source = nil
end

-- 唤醒补刷，关书取消刷新，迟到回包不能复活已销毁的会话。
do
    local toc = { { idx = 1 } }
    stored_toc.chapters = toc
    toc_allow_refresh = false
    local callback, cancelled
    resolved_source = {
        type = "chapter",
        refreshTocAsync = function(_self, _identity, done)
            callback = done
            return { cancel = function() cancelled = true end }
        end,
        putProgressAsync = default_source.putProgressAsync,
        syncProgressAsync = default_source.syncProgressAsync,
        syncNotesAsync = default_source.syncNotesAsync,
        syncStatsAsync = default_source.syncStatsAsync,
    }
    local plugin = mkPlugin("/cache/1.html")
    Session.onReaderReady(plugin)
    Assert.is_nil(callback)
    toc_allow_refresh = true
    current_resume_plugin = plugin
    Session.onResume(plugin)
    current_resume_plugin = nil
    Assert.not_nil(callback, "唤醒补试末章刷新")
    local chapter = Session.current().chapter
    Session.onCloseDocument(plugin)
    Assert.is_true(cancelled)
    callback({ { idx = 1 }, { idx = 2 } })
    Assert.is_nil(Session.current())
    Assert.eq(chapter.toc, toc, "关书后回包不能再改会话目录")
    resolved_source = nil
end

-- 属主源已不在（第三方源插件被卸载）：已落盘的章节照常打开，不给源发事件、不崩。
do
    local Store = require("book.store")
    local original = Store.ensureIdentity
    Store.ensureIdentity = function(path)
        local id = original(path)
        id.source = nil
        return id
    end
    stored_toc.chapters = { { idx = 1 }, { idx = 2 } }
    local plugin = mkPlugin("/cache/1.html")
    Session.onReaderReady(plugin)
    Stubs.flush()
    Assert.not_nil(Session.current())
    Assert.is_nil(Session.current().identity.source)
    Assert.not_nil(Session.current().chapter)
    Session.onCloseDocument(plugin)
    Store.ensureIdentity = original
end

-- 库外文件：不建会话、不提示、不接管结束事件。
do
    local UIManager = require("ui/uimanager")
    local shown = 0
    local old_show = UIManager.show
    UIManager.show = function() shown = shown + 1 end
    local plugin = mkPlugin("/outside/unknown.epub")
    Session.onReaderReady(plugin)
    UIManager.show = old_show
    Assert.is_nil(Session.current())
    Assert.eq(shown, 0)
end

-- 库外顺手登记的幽灵书（deleted=1）：只记完成，交回原生，不吞事件。
do
    local original_calls = 0
    local plugin = mkPlugin("/x/book.epub")
    plugin.ui.status = {
        onEndOfBook = function()
            original_calls = original_calls + 1
        end,
    }
    book_fraction = 0.95
    end_dialog_identity = nil
    Session.onReaderReady(plugin)
    Session.current().identity.book.read_state = 2
    Session.current().identity.book.deleted = 1
    plugin.ui.status.onEndOfBook(plugin.ui.status)
    Assert.eq(calls.book[#calls.book][1], "complete")
    Assert.eq(original_calls, 1, "deleted=1 应交回原生")
    Assert.is_nil(end_dialog_identity, "幽灵书不弹月读结束页")
    book_fraction = 0.25
    Session.onCloseDocument(plugin)
end

-- 书架上的整书（identityFor 认得出且 deleted≠1）：完成兜底 + 月读结束页。
do
    local original_calls = 0
    local plugin = mkPlugin("/x/book.epub")
    plugin.ui.status = {
        onEndOfBook = function()
            original_calls = original_calls + 1
        end,
    }
    plugin.ui._book_end_of_book_handler = nil
    book_fraction = 0.95
    end_dialog_identity = nil
    Session.onReaderReady(plugin)
    Session.current().identity.book.read_state = 2
    Session.current().identity.book.deleted = 0
    Assert.is_true(plugin.ui.status.onEndOfBook(plugin.ui.status))
    Assert.eq(calls.book[#calls.book][1], "complete")
    Assert.eq(original_calls, 0, "书架整书不走原生结束框")
    Assert.eq(end_dialog_identity.stable_id, "b1")
    book_fraction = 0.25
    Session.onCloseDocument(plugin)
end

-- 按章阅读：拦截 KOReader 原生 EndOfBook 弹窗，改由会话切下一章。
do
    local end_dialog = 0
    local toc = { { idx = 1 }, { idx = 2 } }
    stored_toc.chapters = toc
    package.preload["apps/reader/readerui"] = function()
        return {
            instance = {
                switchDocument = function(_, path)
                    calls.switched_path = path
                end,
            },
        }
    end
    package.loaded["apps/reader/readerui"] = nil
    local source = {
        type = "chapter",
        openBookAsync = function(_, _, opts, cb)
            return asyncChapter("/cache/" .. opts.chapter_idx .. ".html", cb)
        end,
        prefetchChaptersAsync = function()
            return { cancel = function() end }
        end,
    }
    resolved_source = source
    local plugin = mkPlugin("/cache/1.html")
    plugin.ui.name = "ReaderUI"
    plugin.ui.status = {
        onEndOfBook = function()
            end_dialog = end_dialog + 1
        end,
    }
    Session.onReaderReady(plugin)
    Assert.is_true(plugin.ui._book_end_of_book_handler)
    Assert.is_true(plugin.ui.status.onEndOfBook(plugin.ui.status))
    Stubs.flush()
    Assert.eq(end_dialog, 0, "切章成功时不弹原生结束对话框")
    Assert.eq(calls.switched_path, "/cache/2.html")
    Session.onCloseDocument(plugin)
    resolved_source = nil
end

-- 月读按章最后一章：无下一章时弹月读结束页，仍吞原生框。
do
    stored_toc.chapters = { { idx = 1 }, { idx = 2 } }
    local source = {
        type = "chapter",
        openBookAsync = function() return { cancel = function() end } end,
        prefetchChaptersAsync = function() return { cancel = function() end } end,
    }
    resolved_source = source
    end_dialog_identity = nil
    local plugin = mkPlugin("/cache/2.html")
    plugin.ui.name = "ReaderUI"
    plugin.ui.status = { onEndOfBook = function() end }
    plugin.ui._book_end_of_book_handler = nil
    Session.onReaderReady(plugin)
    Assert.is_true(plugin.ui.status.onEndOfBook(plugin.ui.status))
    Assert.eq(end_dialog_identity.stable_id, "chapters")
    Session.onCloseDocument(plugin)
    resolved_source = nil
end

-- 章首边界：有按章会话才切章；会话清掉后即便 wrap 还在也不抢。
do
    local opened = 0
    stored_toc.chapters = { { idx = 1 }, { idx = 2 } }
    local source = {
        type = "chapter",
        openBookAsync = function(_, _, opts, cb)
            opened = opened + 1
            cb("/cache/" .. opts.chapter_idx .. ".html")
            return { cancel = function() end }
        end,
        prefetchChaptersAsync = function() return { cancel = function() end } end,
    }
    resolved_source = source
    package.preload["apps/reader/readerui"] = function()
        return { instance = { switchDocument = function() end } }
    end
    package.loaded["apps/reader/readerui"] = nil
    local plugin = mkPlugin("/cache/2.html")
    plugin.ui.name = "ReaderUI"
    plugin.ui.rolling = {
        ui = plugin.ui,
        current_page = 1,
        onGotoViewRel = function(self, diff)
            self.current_page = math.max(1, self.current_page + diff)
            return true
        end,
    }
    Session.onReaderReady(plugin)
    Assert.is_true(type(plugin.ui.rolling.onGotoViewRel) == "function")
    plugin.ui.rolling.current_page = 1
    plugin.ui.rolling:onGotoViewRel(-1)
    Stubs.flush()
    Assert.eq(opened, 1, "按章会话章首应切上一章")
    opened = 0
    Session.onCloseDocument(plugin)
    plugin.ui.rolling.current_page = 1
    plugin.ui.rolling:onGotoViewRel(-1)
    Stubs.flush()
    Assert.eq(opened, 0, "会话结束后章首不抢切章")
    resolved_source = nil
end

-- 已落盘章节文件冷打开时从数据库恢复目录和跨章导航。
do
    local source = {
        id = "moon",
        type = "chapter",
        openBookAsync = function()
            return { cancel = function() end }
        end,
    }
    resolved_source = source
    local plugin = mkPlugin("/other/3.html")
    Session.onReaderReady(plugin)
    Assert.not_nil(Session.current())
    Assert.len(Session.toc(), 10, "冷打开章节从 books.toc 恢复目录")
    Assert.is_true(Session.gotoChapter(2))
    Session.onCloseDocument(plugin)
    resolved_source = nil
end

-- 切到已经组装好的漫画章节，不经过 CBZ 检查或重切。
do
    local original_cbz, original_preload = package.loaded["source.cbz"], package.preload["source.cbz"]
    local original_reader = package.loaded["apps/reader/readerui"]
    package.loaded["source.cbz"] = nil
    package.preload["source.cbz"] = function() error("切章不得处理已有 CBZ") end
    local switched
    package.loaded["apps/reader/readerui"] = {
        instance = { switchDocument = function(_self, path) switched = path end },
    }
    resolved_source = {
        type = "chapter",
        openBookAsync = function(_self, _identity, opts, cb)
            Assert.eq(opts.chapter_idx, 2)
            return asyncChapter("/cache/2.cbz", cb)
        end,
        prefetchChaptersAsync = function() return { cancel = function() end } end,
    }
    stored_toc.chapters = { { idx = 1 }, { idx = 2 } }
    local plugin = mkPlugin("/cache/1.html")
    Session.onReaderReady(plugin)
    Assert.is_true(Session.gotoChapter(2))
    Stubs.flush()
    Assert.eq(switched, "/cache/2.cbz")
    Session.onCloseDocument(plugin)
    resolved_source = nil
    package.loaded["source.cbz"], package.preload["source.cbz"] = original_cbz, original_preload
    package.loaded["apps/reader/readerui"] = original_reader
end

-- 换源后继续读旧书：源跟身份走（identity.source），不碰 current（串书修复）
do
    local plugin, emitted = mkPlugin("/x/book.epub")
    Session.onReaderReady(plugin)
    local cur = Session.current()
    Assert.eq(cur.identity.source.id, "moon", "源必须来自身份解析")
    -- 拉进度收到属主源
    local pull = calls.progress[#calls.progress]
    Assert.eq(pull[1], "pull")
    Assert.eq(pull[2].source_id, "moon")
    Session.onCloseDocument(plugin)
    local sync_call = calls.progress[#calls.progress - 1]
    Assert.eq(sync_call[1], "sync")
    Assert.eq(sync_call[2].source_id, "moon", "保存当前书后再同步属主源")
end

-- remainingSeconds：全书比例 × 历史时长线性外推；无会话或数据不足返回 nil
do
    local plugin, _ = mkPlugin("/x/book.epub")
    Session.onReaderReady(plugin)
    Assert.eq(Session.remainingSeconds(), 18000)
    Session.onCloseDocument(plugin)
    Assert.is_nil(Session.remainingSeconds())
end
do
    local plugin, _ = mkPlugin("/other/plain.epub")
    Session.onReaderReady(plugin)
    Assert.is_nil(Session.remainingSeconds())
end
do
    resolved_source = default_source
    stored_toc.chapters = { { idx = 1 }, { idx = 2 } }
    local plugin, _ = mkPlugin("/cache/1.html")
    Session.onReaderReady(plugin)
    Assert.eq(Session.remainingSeconds(), 2000)
    Session.onCloseDocument(plugin)
end

-- 整书打开：下一拍用已打开的文档补本地封面（云端没封面的书靠它）；章节文件没有封面可取，不碰。
do
    resolved_source = default_source
    local Paths = require("utils.paths")
    Stubs.flush()
    cover_saves = {}
    local plugin = mkPlugin("/x/book.epub")
    Session.onReaderReady(plugin)
    Stubs.flush()
    Assert.len(cover_saves, 1)
    Assert.eq(cover_saves[1].doc, plugin.ui.document)
    Assert.eq(cover_saves[1].target, Paths.coverPath("b1", "moon"))
    Session.onCloseDocument(plugin)

    -- 下一拍前文档已换掉：放弃，不对着旧文档取图。
    cover_saves = {}
    plugin = mkPlugin("/x/book.epub")
    Session.onReaderReady(plugin)
    plugin.ui.document = { file = "/x/other.epub" }
    Stubs.flush()
    Assert.len(cover_saves, 0)
    plugin.ui.document = { file = "/x/book.epub", getPageCount = function() return 200 end }
    Session.onCloseDocument(plugin)

    cover_saves = {}
    stored_toc.chapters = { { idx = 1 }, { idx = 2 } }
    plugin = mkPlugin("/cache/1.html")
    Session.onReaderReady(plugin)
    Stubs.flush()
    Assert.len(cover_saves, 0)
    Session.onCloseDocument(plugin)
end

-- DocSettingsLoad：读 sidecar 前先写全书排版，再写状态栏偏好
Session.onDocSettingsLoad({}, { id = "doc" }, {})
Assert.eq(table.concat(injected, ","), "prefs:doc,comic:doc,bars:doc")

-- 按章文档把 sidecar / 文档属性改成书名，旧缓存 <title> 是章名也不影响认书
do
    local saved
    local doc_settings = {
        id = "chapter-title",
        readSetting = function(_, key) return key == "doc_props" and {} or nil end,
        saveSetting = function(_, key, value) if key == "doc_props" then saved = value end end,
    }
    local document = { file = "/other/3.html", doc_props = { title = "夏" } }
    Session.onDocSettingsLoad({}, doc_settings, document)
    Assert.eq(saved.title, "旧章书")
    Assert.eq(saved.display_title, "旧章书")
    Assert.eq(document.doc_props.title, "旧章书")
end

-- Restart 的关文档发生在 quit(85) 之前：进度落盘后要走插件 onExit，否则 .running 留着，下次启动误报崩溃
do
    local exited = false
    local plugin = { _restarting = true, onExit = function() exited = true end }
    Session.onCloseDocument(plugin)
    Assert.is_true(exited)
    Assert.is_nil(plugin._restarting)
    Session.onCloseDocument({ onExit = function() error("chapter close must not exit") end })
end

-- 清理：fake 经 package.preload 安装，runner 只清 package.loaded。
for _, name in ipairs({
    "book.store", "reader.session.stats", "reader.session.progress",
    "reader.session.note", "book.cover",
    "reader.page",
    "book.books_db",
    "utils.settings",
    "book.stats_db",
    "ui/widget/confirmbox",
    "ui/widget/infomessage",
    "reader.end_dialog",
    "apps/reader/readerui",
}) do
    package.preload[name] = nil
    package.loaded[name] = nil
end
package.loaded["reader.session"] = nil
