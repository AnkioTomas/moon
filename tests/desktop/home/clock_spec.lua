--[[--
首页时钟：只有大时间 + 日期两行；恢复才起分钟定时，内容未变不刷屏，暂停撤定时；时间↔日期间距可调。
@module tests.desktop.pages.home.clock_spec
--]]
local Assert = require("support.assert")
local Kit = require("support.widget_stubs")
Kit.install("paper")
Kit.sections.home = {}
local Themed = require("support.theme_stubs")
Themed.install()

local old_date = os.date
local now = { time = "10:20", sec = "20", day = "2026-09-10", w = "4" }
os.date = function(format, ...)
    if format == "%H:%M" then return now.time end
    if format == "%S" then return now.sec end
    if format == "%Y-%m-%d" then return now.day end
    if format == "%w" then return now.w end
    return old_date(format, ...)
end

local Clock = require("desktop.pages.home.clock")
local MoonSettings = require("utils.settings")

local function home() return MoonSettings.get("desktop.pages.home") end

local clock = Clock:new()
local slot = clock:build({ desktop = {} }, { width = 320, height = 96 })
Assert.eq(table.concat(Kit.texts(slot), "|"), "10:20|2026-09-10 星期四", "只画时间 + 日期两行")
Assert.is_nil(clock.extra, "没有农历 / 节假日行")
Assert.is_true(Clock:heightRange().height > 0)
Assert.is_false(Clock:heightRange().shrink, "时钟槽不参与高度压缩")

-- 间距：缺省 -36px，可调，物理范围 -76~4
home().home_clock_gap = -36
MoonSettings.save("desktop.pages.home", home())
Assert.eq(Clock.gap(), -36)
home().home_clock_gap = nil
Assert.eq(Clock.gap(), -36, "配置缺键兜底 -36")
home().home_clock_gap = -30
MoonSettings.save("desktop.pages.home", home())
Assert.eq(Clock.gap(), -30, "改完立刻生效")
home().home_clock_gap = -1000
MoonSettings.save("desktop.pages.home", home())
Assert.eq(Clock.gap(), -76, "物理下限钳制")
home().home_clock_gap = 36
MoonSettings.save("desktop.pages.home", home())
Assert.eq(Clock.gap(), 4, "物理上限钳制")
home().home_clock_gap = -36
MoonSettings.save("desktop.pages.home", home())

-- 设置界面：Spin 显示相对 GAP_BASE 的偏移，保存时换算回物理像素
local events = {}
Clock:showSettings({ onEvent = function(_, e) events[#events + 1] = e end })
local spin = Themed.last("spin")
Assert.eq(spin.fields[1].value, 0, "0 = 当前 -36px")
Assert.eq(spin.fields[1].min, -40)
Assert.eq(spin.fields[1].max, 40)
Assert.eq(spin.fields[1].step, 2)
spin.callback(-10)
Assert.eq(Clock.gap(), -46, "相对偏移换回物理像素")
Assert.eq(events[1], "home_refresh", "改完通知首页刷新")
home().home_clock_gap = -36
MoonSettings.save("desktop.pages.home", home())

slot:paintTo(Kit.canvas(), 0, 10)
clock:activate()
Assert.len(Kit.scheduled, 1, "恢复起分钟定时")
Assert.eq(Kit.scheduled[1].delay, 41)
Assert.len(Kit.dirty, 0, "同一分钟不刷新")

now.time = "10:21"
Kit.scheduled[1].fn()
Assert.eq(clock.time_widget.text, "10:21")
Assert.len(Kit.dirty, 1, "改时间只刷自己的矩形")
Assert.eq(Kit.dirty[1].region.y, 10, "只刷自己的矩形")
Assert.len(Kit.scheduled, 2, "到点续订下一分钟")

local tick = clock._tick
clock:deactivate()
Assert.eq(Kit.unscheduled[#Kit.unscheduled], tick, "暂停撤定时")
Assert.is_nil(clock._tick)
clock:activate()
Assert.not_nil(clock._tick, "暂停后可以直接恢复")
clock:destroy()
Assert.is_nil(clock._tick)
Assert.is_nil(clock.time_widget)

os.date = old_date
