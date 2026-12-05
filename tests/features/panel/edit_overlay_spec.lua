--[[-- features.panel.edit_overlay 离线用例。 --]]

local Assert = require("support.assert")
local Kit = require("support.widget_stubs")
local Themed = require("support.theme_stubs")

Kit.install()
Themed.install()

local Edit = require("features.panel.edit_overlay")

local moves, disables = {}, {}
local overlay = Edit.wrap({ id = "night" }, {
    id = "night",
    width = 80,
    height = 64,
    index = 2,
    count = 3,
}, {
    on_move = function(id, delta) moves[#moves + 1] = { id = id, delta = delta } end,
    on_disable = function(id) disables[#disables + 1] = id end,
})
Assert.eq(#overlay, 3)

local tools = Kit.buttons(overlay[3])
Assert.len(tools, 3)
Assert.eq(tools[1].icon, "delete")
Assert.eq(tools[2].icon, "chevron_left")
Assert.eq(tools[3].icon, "chevron_right")
tools[1]:onTapThemeButton()
Assert.eq(disables[1], "night")
tools[2]:onTapThemeButton()
tools[3]:onTapThemeButton()
Assert.eq(moves[1].id, "night")
Assert.eq(moves[1].delta, -1)
Assert.eq(moves[2].delta, 1)

-- 编辑遮罩吞普通滑动，但斜向滑动（KOReader 截图手势，direction=northeast 等）放行。
local shield = overlay[2]
Assert.is_true(shield:onPanelEditShieldSwipe(nil, { direction = "west" }))
Assert.is_false(shield:onPanelEditShieldSwipe(nil, { direction = "northeast" }))

-- 仅一项时仍可停用，不可移动
local lone_moved, lone_disabled = false, false
local lone = Edit.wrap({ id = "wifi" }, {
    id = "wifi", width = 80, height = 64, index = 1, count = 1,
}, {
    on_move = function() lone_moved = true end,
    on_disable = function() lone_disabled = true end,
})
for _, b in ipairs(Kit.buttons(lone[3])) do
    b:onTapThemeButton()
end
Assert.is_true(lone_moved == false)
Assert.is_true(lone_disabled)

-- 单分组 / 无分组：居中列表。
local picked
Edit.showAddDialog({ { id = "wifi", title = "WiFi" } }, function(id) picked = id end)
local list = Themed.last("list")
Assert.is_true(list.shown)
Assert.eq(list.title, "添加动作")
Assert.is_true(list.centered)
Assert.is_nil(list.tabs)
Assert.eq(list.items[1].text, "WiFi")
list.on_select(list.items[1].value)
Assert.eq(picked, "wifi")

Edit.showAddDialog({}, function() end)
list = Themed.last("list")
Assert.eq(list.items[1].text, "没有可添加的动作")
Assert.is_true(list.items[1].enabled == false)

local plugin_picked
local only_plugin = {
    rows = function() return { { text = "第三方动作", value = "entry-1" } } end,
    on_pick = function(entry) plugin_picked = entry end,
}
Edit.showAddDialog({}, function() end, only_plugin)
list = Themed.last("list")
Assert.eq(list.items[1].text, "第三方动作")
list.on_select(list.items[1].value, list.items[1])
Assert.eq(plugin_picked, "entry-1")

-- 多个分组：带页签的列表；插件入口单开「其他」页，不混进各组。
do
    local got, plugin = nil, nil
    Edit.showAddDialog({
        { id = "wifi", title = "WiFi", category = "系统" },
        { id = "xray", title = "X-Ray", category = "标注", hint = "查看人物" },
    }, function(id) got = id end, {
        rows = function() return { { text = "第三方动作", value = "entry-2" } } end,
        on_pick = function(entry) plugin = entry end,
    })
    local list = Themed.last("list")
    Assert.eq(#list.tabs.tabs, 4)
    Assert.eq(list.tabs.tabs[1].id, "all")
    Assert.len(list.items, 2)
    local rows = list.tabs.on_tab("标注")
    Assert.len(rows, 1)
    Assert.eq(rows[1].subtitle, "查看人物")
    list.on_select(rows[1].value)
    Assert.eq(got, "xray")
    local other = list.tabs.on_tab(list.tabs.tabs[4].id)
    Assert.eq(other[1].text, "第三方动作")
    list.on_select(other[1].value, other[1])
    Assert.eq(plugin, "entry-2")
    Assert.eq(got, "xray", "插件入口不走 on_pick")
end

return true
