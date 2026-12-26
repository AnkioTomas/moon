--[[--
锁屏组合图生命周期：生成、接管和宿主事件。

KOReader 先 Screensaver:setup/show 再广播 Suspend。电源键路径上默认不同步合成（低端 Kindle 会卡数秒）：
缓存命中或已有旧 compose.png 只接管路径，重建留给唤醒 / 桌面回到前台 / 设置变更 / 联网后的异步刷新。
例外：主体标了 `realtime`（内容随阅读状态变，如阅读小票）或从未生成过时，锁屏那一刻同步生成。

@module koplugin.book.features.lockscreen
--]]

local lfs = require("libs/libkoreader-lfs")
local Compose = require("features.lockscreen.compose")
local Cycle = require("features.lockscreen.cycle")
local Settings = require("features.lockscreen.settings")
local MoonSettings = require("utils.settings")
local Perf = require("utils.perf")
local logger = require("utils.log")

local M = {}
local job
local job_revision
local activated_hooked
--- 生成并接管锁屏图；非强制刷新不打断配置仍有效的在飞生成，缓存命中直接复用。
--- 在飞任务的配置已过期时它的结果注定被丢弃，必须让位给新请求，否则无人重跑。
---@param cb fun(ok: boolean, err: any)|nil
---@param force boolean|nil
---@param reason string|nil
function M.refresh(cb, force, reason)
    reason = reason or "request"
    if not Settings.isCompose() then
        logger.dbg("book.lockscreen refresh skipped", reason, "mode_disabled")
        return
    end
    if job and not force and job_revision == Settings.revision() then
        logger.dbg("book.lockscreen refresh skipped", reason, "already_running")
        return
    end
    local plan = Compose.plan()
    if Compose.cacheValid(plan, force) then
        Settings.applyCover(plan.output_path, MoonSettings.get("features.lockscreen").lock_screen_transparent)
        logger.dbg("book.lockscreen refresh skipped", reason, "cache_hit",
            plan.asset.id, plan.component.id, plan.output_path)
        if cb then cb(true) end
        return
    end

    if job and job.cancel then
        logger.dbg("book.lockscreen refresh cancel", reason, "superseded")
        job.cancel()
    end
    job = nil
    local started_at = Perf.now()
    logger.warn("book.lockscreen refresh start", reason,
        "force", force == true, "background", plan.asset.id,
        "component", plan.component.id, "position", plan.position,
        plan.wide and "wide" or "narrow")
    local generation = Settings.revision()
    local build
    build = Compose.build(plan, function(ok, err, transparent)
        if job == build then job = nil end
        if not Settings.isCompose() or generation ~= Settings.revision() then
            logger.dbg("book.lockscreen refresh discarded", reason,
                Perf.elapsedMs(started_at), "ms", "settings_changed")
            return
        end
        if not ok then
            logger.warn("book.lockscreen refresh failed", reason,
                Perf.elapsedMs(started_at), "ms", err)
            if cb then cb(false, err) end
            return
        end
        local c = MoonSettings.get("features.lockscreen")
        c.lock_screen_day = Compose.dayKey(plan)
        c.lock_screen_transparent = transparent or nil
        MoonSettings.save("features.lockscreen")
        Settings.applyCover(plan.output_path, transparent)
        logger.dbg("book.lockscreen refresh done", reason,
            Perf.elapsedMs(started_at), "ms", plan.output_path)
        if cb then cb(true) end
    end)
    job, job_revision = build, generation
end

--- 是否有生成任务在飞；设置页预览据此区分「生成中」和「未生成」。
---@return boolean
function M.running()
    return job ~= nil
end

