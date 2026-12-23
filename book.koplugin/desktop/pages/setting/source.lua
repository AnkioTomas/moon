--[[-- 数据源设置项。
@module koplugin.book.desktop.pages.setting.source
--]]

local List = require("ui.themes.widgets.list")
local Toast = require("ui.themes.widgets.toast")
local Row = require("ui.themes.widgets.row")
local MoonSettings = require("utils.settings")
local SourceRegistry = require("source.registry")
local _ = require("gettext")
local T = require("ffi/util").template

--- 选择器哨兵：与真实源 id 并列，表示开启混合展示。
local MIXED = "__mixed__"

---@class BookSettingsSource
local Source = {}
--- 当前数据源状态文案：混合开启时显示「混合模式」，否则为活跃源名。
---@param active_name string|nil
---@return string
function Source.displayName(active_name)
    if MoonSettings.get("source").library_mixed then return _("混合模式") end
    return active_name or SourceRegistry.activeId() or _("未知源")
end

--- 取某个源的 setting 模块；源不一定带。第三方源的设置模块挂在描述表的 setting 字段上。
--- 只按「找不到文件」判断没有：模块自身抛错必须冒出来，不能被当成没有设置页。
---@param id string 源标识
---@return table|nil
function Source.loadSetting(id)
    local ext = SourceRegistry.external(id)
    if ext then return ext.setting end
    local name = "source." .. id .. ".setting"
    if package.loaded[name] or package.preload[name] or package.searchpath(name, package.path) then
        return require(name)
    end
end

