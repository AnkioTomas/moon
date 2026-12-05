--[[--
将 Book 快捷面板融入 KOReader 原生顶部菜单。

桌面与阅读页各注入独立 Tab；TouchMenu 内容渲染统一在此 patch，
保留原生遮罩、Tab 栏分割线与页脚。

@module koplugin.book.features.panel.native
--]]

require("l10n").apply()
local _ = require("gettext")

local Device = require("device")
local UIManager = require("ui/uimanager")

local MoonSettings = require("utils.settings")
local Guard = require("ui.guard")
local ReaderExit = require("desktop.reader_exit")
local NativeSettings = require("features.panel.native_settings")

---@class BookQuickPanelNative
---@field show fun(mode: "desktop"|"reader"): boolean
---@field onCreate fun(host_ui: table|nil, opts: table|nil)

local Native = {}

local DESKTOP_MARKER = "_book_quick_panel"
local READER_MARKER = "_book_reader_panel"
local DESKTOP_TAB_ICON = "appbar.pokeball"
local READER_TAB_ICON = "appbar.pageview"

--- 组装面板动作用的关闭/刷新回调。
---@param menu table
---@return BookQuickPanelExecuteOpts
local function menuCallbacks(menu)
    return {
        -- 旧式 Menu 调 callback() 不传菜单。TouchMenu 会传。没有菜单就没法关、没法刷。
        close = function()
            if menu then menu:closeMenu() end
        end,
        -- 动作的 refresh_delay 晚一拍才刷，那时菜单可能已关：关掉的菜单不能再重建内容、多刷一次屏。
        refresh = function()
            if menu and UIManager:isWidgetShown(menu.show_parent) then menu:updateItems(1) end
        end,
    }
end

--- 无触摸且无方向键：KOReader 不用 TouchMenu，而用 Menu.itemTableFromTouchMenu。
--- 那函数把表键当成标题。数组下标是数字；Tab 上再挂 callback，标题就保持为数字，
--- MenuItem 对它做 gsub，菜单还没画出来就崩。有方向键的无触摸设备仍走 TouchMenu。
---@return boolean
local function flatMenu()
    return not Device:isTouchDevice() and not Device:hasDPad()
end

--- 根据 Tab 标记判断当前面板模式。
---@param item_table table|nil
---@return "desktop"|"reader"|nil
local function panelMode(item_table)
    if item_table and item_table[DESKTOP_MARKER] then return "desktop" end
    if item_table and item_table[READER_MARKER] then return "reader" end
end

---@type BookQuickPanelWidgets|nil
local Widgets

---@class BookQuickPanelWidgets
---@field Box table
---@field Theme table
---@field VerticalSpan table
---@field Body BookQuickPanelBody
---@field Header BookQuickPanelHeader
---@field Desktop BookQuickPanelDesktop
---@field ReaderPanel BookQuickPanelReader

--- 延迟加载并缓存面板自绘所需的 UI 模块。
---@return BookQuickPanelWidgets
local function ensureWidgets()
    if Widgets then return Widgets end
    Widgets = {
        Box = require("ui.themes.widgets.box"),
        Theme = require("ui.themes"),
        VerticalSpan = require("ui/widget/verticalspan"),
        Body = require("features.panel.widget.body"),
        Header = require("features.panel.widget.header"),
        Desktop = require("features.panel.desktop"),
        ReaderPanel = require("features.panel.reader"),
    }
    return Widgets
end

--- 包一层主题 Box 只为居中和接事件。快捷面板不另铺底色，底色交给菜单自己。
---@param body table
---@param W BookQuickPanelWidgets
---@param width number
---@param pad number
---@return table
local function wrapPanel(body, W, width, pad)
    local box = W.Box:new{
        style = {},
        width = width,
        height = pad * 2 + body:getSize().h,
        body,
    }
    -- 面板挂在原生 TouchMenu 里，不经 Modal 的 guard：按钮、滑条、动作执行都从这里进，出错算已处理。
    local handle = box.handleEvent
    function box:handleEvent(event)
        local ok, handled = Guard.call("quick panel " .. tostring(event.handler), function()
            return true, handle(self, event)
        end)
        if not ok then return true end
        return handled
    end
    return box
end

