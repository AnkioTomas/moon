--[[--
主题输入框（替代 InputDialog / MultiInputDialog）：一个或多个输入字段 + 取消 / 确定。
面板贴顶，给虚拟键盘让位；字段多到焦点字段会落进键盘时整块上移，收键盘后回到贴顶。

  +-------------------------+
  | 标题                    |
  | 账号                    |   label 可选
  | [ ankio              ]  |   焦点字段描 ink 色，其余 rule 色
  | 密码                    |
  | [ ••••               ]  |
  | [ 取消 ]    [█确定█]    |
  +-------------------------+
  |       虚拟键盘          |
  +-------------------------+

  Input:new{
      title = "登录",
      fields = {
          { label = "账号", text = "", hint = "邮箱" },
          { label = "密码", text_type = "password" },
          { label = "简介", height = 120 },          -- 给 height（逻辑像素）即多行
      },
      callback = function(account, password, intro) … end,   -- 按字段顺序传文本
      actions = { { text = "测试", callback = function(account, …) … end } },  -- 可选
  }:show()

actions 插在取消与确定之间，按字段顺序收文本，点了不关窗（测试、预览这类）。

编辑内核仍是 KOReader InputText：虚拟键盘与 ime/ 的中文输入法都挂在它上面，外框和焦点样式由主题接管。
InputText 的文本区固定铺白底，所以字段框底色用 color.page，并至少描 1px 边（soft 的控件无边）。
点面板外：键盘开着先收键盘，否则等同取消。

@module koplugin.book.ui.themes.widgets.input
--]]

require("l10n").apply()

local InputText = require("ui/widget/inputtext")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local Theme = require("ui.themes")
local Box = require("ui.themes.widgets.box")
local Modal = require("ui.themes.widgets.modal")
local Text = require("ui.themes.widgets.text")
local _ = require("gettext")

---@class BookThemeInputField
---@field text string|nil
---@field hint string|nil
---@field label string|nil
---@field input_type string|nil "number" 等，透传 InputText
---@field text_type string|nil "password" 等，透传 InputText
---@field height number|nil 逻辑像素；给了即多行可滚动

---@class BookThemeInput : BookThemeModal
---@field title string|nil
---@field fields BookThemeInputField[]
---@field ok_text string|nil
---@field cancel_text string|nil
---@field callback fun(...: string)|nil
---@field validate (fun(...: string): boolean)|nil 返回 false 时保留输入与键盘
---@field keep_open boolean|nil 异步提交时由调用方成功后关窗
---@field cancel_callback fun()|nil
---@field actions { text: string, callback: fun(...: string) }[]|nil 额外按钮，不关窗
---@field header_widget table|nil 字段上方的内容，由弹窗释放
local Input = Modal:extend{
    -- 键盘是压在上面的独立窗口，键盘没接的点按 UIManager 只转给 is_always_active 的下层窗口（同 InputDialog）。
    is_always_active = true,
    anchor = "top",
    title = nil,
    fields = nil,
    ok_text = nil,
    cancel_text = nil,
    callback = nil,
    cancel_callback = nil,
    actions = nil,
}

