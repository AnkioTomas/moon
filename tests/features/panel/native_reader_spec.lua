--[[-- 原生阅读菜单注入：缺省 Tab 打开时正确解析快捷面板 Tab。 --]]

local Assert = require("support.assert")

package.preload["l10n"] = function() return { apply = function() end } end
package.preload["gettext"] = function() return function(value) return value end end
package.preload["logger"] = function() return { err = function() end } end
package.preload["device"] = function() return { isTouchDevice = function() return true end } end
package.preload["ui/uimanager"] = function() return { show = function() end, setDirty = function() end } end
package.preload["features.panel.desktop"] = function() return { menuActions = function() return {} end } end
package.preload["features.panel.reader"] = function() return { actions = function() return {} end } end

local TouchMenu = {}
function TouchMenu:updateItems() end
function TouchMenu:switchMenuTab(_tab_num) end
package.preload["ui/widget/menu"] = function() return { getMenuText = function(item) return item.text end } end
package.preload["ui/widget/touchmenu"] = function() return TouchMenu end

local ReaderMenu = {}
function ReaderMenu:setUpdateItemTable()
    self.tab_item_table = self.tab_item_table or {}
end
function ReaderMenu:onShowMenu(tab_index)
    self.shown_tab = tab_index
end
package.preload["apps/reader/modules/readermenu"] = function() return ReaderMenu end
package.preload["apps/reader/modules/readerconfig"] = function() return nil end

local previous_settings = _G.G_reader_settings
local saved = {}
_G.G_reader_settings = {
    readSetting = function() return nil end,
    saveSetting = function(_, key, value) saved[key] = value end,
}

local Native = require("features.panel.native")
Native.onCreate({}, { reader = true })
Assert.eq(saved.show_bottom_menu, false)

ReaderMenu:onShowMenu(nil)
Assert.eq(ReaderMenu.shown_tab, 1)
-- 即使上次记住/手势指定了其他 Tab，也强制落到阅读面板 Tab。
ReaderMenu:onShowMenu(3)
Assert.eq(ReaderMenu.shown_tab, 1)

_G.G_reader_settings = previous_settings
