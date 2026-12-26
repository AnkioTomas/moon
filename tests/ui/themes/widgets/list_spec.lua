--[[--
ui.themes.widgets.list / text_viewer：分页、翻到当前项、单选关窗、多选就地翻转、换项夹页、正文翻页。

@module tests.ui.themes.widgets.list_spec
--]]

local Assert = require("support.assert")
local Kit = require("support.widget_stubs")
Kit.install("paper")

local List = require("ui.themes.widgets.list")
local TextViewer = require("ui.themes.widgets.text_viewer")

local function items(n, checked_at)
    local out = {}
    for i = 1, n do
        out[i] = { text = "项" .. i, value = i, checked = checked_at and i == checked_at or nil }
    end
    return out
end

-- paper：行距 48 + 1px 分割线；800 高减标题栏 57 与翻页条 40 → 每页 14 项。
local picked
local list = List:new{ title = "排序", items = items(30, 20), on_select = function(v) picked = v end }
Assert.eq(list.per_page, 14)
Assert.eq(list:pages(), 3)
Assert.eq(list.page, 2, "翻到 checked 项所在页")
Assert.is_false(list.mask, "全屏列表不画遮罩")
local rows = Kit.taps(list)
Assert.len(rows, 14)
Assert.contains(Kit.texts(list), "2 / 3")
-- 第 20 项在第 2 页第 6 行，按选中样式画、radio 选中。
local marks = Kit.find(list, function(w) return w.text == "radio_button_checked" end)
Assert.len(marks, 1)
local selected = Kit.find(list, function(w) return w.style ~= nil and w.style.bg == 0xFF and w.box_w == 600 end)
Assert.is_true(#selected >= 1)
-- 满屏：面板正好是整屏。
Assert.eq(list[1]:getSize().h, 800)

-- 单选：关窗后回调。
rows[1]:onTapThemeArea()
Assert.eq(Kit.closed[#Kit.closed], list)
Assert.eq(picked, 15)

-- 多列：每页条数 = 列数 × 行数，末页按行补齐，点按仍对应各自的项。
list = List:new{ items = items(40), columns = 2 }
Assert.eq(list.per_page, 28)
Assert.eq(list:pages(), 2)
Assert.len(Kit.taps(list), 28)
list:goPage(2)
Assert.len(Kit.taps(list), 12)

-- 翻页夹到范围内；换成更少的项时停在末页。
list = List:new{ items = items(30) }
Assert.eq(list.page, 1)
list:goPage(99)
Assert.eq(list.page, 3)
list:goPage(0)
Assert.eq(list.page, 1)
list:goPage(3)
list:setItems(items(5))
Assert.eq(list.page, 1)
Assert.len(Kit.taps(list), 5)
Assert.len(Kit.find(list, function(w) return w.icon == "chevron_left" end), 0, "单页不画翻页条")
Assert.len(Kit.find(list, function(w)
    return type(w.text) == "string" and (w.text:match("^radio") or w.text:match("^check_box")) ~= nil
end), 0, "checked 为 nil 不画标记")

-- 多选：点按就地翻转、不关窗、回调 on_toggle；标记换成 checkbox。
local toggled
local multi = { { text = "a", value = "a", checked = false }, { text = "b", value = "b", checked = true } }
list = List:new{ items = multi, multi = true, on_toggle = function(v, c) toggled = { v, c } end }
local closed = #Kit.closed
Kit.taps(list)[1]:onTapThemeArea()
Assert.is_true(multi[1].checked)
Assert.eq(toggled[1], "a")
Assert.is_true(toggled[2])
Assert.eq(#Kit.closed, closed)
Assert.len(Kit.find(list, function(w) return w.text == "check_box" end), 2)

-- 禁用项不可点。
list = List:new{ items = { { text = "a", enabled = false }, { text = "b" } } }
Assert.len(Kit.taps(list), 1)

-- 居中列表：画遮罩，面板宽 = 标准弹窗宽。
list = List:new{ items = items(3), centered = true }
Assert.is_true(list.mask)
Assert.eq(list[1]:getSize().w, 480)

-- 贴着锚点弹出：内容宽取 inner_width（不超过标准宽），每页行数只按锚点上方空间算，面板在锚点之上。
local wide = List:new{ items = items(40), centered = true }
local anchor = { x = 400, y = 600, w = 100, h = 200 }
list = List:new{ items = items(40), centered = true, anchor = anchor, inner_width = 200 }
Assert.eq(list.row_w, 200)
Assert.is_true(list.per_page < wide.per_page, "锚点上方空间小于整屏")
Assert.is_true(list.per_page >= 1)
Assert.is_true(list.panel_y + list[1]:getSize().h <= anchor.y, "面板在锚点上方")
list = List:new{ items = items(3), centered = true, inner_width = 9999 }
Assert.eq(list[1]:getSize().w, 480, "inner_width 不超过标准弹窗宽")
list = List:new{ items = { { text = "a", chevron = true }, { text = "b" } }, centered = true }
Assert.len(Kit.find(list, function(w) return w.text == "chevron_right" or w.icon == "chevron_right" end), 1)

-- 居中分页：末页不满也补成整页高，面板不跳；变矮（换成少项）时连底下窗口一起重画，
-- 否则网纹遮罩下露出旧面板。
list = List:new{ items = items(1), centered = true }
local per_page = list.per_page
list:setItems(items(per_page + 2))
local full_h = list[1]:getSize().h
list:goPage(2)
Assert.len(Kit.taps(list), 2)
Assert.eq(list[1]:getSize().h, full_h, "末页面板与首页同高")
Assert.eq(Kit.dirty[#Kit.dirty].widget, list)
list:setItems(items(1))
Assert.is_true(list[1]:getSize().h < full_h)
Assert.eq(Kit.dirty[#Kit.dirty].widget, "all", "面板变矮重画整屏")

-- 项自带 callback：单选代替 on_select；keep_open 的项不关窗。
local calls, on_select_n = {}, 0
list = List:new{ items = {
    { text = "a", callback = function() calls[#calls + 1] = "a" end },
    { text = "b", keep_open = true, callback = function() calls[#calls + 1] = "b" end },
}, on_select = function() on_select_n = on_select_n + 1 end }
closed = #Kit.closed
Kit.taps(list)[2]:onTapThemeArea()
Assert.eq(#Kit.closed, closed, "keep_open 不关窗")
Kit.taps(list)[1]:onTapThemeArea()
Assert.eq(Kit.closed[#Kit.closed], list)
Assert.eq(table.concat(calls, ","), "b,a")
Assert.eq(on_select_n, 0, "有 callback 不再调 on_select")

-- 多选项的 callback 拿到翻转后的状态，on_toggle 照常。
local got
multi = { { text = "a", value = "a", checked = false, callback = function(c) got = c end } }
list = List:new{ items = multi, multi = true, on_toggle = function(_, c) toggled = c end }
Kit.taps(list)[1]:onTapThemeArea()
Assert.is_true(got)
Assert.is_true(toggled)

-- current：按值选中并翻页，每项画 radio，不改调用方的 items。
local plain = items(30)
list = List:new{ items = plain, current = 20 }
Assert.eq(list.page, 2)
Assert.len(Kit.find(list, function(w) return w.text == "radio_button_checked" end), 1)
Assert.len(Kit.find(list, function(w) return w.text == "radio_button_unchecked" end), 13)
Assert.is_nil(plain[20].checked)

-- 左右滑翻页；上下滑不处理。
list = List:new{ items = items(30) }
list:show()
local function swipe(direction)
    local ges = Kit.tap(1, 1)
    ges.ges, ges.direction = "swipe", direction
    return list:handleEvent(require("ui/event"):new("Gesture", ges))
end
Assert.is_true(swipe("west"))
Assert.eq(list.page, 2)
swipe("east")
Assert.eq(list.page, 1)
Assert.is_true(swipe("north"), "未处理的方向不穿透弹窗")

-- 分栏：底栏占位，每页少一行；切栏换成 on_tab 返回的项并翻到其 checked 项；左上按钮进标题栏。
local left_n = 0
list = List:new{
    items = items(30),
    left_icon = "sync",
    left_callback = function() left_n = left_n + 1 end,
    tabs = { tabs = { { id = "x", text = "X", icon = "home" }, { id = "y", text = "Y", icon = "home" } },
        active = "x", on_tab = function(id) return id == "y" and items(40, 35) or items(30) end },
}
Assert.eq(list.per_page, 13, "底栏 60px 挤掉一行")
Assert.eq(list[1]:getSize().h, 800, "加底栏仍铺满整屏")
local sync = Kit.find(list, function(w) return w.icon == "sync" end)
Assert.len(sync, 1)
sync[1]:onTapThemeButton()
Assert.eq(left_n, 1)
local tab_taps = Kit.taps(list)
tab_taps[#tab_taps]:onTapThemeArea()
Assert.eq(list.tabs.active, "y")
Assert.len(list.items, 40)
Assert.eq(list.page, 3, "翻到第 35 项所在页")

-- 顶部分栏：文字页签在标题下、列表项之上，不占底栏。
list = List:new{
    title = "添加",
    items = items(3),
    tabs = {
        place = "top",
        tabs = { { id = "a", text = "甲" }, { id = "b", text = "乙" } },
        active = "a",
        on_tab = function(id) return id == "b" and items(2) or items(3) end,
    },
}
Assert.eq(list[1]:getSize().h, 800, "顶部分栏仍铺满整屏")
Assert.is_true(list.per_page >= 13, "文字页签比底栏矮，不按底栏 60px 扣行")
local texts = Kit.texts(list)
local at_tab, at_row
for i, text in ipairs(texts) do
    if text == "甲" then at_tab = i end
    if text == "项1" then at_row = i end
end
Assert.is_true(at_tab and at_row and at_tab < at_row, "分类在组件名上面")
local top_taps = Kit.taps(list)
top_taps[1]:onTapThemeArea()
Assert.eq(list.tabs.active, "a", "点当前页签不切")
top_taps[2]:onTapThemeArea()
Assert.eq(list.tabs.active, "b")
Assert.len(list.items, 2)

-- 九个两字分类（全部 + 七类 + 扩展）不得画出屏幕。
local wide = {}
for i = 1, 9 do wide[i] = { id = tostring(i), text = "全部" } end
list = List:new{
    title = "添加",
    items = items(1),
    tabs = { place = "top", tabs = wide, active = "1", on_tab = function() return items(1) end },
}
local too_wide = Kit.find(list, function(w)
    return w.getSize and w:getSize().w > list.dimen.w
end)
Assert.len(too_wide, 0, "顶部分类超出屏幕宽")

local long = {}
for i = 1, 8 do long[i] = { id = tostring(i), text = "这是一个很长的分类名" .. i } end
list = List:new{
    title = "添加",
    items = items(1),
    tabs = { place = "top", tabs = long, active = "1", on_tab = function() return items(1) end },
}
too_wide = Kit.find(list, function(w)
    return w.getSize and w:getSize().w > list.dimen.w
end)
Assert.len(too_wide, 0, "分页后的分类不得画出屏幕")
Assert.contains(Kit.texts(list), "这是一个很长的分类名1")
Assert.is_nil(table.concat(Kit.texts(list), "\n"):find("这是一个很长的分类名8", 1, true), "第一页不放最后一项")
local right = Kit.find(list, function(w) return w.icon == "chevron_right" and w.onTapThemeButton end)
local left = Kit.find(list, function(w) return w.icon == "chevron_left" and w.onTapThemeButton end)
Assert.len(right, 1)
Assert.len(left, 1)
Assert.is_false(left[1].enabled, "第一页左翻页不可用")
right[1]:onTapThemeButton()
local after = table.concat(Kit.texts(list), "\n")
Assert.is_nil(after:find("这是一个很长的分类名1", 1, true))
Assert.is_true(after:find("这是一个很长的分类名8", 1, true) == nil, "一页翻不完")
Assert.is_true(Kit.find(list, function(w) return w.icon == "chevron_left" and w.onTapThemeButton end)[1].enabled)
for _i = 1, 6 do
    local next_btn = Kit.find(list, function(w) return w.icon == "chevron_right" and w.enabled end)
    if #next_btn == 0 then break end
    next_btn[1]:onTapThemeButton()
end
Assert.contains(Kit.texts(list), "这是一个很长的分类名8")
Assert.is_false(Kit.find(list, function(w) return w.icon == "chevron_right" and w.onTapThemeButton end)[1].enabled)

-- 放得下的短分类不画翻页按钮。
local short = {}
for i = 1, 9 do short[i] = { id = tostring(i), text = "甲" .. i } end
list = List:new{
    title = "添加",
    items = items(1),
    tabs = { place = "top", tabs = short, active = "1", on_tab = function() return items(1) end },
}
Assert.len(Kit.find(list, function(w) return w.icon == "chevron_left" end), 0)

-- 带副标题的行按双行高度算 per_page，避免底行和翻页条被顶出屏幕。
local sub_items = {}
for i = 1, 30 do
    sub_items[i] = { text = "文件" .. i, subtitle = "设备存储 · 2026-11-24 12:00", checked = false }
end
local sub_list = List:new{ title = "诊断文件", items = sub_items, multi = true }
Assert.is_true(sub_list.per_page < 14, "双行高度每页应少于单行 14 项")
Assert.eq(sub_list[1]:getSize().h, 800, "含副标题的列表面板不得溢出整屏高度")
local sub_group = sub_list[1][1]
local children_h = 0
for i = 1, #sub_group do
    children_h = children_h + sub_group[i]:getSize().h
end
Assert.is_true(children_h <= 800, "标题栏 + 双行内容 + 翻页条总高不得超过屏高")

-- 嵌进别的窗口：按给定尺寸布局，刷新打到宿主窗口；点击范围跟着绘制位置走。
local host = {}
list = List:new{ items = items(30), width = 300, height = 400, show_parent = host }
Assert.eq(list[1]:getSize().w, 300)
Assert.eq(list[1]:getSize().h, 400)
list:goPage(2)
Assert.eq(Kit.dirty[#Kit.dirty].widget, host)
list:paintTo(Kit.canvas(), 50, 60)
Assert.eq(list.dimen.x, 50)
Assert.eq(list.dimen.y, 60)

-- 文本查看：正文区按可见行分页，翻页夹到 [1, pages]。
local viewer = TextViewer:new{ title = "日志", text = string.rep("字", 2000) }
Assert.eq(viewer.body:getAllLineCount(), 600)
Assert.eq(viewer.pages, math.ceil(600 / viewer.body:getVisLineCount()))
Assert.is_true(viewer.pages > 1)
viewer:turn(1)
Assert.eq(viewer.page, 2)
Assert.eq(viewer.body.scrolled, 1)
for _ = 1, 20 do viewer:turn(1) end
Assert.eq(viewer.page, viewer.pages)
viewer:turn(-1)
Assert.eq(viewer.page, viewer.pages - 1)
Assert.contains(Kit.texts(viewer), (viewer.pages - 1) .. " / " .. viewer.pages)
Kit.buttons(viewer)[1]:onTapThemeButton()
Assert.eq(Kit.closed[#Kit.closed], viewer, "右上角关闭")

local installed
viewer = TextViewer:new{
    title = "日志",
    text = "短",
    buttons = {
        { text = "稍后" },
        { text = "安装", callback = function() installed = true end },
    },
}
local install = Kit.find(viewer, function(w) return w.text == "安装" and w.onTapThemeButton end)[1]
install:onTapThemeButton()
Assert.is_true(installed)

-- 标题左侧图标；换内容可停在末页（对话往后追加），缺省回第一页。
local removed
viewer = TextViewer:new{ title = "李善德", text = "短", left_icon = "delete", left_callback = function() removed = true end }
Kit.find(viewer, function(w) return w.icon == "delete" and w.onTapThemeButton end)[1]:onTapThemeButton()
Assert.is_true(removed)
viewer:setContent{ text = string.rep("字", 2000), to_end = true }
Assert.is_true(viewer.pages > 1)
Assert.eq(viewer.page, viewer.pages)
Assert.eq(viewer.body.scrolled, viewer.pages - 1, "正文跟着页码滚到底")
viewer:setContent{ text = string.rep("字", 2000) }
Assert.eq(viewer.page, 1)
Assert.is_nil(viewer.body.scrolled)

return true