function Input:init()
    Modal.init(self)
    local t = self.theme
    local inner = self:innerWidth()
    local pad = Theme.px(t.space.sm)
    self.inputs, self.frames = {}, {}
    self.focus_idx = 1
    local body = VerticalGroup:new{ align = "left" }
    if self.header_widget then
        body[#body + 1] = self.header_widget
        body[#body + 1] = VerticalSpan:new{ width = Theme.px(t.space.md) }
    end
    for i, field in ipairs(self.fields) do
        if i > 1 then body[#body + 1] = VerticalSpan:new{ width = Theme.px(t.space.md) } end
        if field.label then
            body[#body + 1] = Text.line("caption", field.label, { width = inner, color = t.color.muted })
            body[#body + 1] = VerticalSpan:new{ width = Theme.px(t.space.xs) }
        end
        -- 部分安卓双屏设备（如 Yota3 墨水屏面）报告 NOTOUCH 且无 keyboard_layout，
        -- KOReader InputText 会误走 PhysicalKeyboard 并在 ipairs(Device.keyboard_layout) 崩掉；
        -- 兜底回落到 VirtualKeyboard。
        local Device = require("device")
        local fallback_vk = not (Device.isTouchDevice and Device:isTouchDevice())
            and not (Device.hasDPad and Device:hasDPad())
            and type(Device.keyboard_layout) ~= "table"
        local input = InputText:new{
            text = field.text or "",
            hint = field.hint or "",
            input_type = field.input_type,
            text_type = field.text_type,
            width = inner - pad * 2,
            height = field.height and Theme.px(field.height),
            scroll = field.height ~= nil,
            face = Text.face("body"),
            bordersize = 0,
            padding = 0,
            margin = 0,
            focused = i == 1,
            parent = self,
            initKeyboard = fallback_vk and function(it)
                it.key_events = {}
                it.keyboard = require("ui/widget/virtualkeyboard"):new{
                    keyboard_layer = it.input_type == "number" and 4 or 2,
                    inputbox = it,
                }
            end or nil,
        }
        local frame = Box:new{
            style = {
                bg = t.color.page,
                border = math.max(1, t.control.border),
                border_color = i == 1 and t.color.ink or t.color.rule,
                -- 胶囊半径是给矮按钮的。输入框随文字长高，套上会变成半圆，角外还原把上下行裁掉。
                radius = math.min(t.control.radius, t.dialog.radius),
            },
            padding = pad,
            width = inner,
            input,
        }
        -- 只当纯按键焦点项（ui/focus 认 onTapThemeArea）：中心键切到这个字段。没挂手势，触屏点按仍归 InputText。
        frame.onTapThemeArea = function() self:onSwitchFocus(input) end
        self.inputs[i], self.frames[i] = input, frame
        body[#body + 1] = frame
    end
    local buttons = { { text = self.cancel_text or _("取消"), callback = function() self:dismiss() end } }
    for _i, action in ipairs(self.actions or {}) do
        buttons[#buttons + 1] = { text = action.text, callback = function() action.callback(unpack(self:texts())) end }
    end
    buttons[#buttons + 1] = { text = self.ok_text or _("确定"), variant = "primary", callback = function() self:confirm() end }
    self:setDialog{ title = self.title, body = body, buttons = buttons }
    self.top_y = self.panel_y
    -- 字段框底边相对面板顶的偏移，用来把焦点抬到键盘上方。
    -- 面板是 Box，子件竖直居中；往下可能再被包一层（屋檐让位）。不能假设正文是面板的直接子件。
    ---@cast self[1] BookThemeBox
    local function offsetOf(parent, target)
        if parent == target then return 0 end
        local only = parent[1]
        if parent.box_h and only and parent[2] == nil then
            local inner = offsetOf(only, target)
            if not inner then return nil end
            return math.floor((parent.box_h - only:getSize().h) / 2) + inner
        end
        local y = 0
        for _i, child in ipairs(parent) do
            if child == target then return y end
            local inner = offsetOf(child, target)
            if inner then return y + inner end
            y = y + child:getSize().h
        end
    end
    local panel = self[1]
    self.field_bottoms = {}
    for i, frame in ipairs(self.frames) do
        self.field_bottoms[i] = offsetOf(panel, frame) + frame:getSize().h
    end
end

--- 键盘开着且焦点字段会落到键盘下面时整块上移，让焦点字段停在键盘上方；否则贴顶。
function Input:place()
    local input = self.inputs[self.focus_idx]
    local y = self.top_y
    if input:isKeyboardVisible() then
        local limit = self.dimen.h - input:getKeyboardDimen().h - Theme.px(self.theme.space.sm)
        y = math.min(y, limit - self.field_bottoms[self.focus_idx])
    end
    if y == self.panel_y then return end
    self.panel_y = y
    UIManager:setDirty(self, "ui")
end

function Input:onShow()
    self.inputs[self.focus_idx]:onShowKeyboard()
    self:place()
end

--- 键盘上的收起键关掉键盘（VirtualKeyboard:onCloseWithKey 回调）。
function Input:onKeyboardClosed()
    self:place()
end

--- 切换键盘布局后键盘变高（如换到带候选栏的中文）时 VirtualKeyboard 回调这里，焦点字段可能又被挡住。
Input.onKeyboardHeightChanged = Input.place

--- InputText 被点按时回调（含已聚焦字段）：切焦点、换键盘、改描边。
---@param input table InputText
function Input:onSwitchFocus(input)
    local cur = self.inputs[self.focus_idx]
    if input ~= cur then
        cur:unfocus()
        cur:onCloseKeyboard()
        input:focus()
        local t = self.theme
        for i, it in ipairs(self.inputs) do
            if it == input then self.focus_idx = i end
            self.frames[i].style.border_color = it == input and t.color.ink or t.color.rule
        end
        UIManager:setDirty(self, function() return "ui", self[1].dimen end)
    end
    input:onShowKeyboard()
    self:place()
end

--- 有方向键的设备上 InputText 点按后会把 parent 当 FocusManager 查焦点坐标；
--- 本面板焦点由 onSwitchFocus 管，没有焦点网格，返回 nil 即跳过。
---@param _input table InputText
---@return nil
function Input:getFocusableWidgetXY(_input)
    return nil
end

---@param arg any
---@param ges table
---@return boolean
function Input:onTapModal(arg, ges)
    local input = self.inputs[self.focus_idx]
    if not ges.pos:intersectWith(self[1].dimen) and input:isKeyboardVisible() then
        input:onCloseKeyboard()
        self:place()
        return true
    end
    return Modal.onTapModal(self, arg, ges)
end

--- 各字段当前文本，按字段顺序。
---@return string[]
function Input:texts()
    local texts = {}
    for i, input in ipairs(self.inputs) do texts[i] = input:getText() end
    return texts
end

function Input:confirm()
    local texts = self:texts()
    if self.validate and not self.validate(unpack(texts)) then return end
    if not self.keep_open then self:close() end
    if self.callback then self.callback(unpack(texts)) end
end

function Input:dismiss()
    self:close()
    if self.cancel_callback then self.cancel_callback() end
end

function Input:onCloseWidget()
    for _i, input in ipairs(self.inputs) do input:onCloseKeyboard() end
    Modal.onCloseWidget(self)
end

return Input
