--[[--
设置页编排：根页是搜索行、设备分组，然后是分组目录。点分组进叠层列该组条目；再点才是具体设置页。

条目多的组（书库 / 阅读 / 系统 / 维护）在组页里按分类分节平铺，不另开一层目录（总深度最多三层：根 → 组 → 设置页）。
分类只影响展示，不改 group / 配置键；表见 GROUP_FOLDERS。
根页与各页面由「条目」按层级（分组 → 页面 → 分节）合并而成，规则见 tree.lua。
本文件只声明核心条目；feature 的条目在各自的 setting.lua，扫描得到。各设置项实现位于 desktop/pages/setting/。

@module koplugin.book.desktop.pages.setting
--]]

local Sections = require("ui.themes.widgets.sections")
local Theme = require("ui.themes")
local Row = require("ui.themes.widgets.row")
local Fonts = require("ui.fonts")
local SourceRegistry = require("source.registry")
local Overlay = require("desktop.pages.setting.overlay")
local Input = require("ui.input")
local _ = require("gettext")
local T = require("ffi/util").template

local Tree = require("desktop.pages.setting.tree")
local Source = require("desktop.pages.setting.source")
local Display = require("desktop.pages.setting.display")
local LibrarySettings = require("desktop.pages.setting.library")
local DesktopSettings = require("desktop.pages.setting.desktop")
local TopbarSettings = require("desktop.pages.setting.topbar")
local InsightSettings = require("desktop.pages.setting.insight")
local HomeSettings = require("desktop.pages.setting.home")
local Language = require("desktop.pages.setting.language")
local Maintenance = require("desktop.pages.setting.maintenance")
local AISettings = require("desktop.pages.setting.ai")
local DeviceSettings = require("desktop.pages.setting.device")
local ReaderSettings = require("desktop.pages.setting.reader")
local HttpSetting = require("http.proxy.setting")

---@class BookSettings
---@field desktop BookDesktop
---@field page integer
---@field source BookSettingsSource 顶栏点源名经此换源
local Settings = {}
Settings.__index = Settings

---@param opts { desktop: BookDesktop }
---@return BookSettings
function Settings:new(opts)
    return setmetatable({ desktop = opts.desktop, page = 1, source = Source }, self)
end

--- 登录 / 改连接的 reload 正在同步广播。这时不能把账号页拆掉。
---@return boolean
local function reloading()
    return type(SourceRegistry.reloadLanding) == "function" and SourceRegistry.reloadLanding()
end

--- 由 Tab 切换恢复时关掉叠层；系统唤醒时保留。登录重载留在当前账号页。
---@param changed boolean|nil TAB 点击时传 boolean；桌面唤醒时不重置
function Settings:activate(changed)
    if changed == nil or reloading() then return end
    self:reset()
end

function Settings:destroy()
end

--- 回到设置根页并关闭功能叠层。
function Settings:reset()
    self.page = 1
    Overlay.closeAll(self.desktop)
end

--- 换活跃源后关掉叠层，避免停在过期的来源页。登录 / 改连接只刷新当前账号页。
---@param event string 父组件转发的事件名称或事件对象
function Settings:onEvent(event, payload)
    if event == "source_changed" then
        if reloading() then
            local overlay = self.desktop.settings_overlay
            if overlay and overlay.updateView then overlay:updateView() end
            return
        end
        self:reset()
    elseif event == "swipe" and (payload.direction == "west" or payload.direction == "east") then
        self.page = Input.page(self.page + (payload.direction == "west" and 1 or -1), self.pages or 1)
        self.desktop:updateView()
    end
end

---@return string, string
local function activeSource()
    local active_id = SourceRegistry.activeId()
    local active_name = active_id
    for _idx, meta in ipairs(SourceRegistry.list()) do
        if meta.id == active_id then active_name = meta.name or meta.id break end
    end
    return active_id, Source.displayName(active_name)
end