--- 弹出：混合模式（置顶）+ 已启用源。选混合只改 library_mixed；选源则关混合并切活跃源。
--- 重绘由桌面处理 SourceChanged 时的 switchTab 负责，这里不 updateView。
---@param active_id string|nil 当前源标识，用于打勾与去重
local function pickSource(active_id)
    local sources = SourceRegistry.listEnabled()
    if #sources == 0 then return end
    local mixed = MoonSettings.get("source").library_mixed
    local items = { { text = _("混合模式"), value = MIXED } }
    for _idx, meta in ipairs(sources) do
        items[#items + 1] = { text = meta.name or meta.id, value = meta.id }
    end
    List:new{
        title = _("选择数据源"),
        items = items,
        current = mixed and MIXED or active_id,
        centered = true,
        on_select = function(id)
            if id == MIXED then
                if mixed then return end
                MoonSettings.get("source").library_mixed = true
                MoonSettings.save("source")
                Toast:new{ text = T(_("已切换数据源：%1"), _("混合模式")), timeout = 2 }:show()
                SourceRegistry.notifyChanged()
                return
            end
            if not id then return end
            if not mixed and id == active_id then return end
            local switched, err = SourceRegistry.setActive(id)
            if not switched then
                Toast:new{ text = T(_("切换数据源失败：%1"), tostring(err or id)) }:show()
                return
            end
            if mixed then
                MoonSettings.get("source").library_mixed = false
                MoonSettings.save("source")
            end
            local name = id
            for _idx, meta in ipairs(sources) do
                if meta.id == id then name = meta.name or meta.id break end
            end
            Toast:new{ text = T(_("已切换数据源：%1"), name), timeout = 2 }:show()
            SourceRegistry.notifyChanged()
        end,
    }:show()
end

--- 弹出已启用数据源列表并切换当前源（含置顶的混合模式）。
function Source:pickActive()
    pickSource(SourceRegistry.activeId())
end

--- 弹出多选框启用 / 停用书源。当前活跃源置灰不可关（setEnabled 也会拒绝）。
---@param desktop BookDesktop
function Source.pickEnabled(desktop)
    local active = SourceRegistry.activeId()
    local items = {}
    for _idx, meta in ipairs(SourceRegistry.list()) do
        local on = SourceRegistry.isEnabled(meta.id)
        items[#items + 1] = {
            text = meta.name or meta.id,
            value = meta.id,
            checked = on,
            enabled = meta.id ~= active,
            mandatory = meta.id == active and _("当前") or nil,
        }
    end
    -- 已启用的排前面（稳定排序）；打开后点选不重排，免得勾选的行跳走。
    for pos, item in ipairs(items) do item.pos = pos end
    table.sort(items, function(a, b)
        if a.checked ~= b.checked then return a.checked end
        return a.pos < b.pos
    end)
    List:new{
        title = _("启用的书源"),
        subtitle = _("点按切换；当前书源不能关闭"),
        multi = true,
        columns = 2,
        items = items,
        on_toggle = function(id, checked)
            local ok, err = SourceRegistry.setEnabled(id, checked)
            if not ok then
                for _idx, item in ipairs(items) do
                    if item.value == id then item.checked = not checked break end
                end
                Toast:new{ text = err, timeout = 2 }:show()
                return
            end
            if checked then
                local meta = SourceRegistry.meta(id)
                if meta and meta.abilities and #meta.abilities > 0 then
                    Toast:new{
                        text = T(_("已启用 %1：%2"), meta.name or meta.id, table.concat(meta.abilities, _("、"))),
                        timeout = 3,
                    }:show()
                end
            end
            desktop:updateView()
        end,
    }:show()
end

--- 账号页图标（Material Symbols 名）。
--- 插件设置模块的 rowIcon 优先。这张表只兜住还没声明图标的已知书源，都没有才退回 dns。
local SOURCE_ICONS = {
    ["local"] = "folder",
    moon = "nightlight",
    kindle = "tablet_mac",
    weread = "menu_book",
    wechat = "menu_book",
    qidian = "auto_stories",
    qqreader = "forum",
    xiaoxiang = "water_drop",
    changpei = "stylus_note",
    jdread = "shopping_bag",
    jjwxc = "history_edu",
    qimao = "pets",
    shuqi = "flag",
    fanqie = "nutrition",
    dedao = "lightbulb",
    ireader = "import_contacts",
    tadu = "castle",
    netease = "cloud",
    douban = "star",
    zhihu = "psychology",
    kuaikan = "mood",
    zymk = "comic_bubble",
    bilimanga = "smart_display",
    copymanga = "photo_library",
    legado = "android",
    iread = "headphones",
    kavita = "hub",
    bookorbit = "travel_explore",
    ["18ta"] = "local_library",
    linguoland = "translate",
}

--- 一个设置模块能不能出现在账号页：有 rows 或 open 就行。
---@param mod table|nil
---@return boolean
local function configurable(mod)
    return mod ~= nil and (type(mod.rows) == "function" or type(mod.open) == "function")
end

--- 清空一个源的全部缓存：逐本走 Store（保留 .sdr 边车与书籍信息；进度与划线在各自的库，不受影响），
--- 已下载的内容需要时可重新下载。清完通知书库刷新「已下载」状态。
---@param source_id string
---@param desktop table|nil
function Source.clearSourceCache(source_id, desktop)
    local BookDB = require("book.books_db")
    local Store = require("book.store")
    -- 逐本记下 Store.clearCache 的结果：ok 为假是这本没清掉，leftover 是目录没删干净。
    -- 提示与详情页单本清理同一套文案；全部失败才说失败，有成有败或有残留说部分。
    local total, failed, partial = 0, 0, false
    for _idx, stable_id in ipairs(BookDB.stableIdsBySource(source_id)) do
        local ok, leftover = Store.clearCache(source_id, stable_id)
        total = total + 1
        if not ok then
            failed = failed + 1
        elseif leftover then
            partial = true
        end
    end
    local text = _("已清理本源缓存")
    if total > 0 and failed == total then
        text = _("清理缓存失败")
    elseif failed > 0 or partial then
        text = _("部分缓存文件未能删除")
    end
    Toast:new{ text = text, timeout = 2 }:show()
    if desktop then desktop:onEvent("shelf_changed") end
end

--- 源二级页的「清理本源全部缓存」行（#210）：确认后代清本源缓存。
---@param ctx table
---@return fun(iw: number): table
local function sourceCacheRow(ctx)
    return function(iw)
        return Row.widget({
            width = iw, icon = "cleaning_services", title = _("清理本源全部缓存"),
            subtitle = _("书籍信息、进度与划线保留，已下载的内容需要时可重新下载"),
            callback = function()
                require("ui.themes.widgets.confirm"):new{
                    text = T(_("清理《%1》的全部缓存？书籍信息、进度与划线保留。"), ctx.title),
                    ok_text = _("清理"),
                    ok_callback = function()
                        Source.clearSourceCache(ctx.source_id, ctx.desktop)
                    end,
                }:show()
            end,
        })
    end
end

--- 源自己的设置。有 sections 用它的分组，否则一整节，标题是源名。
--- 本地书之外的源末尾追加「缓存」一节：清理本源全部缓存（#210）；本地书就是文件本身，没有内容缓存。
---@param mod table|nil
---@param ctx { plugin: table|nil, title: string, source_id: string|nil, desktop: table|nil }
---@return table[]
local function accountSections(mod, ctx)
    local sections
    if mod and type(mod.sections) == "function" then
        sections = mod.sections(ctx.plugin)
    elseif mod and type(mod.rows) == "function" then
        sections = { { title = ctx.title, rows = mod.rows(ctx.plugin) } }
    else
        sections = {}
    end
    if ctx.source_id and ctx.source_id ~= "local" then
        sections[#sections + 1] = { title = _("缓存"), rows = { sourceCacheRow(ctx) } }
    end
    return sections
end

--- 账号页上的一行：点开二级页面（模块有 rows），只有 open 的直接调 open。
---@param desktop table
---@param plugin table|nil
---@param mod table
---@param title string
---@param icon string
---@param source_id string|nil
---@return fun(iw: number): table
local function entryRow(desktop, plugin, mod, title, icon, source_id)
    local docs = require("utils.docs").source(source_id)
    return function(iw)
        local status, status_on
        if mod and type(mod.rowStatus) == "function" then status, status_on = mod.rowStatus() end
        return Row.widget({
            width = iw, kind = "nav", icon = icon, title = title,
            status = status, status_on = status_on,
            callback = function()
                if mod and type(mod.rows) ~= "function" and type(mod.sections) ~= "function" then
                    return mod.open(plugin)
                end
                require("desktop.pages.setting.overlay").push(desktop, {
                    title = title,
                    docs = docs,
                    source_id = source_id,
                    sections = function()
                        return accountSections(mod, {
                            plugin = plugin, title = title, source_id = source_id, desktop = desktop,
                        })
                    end,
                })
            end,
        })
    end
end

--- 书城后端（Z-Library / OPDS）：开关 + 开启后的配置入口，放在二级页面里。
---@param desktop table
---@param plugin table|nil
---@param def table
---@return fun(iw: number): table
local function storeRow(desktop, plugin, def)
    local store = MoonSettings.get("store")
    local key = def.id .. "_enabled"
    local setting = require("store." .. def.id .. ".setting")
    local docs = require("utils.docs").store(def.id)
    return function(iw)
        return Row.widget({
            width = iw, kind = "nav", icon = def.icon, title = def.title,
            status = store[key] and _("已开启") or _("未开启"), status_on = store[key],
            callback = function()
                require("desktop.pages.setting.overlay").push(desktop, {
                    title = def.title,
                    docs = docs,
                    sections = function()
                        local rows = { function(w)
                            local on = store[key]
                            return Row.widget({
                                width = w, icon = def.icon, title = def.title, subtitle = def.subtitle,
                                toggle = on,
                                callback = function()
                                    store[key] = not on
                                    MoonSettings.save("store")
                                    require("ui/uimanager"):broadcastEvent(require("ui/event"):new("StoreChanged"))
                                end,
                            })
                        end }
                        if store[key] then
                            rows[2] = function(w)
                                local status, status_on = setting.rowStatus()
                                return Row.widget({
                                    width = w, kind = "nav", icon = def.entry_icon, title = def.entry,
                                    status = status, status_on = status_on,
                                    callback = function() setting.open(plugin) end,
                                })
                            end
                        end
                        return {{ title = def.title, rows = rows }}
                    end,
                })
            end,
        })
    end
end

--- 打开账号页；source_id 非空时再推进该源的二级设置页。
--- 首次使用、图书馆 / 书城需登录、登录失效「重新登录」都走这里，不要只弹文案。
---@param desktop BookDesktop
---@param source_id string|nil
function Source.openAccount(desktop, source_id)
    if not desktop then return end
    local Overlay = require("desktop.pages.setting.overlay")
    Overlay.open(desktop, {
        title = _("账号"),
        docs = "/manual/library/sources",
        sections = function()
            return Source:configSections{ desktop = desktop, plugin = desktop.plugin }
        end,
    })
    if not source_id then return end
    local mod = Source.loadSetting(source_id)
    if not configurable(mod) then return end
    local meta = SourceRegistry.meta(source_id)
    local title = (meta and meta.name) or source_id
    if type(mod.rows) ~= "function" and type(mod.sections) ~= "function" then
        if type(mod.open) == "function" then mod.open(desktop.plugin) end
        return
    end
    Overlay.push(desktop, {
        title = title,
        docs = require("utils.docs").source(source_id),
        source_id = source_id,
        sections = function()
            return accountSections(mod, {
                plugin = desktop.plugin, title = title, source_id = source_id, desktop = desktop,
            })
        end,
    })
end

--- 账号页：本地书籍与各已启用书源各一行，点开进二级页面。
--- 哪些源出现在这里由书库组顶部的「启用的书源」多选框决定。
---@param ctx table
---@return table
function Source:configSections(ctx)
    local desktop, plugin = ctx.desktop, ctx.plugin
    local sources = {}
    local local_mod = Source.loadSetting("local")
    if configurable(local_mod) then
        sources[1] = entryRow(desktop, plugin, local_mod, _("本地书籍"), SOURCE_ICONS["local"], "local")
    end
    for _idx, meta in ipairs(SourceRegistry.listEnabled()) do
        local mod = Source.loadSetting(meta.id)
        if meta.id ~= "local" and configurable(mod) then
            local icon = (mod.rowIcon and mod.rowIcon()) or SOURCE_ICONS[meta.id] or "dns"
            sources[#sources + 1] = entryRow(desktop, plugin, mod, meta.name or meta.id, icon, meta.id)
        end
    end
    return {
        { title = _("书籍来源"), rows = sources },
    }
end

--- Z-Library / OPDS。书库组的「书城」分节和桌面书城页共用这一份。
--- 文案在调用时取，换语言后下一次打开才是新译文。
---@return table[]
local function storeBackends()
    return {
        { id = "zlib", title = _("Z-Library"), icon = "library_books",
          subtitle = _("在书城中搜索 Z站；下载后导入本地书库"),
          entry = _("Z-Library 账号"), entry_icon = "vpn_key" },
        { id = "opds", title = _("OPDS"), icon = "rss_feed",
          subtitle = _("在书城中搜索 OPDS；Calibre、Komga、Kavita 等书库，下载后导入本地书库"),
          entry = _("OPDS 目录"), entry_icon = "link" },
    }
end

--- 书库组里的快捷入口：点开就是这个后端的开关和配置。
---@param desktop table
---@param plugin table|nil
---@param id string
---@return fun(iw: number): table
function Source.storeShortcut(desktop, plugin, id)
    for _idx, def in ipairs(storeBackends()) do
        if def.id == id then return storeRow(desktop, plugin, def) end
    end
    error("unknown store " .. tostring(id))
end

--- 书城页：总开关、跟随当前书源、各后端；挂在设置「桌面」分组。
---@param ctx table
---@return table
function Source:storeSections(ctx)
    local desktop, plugin = ctx.desktop, ctx.plugin
    local store = MoonSettings.get("store")
    local stores = { function(iw)
        local on = store.enabled
        return Row.widget({
            width = iw,
            icon = "storefront", title = _("书城"),
            subtitle = _("底栏显示书城，搜索已启用的书源与 Z站、OPDS"),
            toggle = on,
            callback = function()
                store.enabled = not on
                MoonSettings.save("store")
                require("ui/uimanager"):broadcastEvent(require("ui/event"):new("StoreChanged"))
            end,
        })
    end, function(iw)
        local on = store.follow_source ~= false
        return Row.widget({
            width = iw,
            icon = "sync_alt", title = _("跟随当前书源"),
            subtitle = _("非混合时与当前书源一致，混合模式保持上次选择"),
            toggle = on,
            callback = function()
                store.follow_source = not on
                MoonSettings.save("store")
                local page = desktop.store
                if store.follow_source and page and page:applyFollow() then
                    page:reset()
                    desktop:updateView()
                end
            end,
        })
    end }
    for _idx, def in ipairs(storeBackends()) do
        stores[#stores + 1] = storeRow(desktop, plugin, def)
    end
    return {
        { title = _("书城"), rows = stores },
    }
end

return Source
