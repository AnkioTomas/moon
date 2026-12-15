--[[--
主体：时钟。居中大时间 + 下方日期行。字号与 simpleui 主屏时钟对齐，时间↔日期间距可调。

@module koplugin.book.desktop.pages.home.clock
--]]

local CenterContainer = require("ui/widget/container/centercontainer")
local Device = require("device")
local Font = require("ui/font")
local Geom = require("ui/geometry")
local MoonSettings = require("utils.settings")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local Theme = require("ui.themes")
local Text = require("ui.themes.widgets.text")
local _ = require("gettext")

local Screen = Device.screen

-- 整词翻译：英文星期名拼不出「星期」+ 单字的结构。
local DOW = { "星期日", "星期一", "星期二", "星期三", "星期四", "星期五", "星期六" }

-- 与 simpleui 主屏幕时钟（desktop_modules/module_clock.lua）保持一致的字体尺寸。
-- 那边：_BASE_CLOCK_FS = 75、_BASE_DATE_FS = SUIStyle.FS_SUBTITLE = 20，
-- 经 simpleui_hs_clock_scale = 120% 后实际字号为 90 / 24。
-- 两边都通过 Font:getFace() → Screen:scaleBySize() 渲染，故直接传相同字号即可像素级对齐。
-- 这里显式构造 face，绕过 Theme.scale()（默认 130%），避免被再次放大。
local CLOCK_FS = 90
local DATE_FS = 24
local _clock_faces
local function faces()
    if not _clock_faces then
        _clock_faces = {
            time = Font:getFace("cfont", CLOCK_FS),
            date = Font:getFace("cfont", DATE_FS),
        }
    end
    return _clock_faces
end

-- 时间↔日期间距：由用户在设备上直接调，存 desktop.pages.home / home_clock_gap。
-- 刻意用固定「物理像素」而不是字体尺寸：字号走 scaleBySize 会被 DPI 放大，
-- 换算来换算去容易和旧值撞在一起（改了等于没改），像素值所见即所得。
-- 允许负值：VerticalSpan 的 h 直接取 width、不夹 0，VerticalGroup 累加负高度时
-- 会让日期行上移，与时间行重叠 —— 用来吃掉字体行高自带的上下留白（0 时仍有留白）。
-- 默认 -36px（用户设备实测定稿）；与 setting.lua 的 home_clock_gap 保持一致。
local GAP_BASE = -36
-- 设置界面用「相对 GAP_BASE 的偏移」：0 = -36px（当前档），正数更松、负数更紧。
-- 存储与 M.gap() 仍是物理像素，设备已存的 -36 无需迁移。
-- 范围对称 ±40：显示 -40~40 → 物理 -76~4；超出会叠字/过松。
local GAP_MIN, GAP_MAX, GAP_STEP, GAP_DEFAULT = -40, 40, 2, 0
local GAP_PHYS_MIN, GAP_PHYS_MAX = GAP_BASE + GAP_MIN, GAP_BASE + GAP_MAX
local GAP_PHYS_DEFAULT = GAP_BASE + GAP_DEFAULT

-- 布局预留间距：固定沿用改动前的基准（KPW6 上 ~25px），只用于声明模块高度。
-- 与实际间距解耦：间距收紧后时钟模块不跟着变矮，首页其它模块位置不变。
local LAYOUT_SCALE = 1.2
local LAYOUT_GAP = 11
local function layoutGap()
    return math.max(0, math.floor(Screen:scaleBySize(LAYOUT_GAP) * LAYOUT_SCALE))
end

---@class BookHomeClock : BookHomeComponent
---@field time_widget table|nil
---@field detail table|nil
---@field extra table|nil 天气页的第三行；时钟页不用
---@field column table|nil
---@field _tick fun()|nil
local M = {
    id = "clock",
    label = _("时钟"),
    icon = "schedule",
    category = "time",
    hint = _("大时间与日期"),
}
setmetatable(M, require("desktop.pages.home.base"))
M.__index = M

--- 声明给布局的模块高度：时间行 + 日期行 + 固定预留间距（不跟随实际间距）。
--- 间距缩小只收紧两行之间的空隙，时间模块本身不缩小；首页其它模块位置也不变。
---@return number
local function clockHeight()
    local f = faces()
    return Text.line("hero", "0", { face = f.time }):getSize().h
        + Text.line("caption", "0", { face = f.date }):getSize().h
        + layoutGap()
end

--- 供 weather / clock_weather 复用的三行基准高度，保持原值不变，避免天气页被压扁。
---@return number
function M.contentHeight()
    local t = Theme.current()
    local f = faces()
    return Text.line("hero", "0", { face = f.time }):getSize().h
        + Text.line("caption", "0", { face = f.date }):getSize().h
        + Text.line("caption", "0"):getSize().h
        + Theme.px(t.space.xs) * 2
end

