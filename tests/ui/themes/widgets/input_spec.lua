--[[--
ui.themes.widgets.input：贴顶面板、焦点切换换键盘改描边、点外面先收键盘、按字段顺序回传文本。

@module tests.ui.themes.widgets.input_spec
--]]

local Assert = require("support.assert")
local Kit = require("support.widget_stubs")
Kit.install("soft")

local Input = require("ui.themes.widgets.input")

local plain = Input:new{ fields = { { text = "" } } }
local header = require("ui/widget/verticalspan"):new{ width = 64 }
local with_header = Input:new{ header_widget = header, fields = { { text = "" } } }
Assert.len(Kit.find(with_header, function(w) return w == header end), 1)
Assert.is_true(with_header.field_bottoms[1] >= plain.field_bottoms[1] + 64,
    "验证码图片占据正文高度，输入框与键盘避让必须计入它")
with_header:onShow()
Assert.is_true(with_header.panel_y + with_header.field_bottoms[1]
    <= Kit.SCREEN_H - with_header.inputs[1]:getKeyboardDimen().h)

-- 屋檐让位会在面板和正文之间再包一层。底边必须算得出来，并且把让出来的高度算进去。
local Modal = require("ui.themes.widgets.modal")
local orig_set = Modal.setPanel
function Modal:setPanel(panel)
    local VerticalSpan = require("ui/widget/verticalspan")
    local VerticalGroup = require("ui/widget/verticalgroup")
    panel[1] = VerticalGroup:new{
        align = "center",
        VerticalSpan:new{ width = 40 },
        panel[1],
    }
    panel.box_h = (panel.box_h or 0) + 40
    if panel.dimen then panel.dimen.h = panel.dimen.h + 40 end
    orig_set(self, panel)
end
local wrapped = Input:new{ fields = { { text = "" } } }
Modal.setPanel = orig_set
Assert.eq(type(wrapped.field_bottoms[1]), "number")
Assert.is_true(wrapped.field_bottoms[1] >= plain.field_bottoms[1] + 40,
    "屋檐让位把输入框往下顶，键盘避让要跟着下移")