--- 按面板模式构建面板主体内容。
---@param menu table
---@param W BookQuickPanelWidgets
---@return table
local function buildPanel(menu, W)
    local tab = menu.item_table
    local mode = panelMode(tab)
    local width, pad = menu.item_width, W.Theme.px(W.Theme.current().space.sm)
    local content_w = width - pad * 2
    local callbacks = menuCallbacks(menu)
    local panel = mode == "reader" and W.ReaderPanel or W.Desktop
    local body_opts = {
        width = content_w,
        show_parent = menu.show_parent,
        editing = tab._book_panel_editing == true,
        on_action = function(id)
            if mode == "reader" then
                W.ReaderPanel.executeAction(id, tab._book_ui, callbacks)
            else
                W.Desktop.executeAction(id, callbacks)
            end
        end,
        on_hold = function(id)
            if mode == "reader" then
                W.ReaderPanel.holdAction(id, tab._book_ui, callbacks)
            else
                W.Desktop.holdAction(id, callbacks)
            end
        end,
        on_exit_edit = function()
            tab._book_panel_editing = false
            menu:updateItems(1)
        end,
        on_move = function(id, other_id)
            panel.swap(id, other_id)
            menu:updateItems(1)
        end,
        on_disable = function(id)
            panel.setEnabled(id, false)
            menu:updateItems(1)
        end,
        on_add = function(id)
            panel.setEnabled(id, true)
            menu:updateItems(1)
        end,
        plugin = {
            rows = function()
                return require("features.panel.plugin_actions").rows({ ui = tab._book_ui })
            end,
            on_pick = function(entry)
                require("features.panel.plugin_actions").pick(mode, entry, function(id)
                    panel.setEnabled(id, true)
                    menu:updateItems(1)
                end)
            end,
        },
        addable = function()
            local out = {}
            for _idx, option in ipairs(panel.options()) do
                if option.available and not option.enabled then
                    out[#out + 1] = option
                end
            end
            return out
        end,
    }
    if mode == "reader" then
        local ui = tab._book_ui
        body_opts.header = W.Header:new{
            width = content_w,
            on_exit = function()
                menu:closeMenu()
                ReaderExit.closeToDesktop(ui)
            end,
        }
        body_opts.actions = W.ReaderPanel.actions(ui)
    else
        body_opts.actions = W.Desktop.menuActions()
        if not body_opts.editing then
            body_opts.sliders = W.Desktop.sliders()
            body_opts.on_level = function(kind, fraction)
                return W.Desktop.setLevel(kind, fraction)
            end
        end
    end
    return wrapPanel(W.Body:new(body_opts), W, width, pad)
end

--- 临时 noop switchMenuTab 后触发 tab.callback，让 Tab 栏分割线按当前内容重算。
---@param menu table
local function syncBarSeparator(menu)
    local k = menu.cur_tab
    local ib = menu.bar and menu.bar.icon_widgets and k and menu.bar.icon_widgets[k]
    if not ib or not ib.callback then return end
    local original_switch = menu.switchMenuTab
    menu.switchMenuTab = function() end
    local ok, err = pcall(ib.callback)
    menu.switchMenuTab = original_switch
    if not ok then error(err, 0) end
end

--- 页脚右下角的时间与电量。原生只在自己的 updateItems 里写这个按钮，面板分支不走那里：
--- 首次直接落在面板 Tab 时它一直是空的。文案规则同原生 TouchMenu:updateItems。
---@param menu table
local function updateTimeInfo(menu)
    local BD = require("ui/bidi")
    local text = require("datetime").secondsToHour(os.time(), G_reader_settings:isTrue("twelve_hour_clock"))
    if Device:hasBattery() then
        local powerd = Device:getPowerDevice()
        local level = powerd:getCapacity()
        local symbol = powerd:getBatterySymbol(powerd:isCharged(), powerd:isCharging(), level)
        text = BD.wrap(text) .. " " .. BD.wrap("⌁") .. BD.wrap(symbol) .. BD.wrap(level .. "%")
        if Device:hasAuxBattery() and powerd:isAuxBatteryConnected() then
            local aux = powerd:getAuxCapacity()
            local aux_symbol = powerd:getBatterySymbol(powerd:isAuxCharged(), powerd:isAuxCharging(), aux)
            text = text .. " " .. BD.wrap("+") .. BD.wrap(aux_symbol) .. BD.wrap(aux .. "%")
        end
    end
    menu.time_info:setText(text)
end

--- 页脚日期左边的笔：进入现场编辑。只挂在面板 Tab，离开时拆掉，不污染其它 Tab。
---@param menu table
---@param show boolean
local function syncEditPen(menu, show)
    local info = menu.device_info
    if not info then return end
    local pen = menu._book_edit_pen
    local idx
    if pen then
        for i, child in ipairs(info) do
            if child == pen then
                idx = i
                break
            end
        end
    end
    if not show then
        if not idx then return end
        table.remove(info, idx)
        info._size = nil
        return
    end
    if not pen then
        local Theme = require("ui.themes")
        local t = Theme.current()
        local size = Theme.px(t.control.height)
        pen = require("ui.themes.widgets.button"):new{
            icon = "edit",
            variant = "ghost",
            size = "small",
            width = size,
            height = size,
            callback = function()
                local tab = menu.item_table
                if not panelMode(tab) or tab._book_panel_editing then return end
                tab._book_panel_editing = true
                menu:updateItems(1)
            end,
        }
        menu._book_edit_pen = pen
    end
    if idx then return end
    table.insert(info, 1, pen)
    info._size = nil
end

--- 替换 TouchMenu 的 item 列表为月读面板自绘内容。
---@param menu table
local function renderPanelContent(menu)
    local W = ensureWidgets()
    syncBarSeparator(menu)
    menu.page, menu.page_num = 1, 1
    menu.item_group:clear()
    menu.layout = {}
    table.insert(menu.item_group, menu.bar)
    table.insert(menu.layout, menu.bar.icon_widgets)
    -- 面板自绘内容从 Tab 栏下移一点，避免贴顶。
    table.insert(menu.item_group, W.VerticalSpan:new{ width = W.Theme.px(W.Theme.current().space.lg) })
    local panel = buildPanel(menu, W)
    table.insert(menu.item_group, panel)
    table.insert(menu.item_group, menu.footer_top_margin)
    table.insert(menu.item_group, menu.footer)
    updateTimeInfo(menu)
    syncEditPen(menu, true)
    menu.page_info_text:setText("")
    menu.page_info_left_chev:showHide(false)
    menu.page_info_right_chev:showHide(false)
    local old_dimen = menu.dimen:copy()
    menu.dimen.w = menu.width
    menu.dimen.h = menu.item_group:getSize().h + menu.bordersize * 2 + menu.padding
    UIManager:setDirty((menu.is_fresh or menu.dimen.h >= old_dimen.h) and menu.show_parent or "all",
        function()
            local dimen = old_dimen:combine(menu.dimen)
            local refresh = menu.is_fresh and "flashui" or "ui"
            menu.is_fresh = false
            return refresh, dimen
        end)
end

--- 菜单下沿到屏底的高度；菜单占满屏时 <= 0。
---@param menu table
---@return number top
---@return number height
local function meshSpan(menu)
    local top = menu.dimen.y + menu.dimen.h
    return top, menu.screen_size.h - top
end

--- 绘制菜单下方的主题网点遮罩。
---@param menu table
---@param bb table
---@param x number
local function paintMesh(menu, bb, x)
    local top, h = meshSpan(menu)
    if h <= 0 then return end
    local Mask = require("ui.themes.widgets.mask")
    local Geom = require("ui/geometry")
    Mask:new{ dimen = Geom:new{ w = menu.screen_size.w, h = h } }:paintTo(bb, x, top)
end

--- 插件自己渲染的 Tab 都带 "_" 开头的标记键（_book_quick_panel、_kogames、_papersprite_attic）；
--- 月读给原生文件浏览 Tab 打的 _book_drawer_patched 等状态键不算。
---@param item_table table|nil
local function pluginTab(item_table)
    for k in pairs(item_table or {}) do
        if type(k) == "string" and k:sub(1, 1) == "_" and not k:find("_patched$")
            and not k:find("_editing$") and k ~= "_book_fill" then
            return true
        end
    end
    return false
end

--- 夜间：原生 Tab 整块反色，交给 KOReader；插件 Tab 内容不反色（按月读夜间配色画），
--- 只有 Tab 栏和页脚这两块原生控件在白底上画完再反色。
---@param menu table
---@return table|nil invert 画完后要反色的区域
local function nightFrame(menu)
    local Night = require("utils.night")
    local Blitbuffer = require("ffi/blitbuffer")
    local on = Night.on()
    menu.menu_frame.background = Blitbuffer.COLOR_WHITE
    menu.menu_frame.color = Blitbuffer.COLOR_BLACK
    menu._night_panel = on and pluginTab(menu.item_table) and Device:isTouchDevice()
    if not on then return nil end
    -- 时间只局部刷新时不经过整框反色，自己在白底上画再反色
    local time = menu.time_info
    if time and not time._night_wrapped then
        time._night_wrapped = true
        local paint = time.paintTo
        time.paintTo = function(self, bb, x, y)
            if menu._in_paint or not Night.on() then return paint(self, bb, x, y) end
            local size = self:getSize()
            bb:paintRect(x, y, size.w, size.h, Blitbuffer.COLOR_WHITE)
            paint(self, bb, x, y)
            bb:invertRect(x, y, size.w, size.h)
        end
    end
    if not menu.footer._night_end_hook then
        menu.footer._night_end_hook = true
        local paint = menu.footer.paintTo
        menu.footer.paintTo = function(self, bb, x, y)
            menu._night_end = y + self:getSize().h
            return paint(self, bb, x, y)
        end
    end
    if not menu._night_panel then return "native" end
    menu.menu_frame.background = Blitbuffer.COLOR_BLACK
    menu.menu_frame.color = Blitbuffer.COLOR_WHITE
    for _i, part in ipairs({ menu.bar, menu.footer }) do
        if not part._night_wrapped then
            part._night_wrapped = true
            local paint = part.paintTo
            part.paintTo = function(self, bb, x, y)
                if not menu._night_panel then return paint(self, bb, x, y) end
                -- bar.dimen 不含底下的分割线，取内容真实高度
                local size = (self == menu.bar and self[1] or self):getSize()
                bb:paintRect(x, y, size.w, size.h, Blitbuffer.COLOR_WHITE)
                paint(self, bb, x, y)
                bb:invertRect(x, y, size.w, size.h)
            end
        end
    end
    return nil
end

--- 旧式 Menu 的标题来自 tab_item_table 的键（数组下标是数字）或第三方 text_func，渲染时要对它 gsub。
--- 逐个堵源头（Tab 不挂 callback、排序前改 text）都漏过，这里在渲染入口把数字统一转成字符串。
local function patchMenuText()
    local Menu = require("ui/widget/menu")
    if Menu._book_text_patched then return end
    Menu._book_text_patched = true
    local original = Menu.getMenuText
    Menu.getMenuText = function(item)
        local text = original(item)
        return type(text) == "number" and tostring(text) or text
    end
end

--- 一次性 patch TouchMenu：触屏设备命中面板 Tab 时改走自绘渲染；
--- 菜单下方铺主题网点遮罩，点遮罩由原生 TapCloseAllMenus 关菜单。
local function patchTouchMenu()
    local TouchMenu = require("ui/widget/touchmenu")
    if TouchMenu._book_panel_patched then return end
    TouchMenu._book_panel_patched = true
    local original = TouchMenu.updateItems
    TouchMenu.updateItems = function(self, ...)
        local old_h = self.dimen.h
        if panelMode(self.item_table) and Device:isTouchDevice() then
            Guard.call("quick panel render", renderPanelContent, self)
        else
            syncEditPen(self, false)
            original(self, ...)
        end
        -- 网点按菜单下沿起算，叠画在下层旧像素上。菜单变高时原生只重画菜单自身，
        -- 下沿一移，新旧网点相位错开叠成更黑的一片：下层必须重画。
        -- 用 ui 波形而不是 full。full 在 Carta 上要 1 秒以上，而这次等待发生在
        -- Desktop:paintTo 的 refreshWaitForLast 里，主线程不读触摸，排队的点击会落到别的位置。
        -- 新建菜单 dimen.h 为 0，首次打开也算变高。
        if self.dimen.h ~= old_h and MoonSettings.get("ui").mesh_mask
            and select(2, meshSpan(self)) > 0 then
            UIManager:setDirty("all", "ui")
        end
    end
    local original_paint = TouchMenu.paintTo
    TouchMenu.paintTo = function(self, bb, x, y)
        local area = nightFrame(self)
        self._in_paint = true
        original_paint(self, bb, x, y)
        self._in_paint = nil
        if area == "native" then
            -- 菜单高度可能刚变矮，dimen 会过期；反色到页脚底边为止，别碰下面的桌面
            local d = self.menu_frame.dimen
            local bottom = (self._night_end or (d.y + d.h)) + self.bordersize + self.padding
            bb:invertRect(d.x, d.y, d.w, bottom - d.y)
        end
        Guard.paint("quick panel mesh", paintMesh, self, bb, x)
    end
    -- 编辑态挂在跨次打开复用的 tab 表上；点遮罩 / 返回键关菜单不经面板回调，只能在这里清。
    local original_close = TouchMenu.onCloseWidget
    TouchMenu.onCloseWidget = function(self, ...)
        for _idx, tab in ipairs(self.tab_item_table) do tab._book_panel_editing = nil end
        return original_close(self, ...)
    end
end

--- 把动作列表写入原生 Tab 的 item 数组。
---@param tab table
---@param actions table[]
---@param on_execute fun(id: string, menu: table)
local function populateTab(tab, actions, on_execute)
    -- 触屏设备走 renderPanelContent 自绘，不必填充原生 menu item。
    if Device:isTouchDevice() then return end
    for i = #tab, 1, -1 do table.remove(tab, i) end
    for _idx, action in ipairs(actions) do
        local id = action.id
        tab[#tab + 1] = {
            text = action.title,
            keep_menu_open = true,
            callback = function(menu) on_execute(id, menu) end,
        }
    end
end

--- 用桌面动作填充原生 Tab。
---@param tab table
local function populateDesktop(tab)
    local Panel = require("features.panel.desktop")
    populateTab(tab, Panel.menuActions(), function(id, menu)
        Panel.executeAction(id, menuCallbacks(menu))
    end)
end

--- 用阅读动作填充原生 Tab。
---@param tab table
local function populateReader(tab)
    local ReaderPanel = require("features.panel.reader")
    local ui = tab._book_ui
    populateTab(tab, ReaderPanel.actions(ui), function(id, menu)
        ReaderPanel.executeAction(id, ui, menuCallbacks(menu))
    end)
end

---@class BookQuickPanelNativeTab
---@field icon string Tab 栏图标资源名
---@field remember boolean 是否记忆上次打开的 Tab
---@field _book_ui table|nil 阅读面板绑定的 ReaderUI
---@field _book_panel_editing boolean|nil 现场编辑态；关菜单时清掉
---@field callback fun()|nil 切到本 Tab 时重填。flatMenu 时必须留空
---@field _book_fill fun()|nil 重填菜单项；flatMenu 不能挂在 callback 上

--- 创建并预填充面板 Tab。
---@param marker string DESKTOP_MARKER / READER_MARKER
---@param icon string Tab 栏图标资源名
---@param populate fun(tab: table)
---@param ui table|nil 阅读面板绑定的 ReaderUI
---@return BookQuickPanelNativeTab
local function newTab(marker, icon, populate, ui)
    local tab = {
        icon = icon,
        remember = false,
        _book_ui = ui,
        [marker] = true,
    }
    local function fill() populate(tab) end
    tab._book_fill = fill
    -- callback 只留给 TouchMenu.switchMenuTab。旧式 Menu 见到它就把下标当成叶子标题。
    if not flatMenu() then tab.callback = fill end
    fill()
    return tab
end

--- 若不存在则向菜单注入桌面面板 Tab。
---@param menu table|nil
local function injectDesktopTab(menu)
    local tabs = menu and menu.tab_item_table
    if type(tabs) ~= "table" then return end
    for _idx, tab in ipairs(tabs) do
        if tab[DESKTOP_MARKER] then return end
    end
    table.insert(tabs, 1, newTab(DESKTOP_MARKER, DESKTOP_TAB_ICON, populateDesktop))
end

--- 若不存在则注入阅读面板 Tab，并同步当前 ReaderUI。
---@param menu table|nil
local function injectReaderTab(menu)
    if not menu then return end
    local tabs = menu.tab_item_table
    if type(tabs) ~= "table" then return end
    for _idx, tab in ipairs(tabs) do
        if tab[READER_MARKER] then
            tab._book_ui = menu.ui
            return
        end
    end
    table.insert(tabs, 1, newTab(READER_MARKER, READER_TAB_ICON, populateReader, menu.ui))
end

--- 文件管理器抽屉 Tab：设置开启且桌面未显示时回月读桌面；桌面已开时保留原生设置页。
--- remember=false 是必须的：否则下次开菜单会自动落到这个 Tab，立刻又跳桌面。
---@param menu table FileManagerMenu
local function patchDrawerTab(menu)
    -- 同上：给这个 Tab 挂 callback 会让旧式 Menu 的标题变成数字。
    -- 这种设备没有 TouchMenu，切 Tab 回调不会跑，抽屉改道桌面也不成立。
    if flatMenu() then return end
    for _idx, tab in ipairs(menu.tab_item_table or {}) do
        if tab.id == "filemanager_settings" then
            if tab._book_drawer_patched then return end
            tab._book_drawer_patched = true
            tab.remember = false
            local native = tab.callback
            tab.callback = function()
                local plugin = require("desktop").hostPlugin(menu.ui)
                if plugin and not plugin.desktop and ReaderExit.drawerOpensDesktop() then
                    -- switchMenuTab 在回调后还要渲染本 Tab，关菜单推迟到下一 tick。
                    UIManager:nextTick(require("ui.guard").wrap("open desktop", function()
                        menu:onCloseFileManagerMenu()
                        require("desktop").open(plugin)
                    end))
                    return
                end
                if native then native() end
            end
            return
        end
    end
end

--- 只复制到每个菜单项一层：项里可能引用 ui / 控件（有环），不能深拷贝。
local function copyItems(items)
    local copy = {}
    for key, value in pairs(items) do
        local item = value
        if type(value) == "table" then
            item = {}
            for k, v in pairs(value) do item[k] = v end
        end
        copy[key] = item
    end
    return copy
end

--- KOReader 的 MenuSorter 会就地吃掉 menu_items（摘走 KOMenu:menu_buttons、改写顶层项），
--- 但插入物理键盘（翻页器、蓝牙键盘）会把 tab_item_table 置 nil 触发第二次 setUpdateItemTable，
--- 在已排序的表上重排必崩。每次重建前还原成第一次排序前的样子。
---@param menu table FileManagerMenu | ReaderMenu
local function resetMenuItems(menu)
    local items = menu.menu_items
    if items and items["KOMenu:menu_buttons"] then
        menu._book_menu_base = copyItems(items)
        return
    end
    local fresh = copyItems(menu._book_menu_base or {})
    fresh["KOMenu:menu_buttons"] = {}
    menu.menu_items = fresh
end

--- MenuSorter 给没有 sorting_hint 的游离项拼 "NEW: " .. text，text 是函数的第三方菜单项会让整个
--- 菜单（连带下拉面板）崩掉；Menu 渲染还要对 text 调 :gsub，数字同样崩。KOReader 约定动态文字走
--- text_func、静态文字是字符串，这里在排序前纠正（含 sub_item_table 里的子项）。
---@param items table menu_items 或其 sub_item_table
local function fixFunctionText(items)
    for _key, item in pairs(items) do
        if type(item) == "table" then
            if type(item.text) == "function" then
                item.text_func = item.text_func or item.text
                item.text = ""
            elseif type(item.text) == "number" then
                item.text = tostring(item.text)
            end
            if type(item.sub_item_table) == "table" then fixFunctionText(item.sub_item_table) end
        end
    end
end

--- 排序前最后一刻（所有插件的 addToMainMenu 之后）跑一次 fixFunctionText。
---@param menu table FileManagerMenu | ReaderMenu
---@param original function 原 setUpdateItemTable
local function rebuild(menu, original, ...)
    resetMenuItems(menu)
    local widgets = menu.registered_widgets
    local sentinel = { addToMainMenu = function(_self, items) fixFunctionText(items) end }
    if widgets then table.insert(widgets, sentinel) end
    local ok, err = pcall(original, menu, ...)
    if widgets then
        for i = #widgets, 1, -1 do
            if widgets[i] == sentinel then table.remove(widgets, i) break end
        end
    end
    if not ok then error(err, 0) end
end

--- 一次性 patch 文件管理器菜单，注入桌面面板 Tab。
local function installFileManagerMenu()
    local FMMenu = require("apps/filemanager/filemanagermenu")
    if FMMenu._book_desktop_panel_patched then return end
    FMMenu._book_desktop_panel_patched = true
    local original = FMMenu.setUpdateItemTable
    FMMenu.setUpdateItemTable = function(self, ...)
        rebuild(self, original, ...)
        injectDesktopTab(self)
        patchDrawerTab(self)
    end
end

--- 查找指定标记 Tab 的索引。
---@param menu table
---@param marker string
---@return number|nil
local function tabIndex(menu, marker)
    if not menu.tab_item_table and menu.setUpdateItemTable then
        menu:setUpdateItemTable()
    end
    for i, tab in ipairs(menu.tab_item_table or {}) do
        if tab[marker] then return i end
    end
end

--- 一次性 patch 阅读菜单，注入桌面/阅读面板 Tab 与原生设置项。
local function installReaderMenu()
    local ReaderMenu = require("apps/reader/modules/readermenu")
    if ReaderMenu._book_reader_panel_patched then return end
    ReaderMenu._book_reader_panel_patched = true
    -- 顶部 Book 快捷面板与底部原生配置菜单解耦：打开顶部面板时不联动底部菜单；
    -- 底部区域仍由 KOReader 独立的 config tap zone 打开。
    if G_reader_settings:readSetting("show_bottom_menu") == nil then
        G_reader_settings:saveSetting("show_bottom_menu", false)
    end
    local original = ReaderMenu.setUpdateItemTable
    ReaderMenu.setUpdateItemTable = function(self, ...)
        rebuild(self, original, ...)
        NativeSettings.inject(self)
        injectDesktopTab(self)
        injectReaderTab(self)
    end
    local original_show = ReaderMenu.onShowMenu
    ReaderMenu.onShowMenu = function(self, tab_index, ...)
        -- 无论从手势还是上次记忆的 Tab 打开，都直接落到阅读面板 Tab。
        injectDesktopTab(self)
        injectReaderTab(self)
        return original_show(self, tabIndex(self, READER_MARKER) or tab_index, ...)
    end
end

--- 返回当前活跃的 ReaderUI 或 FileManager 菜单。
---@return table|nil
local function activeMenu()
    local reader = require("apps/reader/readerui").instance
    if reader and not reader.tearing_down and reader.menu then return reader.menu end

    local file_manager = require("apps/filemanager/filemanager").instance
    if file_manager and not file_manager.tearing_down and file_manager.menu then
        return file_manager.menu
    end
end

--- 判断菜单是否属于阅读会话。
---@param menu table|nil
---@return boolean
local function isReaderMenu(menu)
    return menu ~= nil and menu.ui ~= nil and menu.ui.document ~= nil
end

--- 切换到指定 Tab，返回是否成功。
---@param menu table
---@param tab_index number|nil
---@param title string|nil flatMenu 时切进面板项用的标题
---@return boolean
local function switchToTab(menu, tab_index, title)
    if not tab_index then return false end
    local opened = menu.menu_container and menu.menu_container[1]
    if opened and opened.switchMenuTab then
        opened:switchMenuTab(tab_index)
        return true
    end
    if not menu.onShowMenu then return false end
    local tab = menu.tab_item_table and menu.tab_item_table[tab_index]
    if flatMenu() and tab and tab._book_fill then tab._book_fill() end
    menu:onShowMenu(tab_index)
    if not flatMenu() then return true end
    -- onShowMenu 不看 tab_index，顶层被收成 "1 ▸"。切进面板项，标题用动作名。
    opened = menu.menu_container and menu.menu_container[1]
    if opened and opened.switchItemTable and tab then
        opened:switchItemTable(title, tab)
    end
    return true
end

---@param mode "desktop"|"reader"
---@return boolean
function Native.show(mode)
    local menu = activeMenu()
    if not menu then return false end
    -- 桌面（FileManager）菜单不注入阅读面板，阅读面板只在阅读菜单里出现。
    if mode == "reader" and not isReaderMenu(menu) then return false end
    if not menu.tab_item_table and menu.setUpdateItemTable then menu:setUpdateItemTable() end
    injectDesktopTab(menu)
    if mode == "reader" then
        injectReaderTab(menu)
        return switchToTab(menu, tabIndex(menu, READER_MARKER), _("阅读快捷面板"))
    end
    return switchToTab(menu, tabIndex(menu, DESKTOP_MARKER), _("桌面快捷面板"))
end

---@param host_ui table|nil
---@param opts table|nil { reader: boolean|nil }
function Native.onCreate(host_ui, opts)
    opts = opts or {}
    patchTouchMenu()
    patchMenuText()
    if opts.reader then
        installReaderMenu()
        if host_ui and host_ui.menu then
            NativeSettings.inject(host_ui.menu)
            injectDesktopTab(host_ui.menu)
            injectReaderTab(host_ui.menu)
        end
        return
    end
    installFileManagerMenu()
    if host_ui and host_ui.menu and not host_ui.document then
        injectDesktopTab(host_ui.menu)
        patchDrawerTab(host_ui.menu)
    end
end

---@type BookQuickPanelNative
return Native
