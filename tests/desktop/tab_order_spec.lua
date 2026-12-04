--[[--
底栏顺序：按记的 key 排；没记的跟在后面保持原顺序；拓展格子按 owner 成组。
@module tests.desktop.tab_order_spec
--]]
local Assert = require("support.assert")
local Kit = require("support.widget_stubs")
Kit.install("paper")

local TabOrder = require("desktop.tab_order")

local function ids(tabs)
    local out = {}
    for _, t in ipairs(tabs) do out[#out + 1] = t.id end
    return table.concat(out, ",")
end

local tabs = {
    { id = "home" }, { id = "library" },
    { id = "ext:a", owner = "ext" }, { id = "ext:b", owner = "ext" },
    { id = "settings" },
}

Kit.sections.desktop = { tab_order = {} }
Assert.eq(ids(TabOrder.sort(tabs)), "home,library,ext:a,ext:b,settings")

Kit.sections.desktop = { tab_order = { "settings", "ext:b", "home" } }
Assert.eq(ids(TabOrder.sort(tabs)), "settings,ext:b,home,library,ext:a")

Kit.sections.desktop = { tab_order = {} }
Assert.is_true(TabOrder.move(tabs, tabs[2], -1))
Assert.eq(table.concat(Kit.sections.desktop.tab_order, ","), "library,home,ext:a,ext:b,settings")
Assert.is_false(TabOrder.move(tabs, tabs[1], -1))
Assert.is_true(TabOrder.move(tabs, tabs[3], 1))
Assert.eq(table.concat(Kit.sections.desktop.tab_order, ","), "home,library,ext:b,ext:a,settings")