--- 休眠前接管路径。命中缓存用新键；实时主体（阅读小票等）和从未生成过的锁屏在这一刻同步生成，
--- 背景没就绪（要等下载）时退回旧图；连旧图都没有：撤下半接管，还原用户原 screensaver，
--- 避免 document_cover 指向空文件冻住阅读页。其余主体 miss 时旧图顶上，重建留给唤醒后的异步刷新。
local function prepareSuspend()
    if not Settings.isCompose() then
        logger.dbg("book.lockscreen suspend skipped", "mode_disabled")
        return
    end
    local plan = Compose.plan()
    local c = MoonSettings.get("features.lockscreen")
    if Compose.cacheValid(plan) then
        Settings.applyCover(plan.output_path, c.lock_screen_transparent)
        logger.dbg("book.lockscreen suspend", "cache_hit", plan.output_path)
        return
    end
    local has_cover = (lfs.attributes(plan.output_path, "size") or 0) > 0
    if plan.component.realtime or not has_cover then
        local started_at = Perf.now()
        local ok, transparent = Compose.buildNow(plan)
        if ok then
            c.lock_screen_day = Compose.dayKey(plan)
            c.lock_screen_transparent = transparent or nil
            MoonSettings.save("features.lockscreen")
            Settings.applyCover(plan.output_path, transparent)
            logger.dbg("book.lockscreen suspend", "built_now", Perf.elapsedMs(started_at), "ms")
            return
        end
        has_cover = (lfs.attributes(plan.output_path, "size") or 0) > 0
    end
    if has_cover then
        Settings.applyCover(plan.output_path, c.lock_screen_transparent)
        logger.dbg("book.lockscreen suspend", "stale_cover", plan.output_path)
        return
    end
    Settings.clearCover()
    logger.dbg("book.lockscreen suspend", "no_cover")
end

--- Screensaver:setup 读 screensaver_document_cover 之前只做路径接管。
--- 带 event 的调用是关机 / 重启画面，不是锁屏。
local function hookScreensaver()
    local Screensaver = require("ui/screensaver")
    if Screensaver._book_lockscreen_hooked then return end
    Screensaver._book_lockscreen_hooked = true
    local native_setup = Screensaver.setup
    Screensaver.setup = function(self, event, ...)
        if event == nil then
            require("ui.guard").call("lockscreen.suspend", prepareSuspend)
        end
        local result = native_setup(self, event, ...)
        if event == nil then
            logger.warn("book.lockscreen setup", "type", tostring(self.screensaver_type),
                "image", tostring(self.image_file), "ui", self.ui ~= nil)
        end
        return result
    end
    local native_show = Screensaver.show
    Screensaver.show = function(self, ...)
        local result = native_show(self, ...)
        logger.warn("book.lockscreen show", "type", tostring(self.screensaver_type),
            "widget", self.screensaver_widget ~= nil)
        return result
    end
end

--- 缓存失效时异步重建（唤醒 / 桌面回到前台 / 联网）。不进电源键路径。
local function refreshIfStale(reason)
    if Settings.isCompose() then M.refresh(nil, false, reason) end
end

local function hookDesktopActivated()
    if activated_hooked then return end
    activated_hooked = true
    require("utils.extension").add("desktop.activated", function(_desktop)
        -- 下一拍再刷：激活路径上同步合成会卡住顶栏 / 首页组件入场。
        require("ui/uimanager"):nextTick(function()
            require("ui.guard").call("lockscreen.activated", refreshIfStale, "desktop_activated")
        end)
    end)
end

--- 插件启动：下一拍再查缓存（算键要查好几次库），失效就撤下旧图，在线背景未就绪才下载合成。
--- 这之前就锁屏也没关系：电源键路径自己会再验一次缓存。
--- 本地背景的重建留给唤醒 / desktop.activated，不进电源键、也不在开书路径卡主线程。
function M.onCreate()
    hookScreensaver()
    hookDesktopActivated()
    Settings.migrate()
    if not Settings.isCompose() then
        logger.dbg("book.lockscreen onCreate skipped", "mode_disabled")
        return
    end
    require("ui/uimanager"):nextTick(require("ui.guard").wrap("lockscreen.create", function()
        local plan = Compose.plan()
        if Compose.cacheValid(plan) then return end
        Settings.clearCover()
        if require("features.lockscreen.background").isFresh(plan.asset) then return end
        M.refresh(nil, false, "onCreate")
    end))
end

--- 唤醒：锁屏次数 +1（文字海报 / 文件夹 / 未就绪内容按次换图）；下一拍异步刷失效缓存。
--- 阅读页锁醒不回桌面也能换图；电源键路径仍禁止同步合成。
function M.onResume()
    Cycle.lock_cycles = Cycle.lock_cycles + 1
    require("ui/uimanager"):nextTick(function()
        require("ui.guard").call("lockscreen.resume", refreshIfStale, "resume")
    end)
end

--- 网络恢复：必应 / 摸鱼日报 / 一言可能刚就绪；内容没变就是缓存命中。
function M.onNetworkConnected()
    M.refresh(nil, false, "network_connected")
end

require("features.lockscreen.side_page")

return M
