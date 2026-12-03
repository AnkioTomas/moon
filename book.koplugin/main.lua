--[[--
月读插件入口 — 事件接线板。

KOReader 会为 FileManager 和 Reader 各建一个插件实例；
关书后 FM 侧实例才是开桌面的宿主。

本文件只做接线：init 时挂 KOReader 外壳（菜单 / 手势 / 启动项在 menu.lua，开机自动开桌面在
Desktop.autoOpen），其余是生命周期转发：阅读会话 / 启用源推脏行 / features / 后台任务。
业务规则在 book/、reader/session、source/。

@module koplugin.book
--]]

--- KOReader 只把插件目录的 ?.lua 放进 package.path。目录模块（desktop/init.lua）
--- 要额外的 ?/init.lua。加载器在 dofile 返回后会重写 path，init 里再补一次。
---@param root string 插件根目录
local function allowInitModules(root)
    local entry = root .. "/?/init.lua"
    if not package.path:find(entry, 1, true) then
        package.path = package.path .. ";" .. entry
    end
end
local ROOT = debug.getinfo(1, "S").source:match("^@(.*)/")
allowInitModules(ROOT)
local INDEX = require("utils.modules").install(ROOT)

local WidgetContainer = require("ui/widget/container/widgetcontainer")
-- 版本门禁必须在其它业务模块加载之前：旧版 KOReader 缺 ffi/posix 等，顶层 require 就会抛错。
local KoVersion = require("ko_version")
if not KoVersion.supported() then return KoVersion.stub(WidgetContainer) end
local InstallCheck = require("install_check")
-- 目录名必须是 book.koplugin：PluginLoader 按目录名挂 ui.book，叫错会关书回桌面崩。
local WRONG_DIR = InstallCheck.dirName(ROOT)
if WRONG_DIR then return InstallCheck.wrongDir(WidgetContainer, WRONG_DIR) end
-- 缺文件时业务模块 require 会一路抛错，先拦住并提示重装。
local MISSING = InstallCheck.check(ROOT, INDEX)
if MISSING then return InstallCheck.stub(WidgetContainer, MISSING) end
local logger = require("utils.log")
-- 启动横幅只是诊断信息，失败不能拖垮插件加载。
local boot_ok, boot_err = pcall(logger.boot)
if not boot_ok then logger.warn("book boot banner failed", boot_err) end
local Wake = require("utils.wake")
local wake_ok, wake_err = pcall(Wake.boot)
if not wake_ok then logger.warn("book wake boot failed", wake_err) end
require("l10n")

-- feature 加载器：各 feature 在自己的 init 里往 utils.extension 的通用挂点登记；这里不点名任何 feature。
require("features").load()
-- 全局旋转记忆：登记 reader.doc_settings（模块只加载一次，勿放进 init —— FM/Reader 各建实例会重复挂）。
require("utils.rotation")
local SourceRegistry = require("source.registry")
local Desktop = require("desktop")
local Features = require("features")
local Guard = require("ui.guard")
local Perf = require("utils.perf")
local Menu = require("menu")
local Session = require("reader.session")
local Tasks = require("workers.tasks")

-- Kindle 的 UI 波形会把笔画黑白像素交给 DU。翻页动画不改，只在刷新进驱动前把灰阶留住。
Guard.call("kindle_waveform", require("ui.kindle_waveform").install)

--- Book 插件实例（FM / Reader 各一份）
---@class BookPlugin : WidgetContainer
---@field desktop BookDesktop|nil 当前全屏桌面实例
---@field path string 插件根目录
---@field ui table KOReader FileManager / ReaderUI
local BookPlugin = WidgetContainer:extend {
    name = "book",
}

--- 插件自己没接的事件交给 feature 的 events 表。
function BookPlugin:handleEvent(event)
    return WidgetContainer.handleEvent(self, event) or Features.handleEvent(event, self)
end
BookPlugin.handleEvent = Guard.wrap("handleEvent", BookPlugin.handleEvent)

-- ── 插件生命周期 ─────────────────