local accepted
local validated = Input:new{
    fields = { { text = "" } },
    validate = function(value) return value == "1234" end,
    callback = function(value) accepted = value end,
}
validated:onShow()
local previous_closed = #Kit.closed
validated:confirm()
Assert.eq(#Kit.closed, previous_closed)
Assert.is_nil(accepted)
Assert.is_true(validated.inputs[1].kb, "校验失败保留输入与键盘")
validated.inputs[1].text = "1234"
validated:confirm()
Assert.eq(accepted, "1234")
Assert.is_false(validated.inputs[1].kb)
local asynchronous = Input:new{
    fields = { { text = "验证码" } }, keep_open = true,
    callback = function(value) accepted = value end,
}
previous_closed = #Kit.closed
asynchronous:confirm()
Assert.eq(accepted, "验证码")
Assert.eq(#Kit.closed, previous_closed, "异步验证失败或取消时仍能继续编辑原字段")
asynchronous:close()

local got, cancelled
local dialog = Input:new{
    title = "登录",
    fields = {
        { label = "账号", text = "ankio" },
        { label = "密码", text_type = "password", height = 60 },
    },
    callback = function(...) got = { ... } end,
    cancel_callback = function() cancelled = true end,
}
local a, b = dialog.inputs[1], dialog.inputs[2]
-- 键盘窗口在栈顶时，按钮 / 字段 / 面板外的点按要靠这个标记才转到弹窗。
Assert.is_true(dialog.is_always_active)
Assert.is_true(a.focused)
Assert.is_false(b.focused)
Assert.eq(b.text_type, "password")
Assert.eq(b.height, 60)
Assert.is_true(b.scroll)
Assert.eq(a.parent, dialog)
-- 有方向键的设备（含模拟器）点字段后 InputText 会调 parent:getFocusableWidgetXY，缺了即抛错。
Assert.is_nil(dialog:getFocusableWidgetXY(a))
-- soft 控件无边，输入框仍至少描 1px、底色用页面色（InputText 文本区是白底）。
Assert.eq(dialog.frames[1].style.border, 1)
Assert.eq(dialog.frames[1].style.bg, 0xFF)
Assert.eq(dialog.frames[1].style.border_color, 0x00)
Assert.eq(dialog.frames[1].style.radius, 16, "输入框用对话框圆角，不套胶囊")
Assert.eq(dialog.frames[2].style.radius, 16, "多行同样，高度仍由字段决定")
Assert.eq(dialog.frames[2].style.border_color, 0x99)

-- 贴顶给键盘让位。
dialog:paintTo(Kit.canvas(), 0, 0)
Assert.eq(dialog.panel_y, 16)

-- 上屏弹第一个字段的键盘。
dialog:onShow()
Assert.is_true(a.kb)

-- 点第二个字段：旧字段失焦收键盘，新字段聚焦弹键盘，描边跟着换。
dialog:onSwitchFocus(b)
Assert.is_false(a.focused)
Assert.is_false(a.kb)
Assert.is_true(b.focused)
Assert.is_true(b.kb)
Assert.eq(dialog.focus_idx, 2)
Assert.eq(dialog.frames[1].style.border_color, 0x99)
Assert.eq(dialog.frames[2].style.border_color, 0x00)
-- 再点已聚焦字段：只把键盘弹回来。
b.kb = false
dialog:onSwitchFocus(b)
Assert.is_true(b.kb)
Assert.eq(dialog.focus_idx, 2)
-- 纯按键设备：字段框也是焦点项，中心键激活即切到该字段（触屏点按仍归 InputText）。
require("ui.focus").activate(dialog.frames[1])
Assert.eq(dialog.focus_idx, 1)
Assert.is_true(a.focused)
require("ui.focus").activate(dialog.frames[2])
Assert.eq(dialog.focus_idx, 2)

-- 点面板外：键盘开着先收键盘不关窗；再点才等同取消。
local closed = #Kit.closed
Assert.is_true(dialog:onTapModal(nil, Kit.tap(1, 790)))
Assert.is_false(b.kb)
Assert.eq(#Kit.closed, closed)
Assert.is_nil(cancelled)
dialog:onTapModal(nil, Kit.tap(1, 790))
Assert.is_true(cancelled)
Assert.eq(Kit.closed[#Kit.closed], dialog)

-- 键盘挡住焦点字段：整块上移到焦点字段底边落在键盘上方；收键盘回到贴顶。
dialog = Input:new{ fields = { { text = "1" }, { text = "2" }, { text = "3" }, { text = "4" } } }
local kb_top = Kit.SCREEN_H - 760
for _i, it in ipairs(dialog.inputs) do it.kb_h = 760 end
dialog:onShow()
Assert.is_true(dialog.panel_y + dialog.field_bottoms[1] <= kb_top)
Assert.is_true(dialog.panel_y < 16)
local last = dialog.inputs[4]
dialog:onSwitchFocus(last)
Assert.is_true(dialog.panel_y + dialog.field_bottoms[4] <= kb_top)
Assert.is_true(dialog.panel_y + dialog.field_bottoms[4] > kb_top - 40, "只上移到刚好露出")
dialog:onTapModal(nil, Kit.tap(1, 790))
Assert.eq(dialog.panel_y, 16)
last.kb_h = 100
last:onShowKeyboard()
dialog:onKeyboardClosed()
Assert.eq(dialog.panel_y, 16, "键盘矮、不挡字段时保持贴顶")

-- 确定：按字段顺序回传当前文本；关窗收起全部键盘。
dialog = Input:new{ fields = { { text = "x" }, { text = "y" } }, callback = function(...) got = { ... } end }
dialog.inputs[1].text = "改过"
dialog:onShow()
Kit.buttons(dialog)[2]:onTapThemeButton()
Assert.eq(got[1], "改过")
Assert.eq(got[2], "y")
Assert.is_false(dialog.inputs[1].kb)

-- actions：插在取消与确定之间，收当前文本，不关窗。
local probed
dialog = Input:new{
    fields = { { text = "Shanghai" } },
    actions = { { text = "测试", callback = function(city) probed = city end } },
    callback = function() end,
}
closed = #Kit.closed
local row = Kit.buttons(dialog)
Assert.len(row, 3)
dialog.inputs[1].text = "Tokyo"
row[2]:onTapThemeButton()
Assert.eq(probed, "Tokyo")
Assert.eq(#Kit.closed, closed, "action 不关窗")

-- 键盘是独立顶层窗口，未接住的点按仍交给所属输入弹窗，不交给被覆盖的其它弹窗。
local UIManager = require("ui/uimanager")
local Event = require("ui/event")
local WindowInput = require("ui.input")
local searched
dialog = Input:new{
    title = "搜索",
    fields = { { text = "书名" } },
    callback = function(text) searched = text end,
}
dialog:show()
dialog:paintTo(Kit.canvas(), 0, 0)
local input = dialog.inputs[1]
local keyboard = { inputbox = input }
input.keyboard = keyboard
UIManager:show(keyboard)
Assert.is_true(WindowInput.isTop(dialog))
local other = Input:new{ fields = { { text = "其它" } } }
Assert.is_false(WindowInput.isTop(other), "只放行键盘所属弹窗")
local overlay = {}
UIManager:show(overlay)
Assert.is_false(WindowInput.isTop(dialog), "其它窗口盖住键盘时仍隔离输入")
UIManager:close(overlay)
local confirm = Kit.buttons(dialog)[2]
local tap = Kit.tap(confirm.dimen.x + 1, confirm.dimen.y + 1)
tap.ges = "tap"
Assert.is_true(dialog:handleEvent(Event:new("Gesture", tap)))
Assert.eq(searched, "书名", "键盘显示时一次点按即可提交搜索")
Assert.eq(Kit.closed[#Kit.closed], dialog)
UIManager:close(keyboard)

local function tapAt(x, y)
    local ges = Kit.tap(x, y)
    ges.ges = "tap"
    return Event:new("Gesture", ges)
end

cancelled, probed = false, nil
dialog = Input:new{
    fields = { { text = "当前文本" } },
    actions = { { text = "测试", callback = function(text) probed = text end } },
    cancel_callback = function() cancelled = true end,
}
dialog:show()
dialog:onShow()
dialog:paintTo(Kit.canvas(), 0, 0)
input = dialog.inputs[1]
keyboard = { inputbox = input }
input.keyboard = keyboard
UIManager:show(keyboard)
row = Kit.buttons(dialog)
Assert.is_true(dialog:handleEvent(tapAt(row[2].dimen.x + 1, row[2].dimen.y + 1)))
Assert.eq(probed, "当前文本", "键盘显示时附加操作也能响应")
Assert.is_false(cancelled)
Assert.is_true(dialog:handleEvent(tapAt(1, 790)))
Assert.is_false(input.kb, "点面板外先收键盘，不误关输入弹窗")
Assert.is_false(cancelled)
UIManager:close(keyboard)
input:onShowKeyboard()
UIManager:show(keyboard)
Assert.is_true(dialog:handleEvent(tapAt(row[1].dimen.x + 1, row[1].dimen.y + 1)))
Assert.is_true(cancelled, "键盘显示时取消按钮能响应")
Assert.is_false(input.kb)
UIManager:close(keyboard)

return true
