--[[-- 阅读页独立原生图标 Tab 的离线用例。 --]]

local Assert = require("support.assert")

package.preload["l10n"] = function() return { apply = function() end } end
package.preload["gettext"] = function() return function(value) return value end end
package.preload["logger"] = function() return { err = function() end } end
package.preload["device"] = function()
    return {
        isTouchDevice = function() return false end,
        -- 有方向键仍走 TouchMenu。无方向键的旧菜单见 flat_menu_spec。
        hasDPad = function() return true end,
    }
end
package.preload["ui/uimanager"] = function()
    return { show = function() end, setDirty = function() end, isWidgetShown = function() return true end }
end
package.preload["features.lockscreen"] = function()
    return { refresh = function() end }
end
package.preload["utils.settings"] = function()
    return {
        get = function()
            return { book_xray_show_marks = true }
        end,
        save = function() end,
    }
end

local native_updates, native_closes = 0, 0
local TouchMenu = { dimen = { h = 0 } }
function TouchMenu:updateItems() native_updates = native_updates + 1 end
function TouchMenu:onCloseWidget() native_closes = native_closes + 1 end
package.preload["ui/widget/menu"] = function() return { getMenuText = function(item) return item.text end } end
package.preload["ui/widget/touchmenu"] = function() return TouchMenu end

local executed, action_ui, refreshed = {}, nil, 0
package.preload["features.panel.reader"] = function()
    return {
        actions = function()
            return {
                { id = "toc", title = "目录", icon = "menu_book", enabled = true },
                { id = "sync", title = "同步", icon = "cloud_sync", enabled = true },
            }
        end,
        executeAction = function(id, ui, opts)
            executed[#executed + 1] = id
            action_ui = ui
            opts.refresh()
            return true
        end,
    }
end
package.preload["features.panel.desktop"] = function()
    return {
        menuActions = function()
            return {{ id = "night", title = "夜间模式", active = true }}
        end,
        executeAction = function() return true end,
    }
end

local ReaderMenu = {}
function ReaderMenu:setUpdateItemTable()
    if self.menu_items then
        -- 模拟 MenuSorter：排序会摘走 KOMenu:menu_buttons，二次排序必崩
        assert(self.menu_items["KOMenu:menu_buttons"], "menu_items 已被排序过")
        self.menu_items["KOMenu:menu_buttons"] = nil
        for _idx, widget in ipairs(self.registered_widgets or {}) do widget:addToMainMenu(self.menu_items) end
    end
    self.tab_item_table = {
        { id = "navi", icon = "appbar.navigation" },
        { id = "setting", icon = "appbar.settings", { id = "status_bar" } },
    }
end
package.preload["apps/reader/modules/readermenu"] = function() return ReaderMenu end

local previous_settings = _G.G_reader_settings
_G.G_reader_settings = {
    readSetting = function() return false end,
    saveSetting = function() end,
}

local ui = {
    dialog = {},
    document = {},
    font = { font_face = "Book Sans", onSetFont = function() end },
}
local Native = require("features.panel.native")
Native.onCreate(ui, { reader = true })
Native.onCreate(ui, { reader = true })
Assert.is_true(TouchMenu._book_panel_patched)
Assert.is_true(ReaderMenu._book_reader_panel_patched)
TouchMenu:updateItems()
Assert.eq(native_updates, 1)

local menu = setmetatable({ ui = ui }, { __index = ReaderMenu })
menu:setUpdateItemTable()
Assert.len(menu.tab_item_table, 4)
local tab = menu.tab_item_table[1]
Assert.is_true(tab._book_reader_panel)
Assert.eq(tab.icon, "appbar.pageview")
Assert.len(tab, 2)
Assert.is_true(menu.tab_item_table[2]._book_quick_panel)

local setting = menu.tab_item_table[4]
Assert.eq(setting.id, "setting")
Assert.eq(setting[1].id, "book_reader_save_default")
Assert.eq(setting[2].id, "status_bar")

tab.callback()
tab[2].callback({
    updateItems = function() refreshed = refreshed + 1 end,
    closeMenu = function() end,
})
Assert.eq(executed[1], "sync")
Assert.eq(action_ui, ui)
Assert.eq(refreshed, 1)

-- 编辑态挂在复用的 tab 表上：点遮罩 / 返回键关菜单（不经面板 close 回调）也要清掉，下次打开不能还在编辑。
tab._book_panel_editing = true
menu.tab_item_table[2]._book_panel_editing = true
TouchMenu.onCloseWidget({ tab_item_table = menu.tab_item_table })
Assert.is_nil(tab._book_panel_editing)
Assert.is_nil(menu.tab_item_table[2]._book_panel_editing)
Assert.eq(native_closes, 1, "原生 onCloseWidget 照常执行")

-- 物理键盘接入会把 tab_item_table 置 nil，第二次重建不能在已排序的 menu_items 上重排。
local kb_menu = setmetatable({
    ui = ui,
    menu_items = { ["KOMenu:menu_buttons"] = {}, setting = { icon = "appbar.settings" } },
}, { __index = ReaderMenu })
kb_menu.registered_widgets = {
    { addToMainMenu = function(_w, items) items.third_party = { text = function() return "动态" end }
        items.numeric = { text = 42, sub_item_table = { { text = 7 } } } end },
}
kb_menu:setUpdateItemTable()
Assert.eq(type(kb_menu.menu_items.third_party.text), "string", "函数型 text 改走 text_func")
Assert.eq(kb_menu.menu_items.third_party.text_func(), "动态")
Assert.eq(kb_menu.menu_items.numeric.text, "42", "数字 text 转字符串")
Assert.eq(kb_menu.menu_items.numeric.sub_item_table[1].text, "7")
Assert.len(kb_menu.registered_widgets, 1, "哨兵用完即撤")
kb_menu.tab_item_table = nil
kb_menu:setUpdateItemTable()
Assert.len(kb_menu.tab_item_table, 4)
Assert.eq(kb_menu.menu_items.setting.icon, "appbar.settings")

local first_menu_patch = ReaderMenu.setUpdateItemTable
Native.onCreate(ui, { reader = true })
Assert.eq(ReaderMenu.setUpdateItemTable, first_menu_patch)

local shown_tab
function menu:onShowMenu(index) shown_tab = index end
package.preload["apps/reader/readerui"] = function()
    return { instance = { menu = menu, tearing_down = false } }
end
Assert.is_true(require("features.panel.native").show("reader"))
Assert.eq(shown_tab, 1)

_G.G_reader_settings = previous_settings