--- 有网时让有脏行的源推脏行：混合模式是全部启用源，否则只有当前源；没脏行的源不建实例，加载失败的源跳过。
local PUSH_STAGGER_SECONDS = 4

local function pushDirty()
    if not require("ui/network/manager"):isConnected() then return end
    local SourceBase = require("source.base")
    local slot = 0
    for _idx, meta in ipairs(SourceRegistry.syncScope()) do
        local source = SourceBase.hasDirty(meta.id) and SourceRegistry.resolve(meta.id)
        if source and source:configured() then
            -- 多个源同时起请求会压垮低内存设备：第一个立刻推，其余每个错开几秒
            if slot == 0 then
                source:pushDirty()
            else
                require("ui/uimanager"):scheduleIn(slot * PUSH_STAGGER_SECONDS, function() Guard.call("source.pushDirty", source.pushDirty, source) end)
            end
            slot = slot + 1
        end
    end
    require("moon_sync").kick()
end

--- KOReader 的 Restart 最终是 quit(85)，不广播 Exit。阅读器侧先记下实例，
--- CloseDocument 落盘后再 onExit；直接 restartKOReader（没走 Restart 事件）由这里兜住。
local restart_plugin
local restart_hooked = false

local function hookRestart()
    if restart_hooked then return end
    local UIManager = require("ui/uimanager")
    local orig = UIManager.restartKOReader
    if type(orig) ~= "function" then return end
    restart_hooked = true
    function UIManager:restartKOReader()
        local plugin = restart_plugin
        restart_plugin = nil
        if not require("ui.exit_windows").exiting then
            if not (plugin and plugin.onExit) then
                local loader = package.loaded.pluginloader
                local loaded = loader and loader.loaded_plugins
                plugin = loaded and loaded.book
            end
            if plugin and plugin.onExit then plugin:onExit() end
        end
        return orig(self)
    end
end

--- 插件初始化：挂接 KOReader 宿主（菜单 / 开机打开等）与各增强模块。
--- KOReader 的 pcall 只会静默跳过插件，经 guard 才能弹错误页让用户反馈。
---@param self BookPlugin
local function init(self)
    allowInitModules(self.path)
    require("utils.event").init(require("features").listeners("events"))
    Guard.call("source.legacy_ext", require("source.legacy_ext").run)
    logger.info("book plugin init", self.ui.document and "reader" or "filemanager")
    Guard.call("mem.cre", require("utils.mem").limitCreCache)
    Guard.call("mem.rss", require("utils.mem").guardDeviceStatus, self.ui and self.ui.devicestatus)
    hookRestart()
    Desktop.startInDataDir(self)
    local started_at = Perf.now()
    require("ui.fonts").onCreate(self.ui)
    Perf.slow("init fonts", started_at)
    Menu.onCreate(self)
    require("desktop.reader_exit").install()
    require("source.auth").onExpired(function(id, msg) require("desktop.sync").promptLogin(self, id, msg) end)
    Perf.slow("init menu", started_at)
    Guard.call("sources.pushDirty", pushDirty)
    Features.emit("onCreate", self)
    Perf.slow("init total", started_at)
end
BookPlugin.init = Guard.wrap("init", init)

--- 休眠前：结清阅读状态，生成锁屏图，停远程服务，暂停后台任务，按设置关 Wi-Fi；桌面在窗口栈上时自行收 Suspend。
function BookPlugin:onSuspend()
    logger.info("book lifecycle suspend")
    Wake.suspend()
    Wake.timed("tasks.onSuspend", Guard.call, "tasks.onSuspend", Tasks.onSuspend)
    Wake.timed("session.onSuspend", Guard.call, "session.onSuspend", Session.onSuspend, self)
    Wake.timed("hooks.onSuspend", Features.emit, "onSuspend", self)
    Wake.timed("wifi.onSuspend", Guard.call, "wifi.onSuspend", require("http.wifi").onSuspend)
    logger.info("book lifecycle suspend done")
    logger.flush()
end