--- 返回时钟内容高度；不吃剩余空间，shrink=false 让页面放不下时先压别的组件。
---@return BookHomeHeightSpec
function M:heightRange()
    return { height = clockHeight(), shrink = false }
end

--- 读用户设置的间距（物理像素）。每次 build 都重读，改完设置立刻生效，无需重启。
---@return number
function M.gap()
    local n = math.floor(tonumber(MoonSettings.get("desktop.pages.home").home_clock_gap) or GAP_PHYS_DEFAULT)
    return math.max(GAP_PHYS_MIN, math.min(GAP_PHYS_MAX, n))
end

--- 编辑态设置：Spin 显示相对 GAP_BASE 的偏移，保存时换算回物理像素。
---@param desktop BookDesktop
function M:showSettings(desktop)
    require("ui.themes.widgets.spin"):new{
        title = _("时间↔日期间距（0=当前档，负值更紧）"),
        fields = { { value = M.gap() - GAP_BASE, min = GAP_MIN, max = GAP_MAX, step = GAP_STEP, label = _("px") } },
        callback = function(value)
            local home = MoonSettings.get("desktop.pages.home")
            home.home_clock_gap = GAP_BASE + math.floor(tonumber(value) or 0)
            MoonSettings.save("desktop.pages.home", home)
            if desktop then desktop:onEvent("home_refresh") end
        end,
    }:show()
end

--- 组合当前日期与本地化星期文案。
---@return string
local function dateLine()
    return os.date("%Y-%m-%d") .. " " .. _(DOW[(tonumber(os.date("%w")) or 0) + 1])
end

--- 取消本实例保存的定时回调并清除句柄。
---@param self BookHomeClock 当前视图或布局实例
local function stopTick(self)
    if self._tick then UIManager:unschedule(self._tick) end
    self._tick = nil
end

--- 居中主行 + 辅文的同构排版（时钟、天气共用）。
--- 辅文控件写回 view.detail / view.extra，供 paint 原地 setText；
--- 列写回 view.column：VerticalGroup 缓存子控件宽度，setText 后必须 resetLayout，否则按旧宽度居中会偏。
---@param view BookHomeClock|BookHomeWeather 已保存 ctx / opts 的组件实例
---@param hero table 主行控件
---@param detail string 第一行辅文
---@param extra string|nil 第二行辅文；时钟页不传
---@param foot table|nil 辅文下方的附加行（天气预报）
---@param gap_width number|nil 时间↔日期间距（物理像素，可为负）；不传用主题间距
---@return table
function M.stack(view, hero, detail, extra, foot, gap_width)
    local t = Theme.current()
    local w, h = view.opts.width, view.opts.height
    view.detail = Text.line("caption", detail, { width = w, color = t.color.muted, face = faces().date })
    -- h 只用来居中：时间 / 日期的 face 固定，槽高变小也按原字号绘制，不随高度缩小。
    local gap = VerticalSpan:new{ width = gap_width or Theme.px(t.space.xs) }
    local col = VerticalGroup:new{ align = "center", hero, gap, view.detail }
    if extra then
        view.extra = Text.line("caption", extra, { width = w, color = t.color.faint })
        col[#col + 1] = gap
        col[#col + 1] = view.extra
    end
    if foot then
        col[#col + 1] = VerticalSpan:new{ width = Theme.px(t.space.sm) }
        col[#col + 1] = foot
    end
    view.column = col
    return CenterContainer:new{ dimen = Geom:new{ w = w, h = h }, col }
end

--- 按指定宽高构建时间、日期两行内容。
--- 只返回展示控件，不包点击层：浏览态点时间不做任何事，避免误触弹出设置。
---@return table
function M:createWidget()
    self.time_widget = Text.line("hero", os.date("%H:%M") --[[@as string]], { face = faces().time })
    return M.stack(self, self.time_widget, dateLine(), nil, nil, M.gap())
end

--- 更新当前时间与日期；文字未变时不刷新，墨水屏每次 dirty 都是一次真实刷新。
function M:paint()
    if not self.time_widget then return end
    local time, date = os.date("%H:%M"), dateLine()
    if self.time_widget.text == time and self.detail.text == date then return end
    self.time_widget:setText(time)
    self.detail:setText(date)
    self.column:resetLayout()
    self:dirty()
end

--- 取消旧计时回调，立即绘制一次后按下一分钟边界继续调度。
function M:tick()
    if not self.time_widget then return end
    stopTick(self)
    self._tick = require("ui.guard").wrap("home clock", function()
        if not self.active then return end
        self:paint()
        UIManager:scheduleIn(61 - tonumber(os.date("%S")), self._tick)
    end)
    self._tick()
end

--- 启动分钟计时器。
function M:onActivate()
    self:tick()
end

--- 取消分钟计时器。
function M:onDeactivate()
    stopTick(self)
end

--- 清除文字控件引用。
function M:onDestroy()
    self.time_widget = nil
    self.detail = nil
    self.extra = nil
    self.column = nil
end

return M