--- 核心条目：根页分组里的行、核心页面与它们自带 / 追加的分节（格式见 tree.lua）。
---@param desktop BookDesktop
---@return BookSettingEntry[]
local function coreEntries(desktop)
    local plugin = desktop.plugin
    local network = HttpSetting.entry(desktop)
    network.group, network.order = "system", 10
    local entries = {
        {
            group = "library", order = 1, id = "moon_sync", icon = "cloud_sync",
            title = _("月读同步（WebDAV）"),
            subtitle = _("同步本地书、账号、书籍设置、订阅，以及书源自己不同步的阅读数据"),
            page = {
                title = _("月读同步（WebDAV）"),
                sections = function() return require("moon_sync.page").sections(desktop) end,
            },
        },
        {
            group = "library", order = 5, id = "enabled_sources",
            row = function(iw)
                local n = #SourceRegistry.listEnabled()
                return Row.widget({
                    width = iw, kind = "nav", icon = "checklist", title = _("启用的书源"),
                    subtitle = _("选择在书库与账号里出现哪些书源"),
                    status = T(_("%1 个"), n), status_on = true,
                    callback = function() Source.pickEnabled(desktop) end,
                })
            end,
        },
        {
            group = "library", order = 10, id = "active_source",
            row = function(iw)
                return Row.widget({
                    width = iw, kind = "nav", icon = "source", title = _("当前书库"),
                    subtitle = _("切换当前书源或混合模式"), status = select(2, activeSource()), status_on = true,
                    callback = function() Source:pickActive() end,
                })
            end,
        },
        {
            group = "library", order = 20, id = "source_config", icon = "tune", title = _("账号"),
            subtitle = _("本地书籍与书源账号"),
            page = {
                title = _("账号"),
                docs = "/manual/library/sources",
                sections = function() return Source:configSections{ desktop = desktop, plugin = plugin } end,
            },
        },
        {
            group = "library", order = 30, id = "source_cleanup",
            row = function(iw)
                return Row.widget({
                    width = iw, kind = "nav", icon = "delete_sweep", title = _("数据清理"),
                    subtitle = _("选择书源，清理本机书籍或阅读记录"),
                    callback = function() require("source.cleanup").pick(desktop) end,
                })
            end,
        },
        {
            group = "library", order = 80, id = "store_zlib",
            row = function(iw) return Source.storeShortcut(desktop, plugin, "zlib")(iw) end,
        },
        {
            group = "library", order = 81, id = "store_opds",
            row = function(iw) return Source.storeShortcut(desktop, plugin, "opds")(iw) end,
        },
        {
            group = "appearance", order = 10, id = "appearance", icon = "palette", title = _("主题与字体"),
            subtitle = _("界面风格、字体、缩放"),
            status = string.format("%d%%", Theme.scale()), status_on = true,
            page = {
                title = _("主题与字体"),
                docs = "/manual/appearance/theme",
                sections = function()
                    return Display:appearanceSections{
                        desktop = desktop, font_name = Fonts.currentName(), scale = Theme.scale(),
                    }
                end,
            },
        },
        {
            group = "appearance", order = 30, id = "display", icon = "display_settings", title = _("屏幕"),
            subtitle = _("屏幕刷新、夜间、亮度"),
            page = {
                title = _("屏幕"),
                docs = "/manual/appearance/nightmode",
                sections = function()
                    local rows = Display:screenRows{ desktop = desktop }
                    return #rows > 0 and {{ title = _("屏幕"), rows = rows }} or {}
                end,
            },
        },
        {
            group = "system", order = 5, id = "startup", icon = "keyboard", title = _("启动与按键"),
            subtitle = _("启动进入月读、翻页键"),
            page = {
                title = _("启动与按键"),
                docs = "/manual/system/local/startup",
                sections = function()
                    return {
                        { title = _("启动与按键"), rows = DesktopSettings:rows(desktop, require("menu").openOnStart()) },
                        { title = _("分页与弹窗"), rows = DesktopSettings:inputRows(desktop) },
                    }
                end,
            },
        },
        {
            group = "desktop", order = 10, id = "tabbar_labels",
            row = DesktopSettings:tabbarLabelsRow(desktop),
        },
        {
            group = "desktop", order = 20, id = "topbar", icon = "toolbar", title = _("桌面顶栏"),
            subtitle = _("时钟、电量等状态项"),
            page = {
                title = _("桌面顶栏"),
                docs = "/manual/desktop/bar",
                preview = function(width) return TopbarSettings.preview(width) end,
                sections = function() return {{ title = _("顶栏"), rows = TopbarSettings:rows(desktop) }} end,
            },
        },
        -- 页面：底栏四个内容页的设置，一律三级叠层（图书馆 / 订阅 / 书城 / 统计）。
        {
            group = "desktop", order = 39, id = "home", icon = "home", title = _("首页"),
            subtitle = _("显示首页、组件并排组合"),
            page = {
                title = _("首页"),
                docs = "/manual/desktop/pages",
                sections = function() return HomeSettings:sections(desktop) end,
            },
        },
        {
            group = "desktop", order = 40, id = "library", icon = "local_library", title = _("图书馆"),
            subtitle = _("书架布局、封面与点击行为"),
            page = {
                title = _("图书馆"),
                docs = "/manual/desktop/pages/shelf",
                sections = function() return LibrarySettings:sections(desktop) end,
            },
        },
        {
            group = "desktop", order = 42, id = "store", icon = "storefront", title = _("书城"),
            subtitle = _("底栏书城与 Z站、OPDS"),
            page = {
                title = _("书城"),
                docs = "/manual/desktop/pages",
                sections = function() return Source:storeSections{ desktop = desktop, plugin = plugin } end,
            },
        },
        {
            group = "desktop", order = 43, id = "insight", icon = "monitoring", title = _("统计"),
            subtitle = _("阅读目标，以及显示哪些页面与数据"),
            page = {
                title = _("统计"),
                docs = "/manual/desktop/pages/insight",
                sections = function() return InsightSettings:sections(desktop) end,
            },
        },
        {
            group = "reader", order = 10, id = "reader_behavior", icon = "touch_app", title = _("阅读行为"),
            subtitle = _("脚注与阅读行为"),
            page = {
                title = _("阅读行为"),
                docs = "/manual/reader/ui/behavior",
                sections = function() return ReaderSettings:sections(desktop) end,
            },
        },
        {
            group = "reader", order = 50, id = "lookup", icon = "format_ink_highlighter", title = _("查词"),
            subtitle = _("选区与划词"),
            page = { title = _("查词"), docs = "/manual/reader/lookup/lookup" },
        },
        { parent = "lookup", order = 10, sections = function() return ReaderSettings:lookupSections(desktop) end },
        {
            group = "reader", order = 60, id = "popup_menu", icon = "touch_long", title = _("划词菜单"),
            subtitle = _("按钮开关、顺序与来源"),
            page = {
                title = _("划词菜单"),
                docs = "/manual/reader/lookup/lookup",
                sections = function() return {{ title = _("按钮"), rows = ReaderSettings:popupRows(desktop) }} end,
            },
        },
        { group = "appearance", order = 40, id = "language", row = Language:row() },
        {
            group = "device", order = 20, id = "my_device", icon = "devices", title = _("我的设备"),
            subtitle = _("型号、版本、更新与加群"),
            page = {
                title = _("我的设备"),
                docs = "/manual/device/my-device",
                sections = function() return DeviceSettings.infoSections(desktop) end,
            },
        },
        network,
    }
    -- 智能是 AI 阅读助手的入口。助手停用后不挂页，阅读里也不留跳转。
    if AISettings.assistantOn() then
        entries[#entries + 1] = {
            group = "ai", order = 30, id = "ai", icon = "psychology", title = _("智能"),
            page = {
                title = _("智能"),
                docs = "/manual/reader/smart/ai",
                sections = function() return {{ title = _("AI"), rows = AISettings:rows(desktop) }} end,
            },
        }
        entries[#entries + 1] = {
            -- 阅读分组里只留跳转，返回仍回到阅读。
            group = "reader", order = 55, id = "ai_link",
            row = function(iw)
                return Row.widget({
                    width = iw, kind = "nav", icon = "psychology",
                    title = _("智能"),
                    callback = function()
                        for _idx, group in ipairs(Settings.groups(desktop)) do
                            local entry = group.id == "ai" and group.entries[1]
                            if entry and entry.page then Overlay.push(desktop, entry.page) return end
                        end
                    end,
                })
            end,
        }
    end
    entries[#entries + 1] = { group = "maintenance", order = 80, id = "refresh_diagnostics", row = Maintenance:refreshDiagRow(desktop) }
    entries[#entries + 1] = { group = "maintenance", order = 90, id = "close_desktop", row = Maintenance:closeRow(desktop) }
    return entries
end

--- 条目导航行。push=true 时叠在当前叠层上（组内进子页，返回回到组）。
---@param desktop BookDesktop
---@param entry BookSettingNode
---@param push boolean|nil
---@return fun(iw: number): table
local function navRow(desktop, entry, push)
    return function(iw)
        return Row.widget({
            width = iw,
            kind = "nav",
            icon = entry.icon,
            title = entry.title,
            subtitle = entry.subtitle,
            status = entry.status,
            status_on = entry.status_on,
            callback = function()
                if push then Overlay.push(desktop, entry.page) else Overlay.open(desktop, entry.page) end
            end,
        })
    end
end

--- 组内条目行：导航用 push，直接行原样。
---@param desktop BookDesktop
---@param entries BookSettingNode[]
---@return (fun(iw: number): table)[]
local function entryRows(desktop, entries)
    local rows = {}
    for _idx, entry in ipairs(entries) do
        rows[#rows + 1] = entry.row or navRow(desktop, entry, true)
    end
    return rows
end

--- 条目 id 是否命中前缀表（精确相等，或 `前缀:` 开头，如 feature:xray:1）。
---@param key string
---@param prefixes string[]
---@return boolean
local function idMatch(key, prefixes)
    for _idx, prefix in ipairs(prefixes) do
        if key == prefix or key:sub(1, #prefix + 1) == prefix .. ":" then return true end
    end
    return false
end

--- 大组才拆分类（只影响展示，不改 group / 配置键）。未点名的落入 default=true 的那一类。
--- match 写条目 id：核心裸 id；feature 页面是 feature:<name>:<id>；feature 直接行是自己写的 id。
local GROUP_FOLDERS = {
    library = {
        {
            -- 选源、切库、登录。没点名的新条目也归这里。
            id = "sources", title = _("书源"), default = true,
            match = { "enabled_sources", "active_source", "source_config" },
        },
        {
            id = "sync", title = _("同步与清理"),
            match = { "moon_sync", "source_cleanup" },
        },
        {
            id = "store", title = _("书城"),
            match = { "store_zlib", "store_opds" },
        },
    },
    desktop = {
        {
            id = "bar", icon = "web_asset", title = _("顶栏与底栏"),
            subtitle = _("顶栏项、底栏名称与拓展"), default = true,
            match = { "topbar", "tabbar_labels", "feature:extensions" },
        },
        {
            id = "pages", icon = "dashboard", title = _("页面"),
            subtitle = _("首页、图书馆、订阅、书城、统计"),
            -- 订阅是 feature:subscribe:main；其余核心裸 id。
            match = { "home", "library", "feature:subscribe", "store", "insight" },
        },
        {
            id = "actions", icon = "dashboard_customize", title = _("快捷面板"),
            subtitle = _("桌面快捷开关"),
            match = { "feature:panel" },
        },
    },
    reader = {
        {
            id = "ui", icon = "touch_app", title = _("阅读界面"),
            subtitle = _("行为、栏、侧栏、翻页、快捷面板与段评"), default = true,
            -- 段评是页内标记，跟栏/侧栏一类；未列在其它类的（字体映射、翻页动画等）也归这里。
        },
        {
            id = "lookup", icon = "format_ink_highlighter", title = _("划词与词典"),
            subtitle = _("查词、词典、百科、OCR、生僻字"),
            match = { "lookup", "popup_menu", "feature:dictionary", "feature:baike", "feature:ocr", "feature:rare" },
        },
        {
            id = "smart", icon = "psychology", title = _("智能"),
            match = { "feature:xray", "feature:translate", "ai_link" },
        },
    },
    system = {
        {
            id = "connect", icon = "lan", title = _("连接"),
            subtitle = _("网络与远程管理"),
            match = { "network", "feature:remote" },
        },
        {
            id = "local", icon = "devices", title = _("本机"),
            subtitle = _("启动、时间与输入法"), default = true,
            match = { "startup", "feature:clock", "feature:ime" },
        },
    },
    maintenance = {
        {
            -- id 不能叫 features：边界检查会把裸 "features" 串当成 require("features")。
            id = "manage", icon = "delete_sweep", title = _("功能与更新"),
            subtitle = _("功能开关"),
            match = { "feature:manage" },
        },
        {
            id = "other", icon = "info", title = _("其它"),
            subtitle = _("关闭桌面"), default = true,
            match = { "close_desktop" },
        },
    },
}

---@param entry BookSettingNode
---@param folders { id: string, match: string[]|nil, default: boolean|nil }[]
---@return string
local function folderId(entry, folders)
    local key = entry.id or ""
    local fallback
    for _idx, folder in ipairs(folders) do
        if folder.default then fallback = folder.id end
        if folder.match and idMatch(key, folder.match) then return folder.id end
    end
    return fallback or folders[1].id
end

---@param group { entries: BookSettingNode[] }
---@param folders { id: string, match: string[]|nil, default: boolean|nil }[]
---@param bucket string
---@return BookSettingNode[]
local function folderEntries(group, folders, bucket)
    local out = {}
    for _idx, entry in ipairs(group.entries) do
        if folderId(entry, folders) == bucket then out[#out + 1] = entry end
    end
    return out
end

--- 普通分组叠层：该组全部条目一页列出。
---@param desktop BookDesktop
---@param group { id: string, title: string, entries: BookSettingNode[] }
---@return BookSettingsOverlaySpec
local function groupPage(desktop, group)
    return {
        id = "group:" .. group.id,
        title = group.title,
        docs = require("utils.docs").group(group.id),
        sections = function()
            return {{ title = group.title, rows = entryRows(desktop, group.entries) }}
        end,
    }
end

--- 大组叠层：分类做成同一页的分节（不再多点一层），总深度 = 根目录 → 组页 → 设置页。
---@param desktop BookDesktop
---@param group { id: string, title: string, entries: BookSettingNode[] }
---@param folders { id: string, icon: string, title: string, subtitle: string, match: string[]|nil, default: boolean|nil }[]
---@return BookSettingsOverlaySpec
local function folderGroupPage(desktop, group, folders)
    return {
        id = "group:" .. group.id,
        title = group.title,
        docs = require("utils.docs").group(group.id),
        sections = function()
            local sections = {}
            for _idx, folder in ipairs(folders) do
                local entries = folderEntries(group, folders, folder.id)
                if #entries > 0 then
                    sections[#sections + 1] = { title = folder.title, rows = entryRows(desktop, entries) }
                end
            end
            return sections
        end,
    }
end

--- 根页顶部的搜索行：首次点开才建索引，缓存在本次 groups 上，根页重建即失效。
---@param self BookSettings
---@param groups table[] Tree.build 的结果
---@return fun(iw: number): table
local function searchRow(self, groups)
    return function(iw)
        return Row.widget({
            width = iw,
            icon = "search",
            title = _("搜索设置"),
            subtitle = _("按名称或说明查找设置项"),
            callback = function()
                local Search = require("desktop.pages.setting.search")
                ---@cast groups table[]|{ search_hits?: table }
                groups.search_hits = groups.search_hits or Search.build(groups)
                Search.prompt(self.desktop, groups.search_hits)
            end,
        })
    end
end

--- 根页分组导航行：点开该组叠层。
---@param desktop BookDesktop
---@param group { id: string, title: string, icon: string|nil, entries: BookSettingNode[] }
---@return fun(iw: number): table|nil
local function groupRow(desktop, group)
    if #group.entries == 0 then return nil end
    return function(iw)
        return Row.widget({
            width = iw,
            kind = "nav",
            icon = group.icon,
            title = group.title,
            status = string.format("%d", #group.entries),
            status_on = true,
            callback = function() Settings.openGroup(desktop, group.id) end,
        })
    end
end

--- 收集根页全部分组（含 icon）；阅读中直达某一组也走同一份树。
---@param desktop BookDesktop
---@return table[]
function Settings.groups(desktop)
    -- 更新已换盘、进程未重启时补登约定文件（壁纸等），避免外观页缺项要整机重启。
    local root = desktop.plugin and desktop.plugin.path
    require("utils.extension").emit("setting.before_groups", root)
    local entries = coreEntries(desktop)
    for _idx, entry in ipairs(Tree.features(desktop)) do entries[#entries + 1] = entry end
    local roots = {
        { id = "device", title = _("设备"), icon = "devices" },
        { id = "library", title = _("书库"), icon = "local_library" },
        { id = "appearance", title = _("外观"), icon = "palette" },
        { id = "desktop", title = _("桌面"), icon = "home" },
        { id = "games", title = _("游戏"), icon = "sports_esports" },
        { id = "reader", title = _("阅读"), icon = "menu_book" },
        { id = "ai", title = _("智能"), icon = "psychology" },
        { id = "system", title = _("系统"), icon = "settings" },
        { id = "security", title = _("安全"), icon = "lock" },
        { id = "maintenance", title = _("维护"), icon = "handyman" },
    }
    -- 扩展分组（setting.groups）插在 after 指定的分组后，没写 after 排在最后。
    for _idx, g in ipairs(require("utils.extension").list("setting.groups")) do
        local at = #roots + 1
        for i, r in ipairs(roots) do
            if g.after and (r.id == g.after or r.after == g.after) then at = i + 1 end
        end
        table.insert(roots, at, { id = g.id, title = g.title, after = g.after, icon = g.icon })
    end
    local groups = Tree.build(roots, entries) ---@type table[]
    -- Tree.build 不传 icon，从 roots 补回去。
    local icons = {}
    for _idx, r in ipairs(roots) do icons[r.id] = r.icon end
    for _idx, group in ipairs(groups) do group.icon = icons[group.id] end
    return groups
end

--- 阅读中没有桌面实例时给叠层一个宿主：只扛 settings_overlay / updateView / plugin。
---@param plugin BookPlugin|nil
---@return BookDesktop
function Settings.host(plugin)
    if plugin and plugin.desktop and not plugin.desktop.closed then
        return plugin.desktop
    end
    local host = { plugin = plugin, closed = false, settings_overlay = nil }
    function host:updateView()
        if self.settings_overlay then self.settings_overlay:updateView() end
    end
    ---@cast host BookDesktop
    return host
end

--- 打开某一分组叠层（与根页点分组同一页）。没有该组或组内无条目返回 false。
---@param desktop BookDesktop
---@param group_id string
---@return boolean
function Settings.openGroup(desktop, group_id)
    for _idx, group in ipairs(Settings.groups(desktop)) do
        if group.id == group_id then
            if #group.entries == 0 then return false end
            local folders = GROUP_FOLDERS[group.id]
            Overlay.open(desktop, folders and folderGroupPage(desktop, group, folders) or groupPage(desktop, group))
            return true
        end
    end
    return false
end

--- 阅读页入口：有桌面复用，没有就建轻量宿主，打开「阅读」分组。
---@param plugin BookPlugin|nil
---@return boolean
function Settings.openReader(plugin)
    return Settings.openGroup(Settings.host(plugin), "reader")
end

--- 构建设置根页：搜索行（无分组标题）+ 设备分组 + 其余分组目录。
---@return table
function Settings:updateView()
    local desktop = self.desktop
    local groups = Settings.groups(desktop)

    local device_rows, group_rows = {}, {}
    for _idx, group in ipairs(groups) do
        if group.id == "device" then
            for _i, entry in ipairs(group.entries) do
                device_rows[#device_rows + 1] = entry.row or navRow(desktop, entry, false)
            end
        elseif group.id == "ai" then
            -- 只有一页时直接打开，右侧仍显示条目数，和其它分组同一套数量。
            local entry = group.entries[1]
            if #group.entries == 1 and entry and entry.page then
                entry.status = string.format("%d", #group.entries)
                entry.status_on = true
                group_rows[#group_rows + 1] = navRow(desktop, entry, false)
            else
                local row = groupRow(desktop, group)
                if row then group_rows[#group_rows + 1] = row end
            end
        else
            local row = groupRow(desktop, group)
            if row then group_rows[#group_rows + 1] = row end
        end
    end
    local sections = {
        { rows = { searchRow(self, groups) } },
        { title = _("设备"), rows = device_rows },
        { title = _("分类"), rows = group_rows },
    }
    local body
    body, self.page, self.pages = Sections.widget({
        width = desktop.dimen.w,
        height = desktop:contentHeight(),
        page = self.page,
        keys = false,
        on_page = function(page) self.page = page; desktop:updateView() end,
        sections = sections,
    })
    return body
end

return Settings