--- 唤醒：恢复阅读统计、后台服务与后台任务；桌面在窗口栈上时自行收 Resume。
function BookPlugin:onResume()
    logger.info("book lifecycle resume")
    Wake.resume()
    Wake.timed("tasks.onResume", Guard.call, "tasks.onResume", Tasks.onResume)
    Wake.timed("session.onResume", Guard.call, "session.onResume", Session.onResume, self)
    -- 推脏行要查网络、走远程请求，放到锁屏关闭之后，不阻塞唤醒。
    require("ui/uimanager"):scheduleIn(Wake.GRACE, function() Guard.call("sources.pushDirty", pushDirty) end)
    Wake.timed("hooks.onResume", Features.emit, "onResume", self)
end

--- 网络恢复：续跑后台任务、源推脏、阅读目录补刷与 feature 刷新；桌面若在等半联网重试则立刻再同步。
function BookPlugin:onNetworkConnected()
    logger.info("book lifecycle network_connected")
    Guard.call("tasks.onNetworkConnected", Tasks.onNetworkConnected)
    Guard.call("sources.pushDirty", pushDirty)
    Guard.call("session.onNetworkConnected", Session.onNetworkConnected, self)
    Features.emit("onNetworkConnected", self)
    if self.desktop then
        Guard.call("desktop.sync.onNetworkConnected", require("desktop.sync").onNetworkConnected, self.desktop)
    end
end

--- 转屏：记下全局方向（桌面 / 阅读共用），下次进桌面或开书接着用。
BookPlugin.onSetRotationMode = Guard.wrap("onSetRotationMode", function(_self, mode)
    require("utils.rotation").remember(mode)
end)

--- 转屏后尺寸变化：KOReader 的 IterateRotation 等只把 SetDimensions 送给 FileManager / ReaderUI，
--- 桌面和弹窗是独立窗口收不到，这里转给窗口栈上要重排的窗口。
BookPlugin.onSetDimensions = Guard.wrap("onSetDimensions", function()
    for _idx, win in ipairs(require("ui/uimanager")._window_stack) do
        local widget = win.widget
        if widget.relayout or widget.name == "book_desktop" then widget:onScreenResize() end
    end
end)

--- 重启：文件管理器侧 exitOrRestart 已经同步 quit(85)，事件才到这里，进程还没退。
--- 阅读器侧先排下一拍 onClose，这里只记账，关文档时再收尾。
function BookPlugin:onRestart()
    if self.ui and self.ui.document then
        self._restarting = true
        restart_plugin = self
        return
    end
    self:onExit()
end

--- 退出：停更新任务、远程服务；桌面在窗口栈上时自行收 Exit（销毁并关窗），这里再兜底清残留。
--- quit(85) 的路径会再进一次，第二次只补删 .running。
function BookPlugin:onExit()
    local windows = require("ui.exit_windows")
    if windows.exiting then
        Wake.exit()
        return
    end
    logger.info("book plugin exit")
    windows.exiting = true
    Guard.call("page_diag.uninstall", require("reader.page_diag").uninstall)
    Features.emit("onExit", self)
    Guard.call("exit.closeWindows", require("ui.exit_windows").close)
    logger.info("book plugin exit done")
    logger.flush()
    Wake.exit()
end

-- ── 宿主入口：打开月读 ─────────────────

--- FM 显示时同步接管（避免 FileManager 先闪一帧）
BookPlugin.onShow = Guard.wrap("onShow", Desktop.autoOpen)

--- Dispatcher / 手势：打开月读
---@return boolean 已处理
function BookPlugin:onBookOpenShelf()
    Guard.call("openShelf", Desktop.open, self)
    return true
end

BookPlugin.addToMainMenu = Guard.wrap("addToMainMenu", Menu.addToMainMenu)

-- ── 阅读会话 ─────────────────
-- KOReader 阅读事件只送到插件实例；会话入口与事件同名同参（首参即插件），经 guard 直接挂上。
-- 按一本书从打开到关闭的顺序排列。
for _idx, name in ipairs({
    "onDocSettingsLoad",
    "onReaderReady",
    "onPageUpdate",
    "onPosUpdate",
    "onAnnotationsModified",
    "onCloseDocument",
}) do
    BookPlugin[name] = Guard.wrap(name, Session[name] --[[@as function]])
end

return BookPlugin
