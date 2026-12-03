--[[-- 无触摸、无方向键：旧式 Menu 把 Tab 下标当成标题。
面板 Tab 不能挂 callback，打开后要切到字符串标题的动作列表。
--]]

local Assert = require("support.assert")

package.preload["l10n"] = function() return { apply = function() end } end
package.preload["gettext"] = function() return function(value) return value end end
package.preload["logger"] = function() return { err = function() end } end
package.preload["device"] = function()
    return {
        isTouchDevice = function() return false end,
        hasDPad = function() return false end,
    }
end
package.preload["ui/uimanager"] = function()
    return {
        show = function() end,
        setDirty = function() end,
        nextTick = function(_, fn) fn() end,
        isWidgetShown = function() return true end,
    }
end
package.preload["utils.settings"] = function()
    return { get = function() return {} end }
end
package.preload["menu"] = function()
    return { openOnStart = function() return false end }
end
local Menu = { getMenuText = function(item) return item.text_func and item.text_func() or item.text end }
package.preload["ui/widget/menu"] = function() return Menu end
package.preload["ui/widget/touchmenu"] = function()
    return { updateItems = function() end }
end

local executed = {}
package.preload["features.panel.desktop"] = function()
    return {
        menuActions = function()
            return {
                { id = "night", title = "夜间模式" },
                { id = "power", title = "电源" },
            }
        end,
        executeAction = function(id, opts)
            executed[#executed + 1] = id
            opts.close()
            opts.refresh()
        end,
    }
end

local FileManagerMenu = {}
function FileManagerMenu:setUpdateItemTable()
    self.tab_item_table = {
        { id = "filemanager_settings", icon = "appbar.filebrowser" },
    }
end
package.preload["apps/filemanager/filemanagermenu"] = function() return FileManagerMenu end
package.preload["apps/reader/modules/readermenu"] = function()
    return { setUpdateItemTable = function() end }
end
package.preload["apps/reader/readerui"] = function() return { instance = nil } end

local shown
local menu = setmetatable({}, { __index = FileManagerMenu })
function menu:onShowMenu()
    self.menu_container = {
        {
            switchItemTable = function(_, title, items)
                shown = { title = title, items = items }
            end,
        },
    }
end
package.preload["apps/filemanager/filemanager"] = function()
    return { instance = { menu = menu } }
end

local Native = require("features.panel.native")
Native.onCreate()
menu:setUpdateItemTable()

-- 标题来自数组下标或第三方 text_func 的数字，渲染前统一成字符串（Menu 会对它 gsub）。
Assert.eq(Menu.getMenuText({ text = 3 }), "3")
Assert.eq(Menu.getMenuText({ text_func = function() return 42 end }), "42")
Assert.eq(Menu.getMenuText({ text = "书" }), "书")

local panel = menu.tab_item_table[1]
local drawer = menu.tab_item_table[2]
Assert.is_true(panel._book_quick_panel)
Assert.is_nil(panel.callback)
Assert.eq(type(panel._book_fill), "function")
Assert.eq(panel[1].text, "夜间模式")
Assert.eq(panel[2].text, "电源")
-- 抽屉 Tab 也不许被我们挂上 callback，否则它自己又是一个数字标题。
Assert.eq(drawer.id, "filemanager_settings")
Assert.is_nil(drawer.callback)

-- 复刻 Menu.itemTableFromTouchMenu 的标题规则：有 callback 时标题保持为数字下标。
for index, tab in ipairs(menu.tab_item_table) do
    local text = index
    if tab.callback == nil then text = string.format("%s ▸", text) end
    Assert.eq(type(text), "string")
    Assert.eq(text:gsub("\n", " "), text)
end

Assert.is_true(Native.show("desktop"))
Assert.eq(shown.title, "桌面快捷面板")
Assert.eq(shown.items[1].text, "夜间模式")
Assert.eq(shown.items[2].text, "电源")
shown.items[1].text:gsub("\n", " ")
-- 旧式 Menu 调 callback() 不传菜单。关和刷必须能空转。
shown.items[1].callback()
Assert.eq(executed[1], "night")
