--[[--
nightmode：夜间窗口判定、切换点调度、日出日落计算、只在昼夜交替时切换、定位落盘。
@module tests.features.nightmode.init_spec
--]]

local Assert = require("support.assert")

local DAY = 24 * 60
local night = { auto_night = "off", auto_night_from = 22 * 60, auto_night_to = 7 * 60 }
local home = { home_weather_city = " Shanghai " }
local saved = 0
package.loaded["utils.settings"] = {
    get = function(owner)
        if owner == "desktop.pages.home" then return home end
        assert(owner == "features.nightmode")
        return night
    end,
    save = function(name) assert(name == "features.nightmode"); saved = saved + 1 end,
}

local events, scheduled = {}, {}
package.loaded["ui/event"] = {
    new = function(_, name, arg) return { name = name, arg = arg } end,
}
package.loaded["ui/uimanager"] = {
    broadcastEvent = function(_, ev) events[#events + 1] = ev end,
    scheduleIn = function(_, d, fn) scheduled[fn] = d end,
    unschedule = function(_, fn) scheduled[fn] = nil end,
    nextTick = function(_, fn) fn() end,
}

local sensor_level = 0
local powerd = { on = true, percent = 0 }
function powerd:isFrontlightOff() return not self.on end
local Device = {
    hasFrontlight = function() return true end,
    hasLightSensor = function() return true end,
    ambientBrightnessLevel = function() return sensor_level end,
    getPowerDevice = function() return powerd end,
}
package.loaded["device"] = Device

local lights = {}
package.loaded["features.panel.desktop"] = {
    setLevel = function(kind, fraction)
        Assert.eq(kind, "brightness")
        lights[#lights + 1] = fraction
        -- 0 = 关灯；其余模拟设备量化误差（读回比设的高 1%）。
        powerd.on = fraction > 0
        powerd.percent = powerd.on and math.floor(fraction * 100 + 0.5) + 1 or 0
        package.loaded["features.nightmode"].onFrontlightChanged() -- KOReader 同步广播 FrontlightStateChanged
    end,
    lightPercent = function() return powerd.percent end,
}

local weather_reply, weather_current, weather_fetches, weather_watchers = nil, nil, 0, {}
package.loaded["online.weather"] = {
    iconKey = function(code) return code or "unknown" end,
    current = function() return weather_current end,
    watch = function(_, cb)
        weather_watchers[#weather_watchers + 1] = cb
    end,
    unwatch = function(_, cb)
        for i = #weather_watchers, 1, -1 do
            if weather_watchers[i] == cb then table.remove(weather_watchers, i) end
        end
    end,
    ensure = function()
        weather_fetches = weather_fetches + 1
        for i = 1, #weather_watchers do
            weather_watchers[i](weather_reply)
        end
    end,
}

local connected = true
package.loaded["ui/network/manager"] = { isConnected = function() return connected end }

package.loaded["features.nightmode"] = nil
local NightMode = require("features.nightmode")

do -- 夜间窗口：同日、跨零点、无夜晚、整天
    Assert.is_true(NightMode.isNight(23 * 60, 22 * 60, 7 * 60))
    Assert.is_true(NightMode.isNight(3 * 60, 22 * 60, 7 * 60))
    Assert.is_false(NightMode.isNight(7 * 60, 22 * 60, 7 * 60), "结束时刻已是白天")
    Assert.is_true(NightMode.isNight(22 * 60, 22 * 60, 7 * 60), "开始时刻已是夜晚")
    Assert.is_false(NightMode.isNight(12 * 60, 22 * 60, 7 * 60))
    Assert.is_true(NightMode.isNight(13 * 60, 12 * 60, 14 * 60))
    Assert.is_false(NightMode.isNight(15 * 60, 12 * 60, 14 * 60))
    Assert.is_false(NightMode.isNight(600, 600, 600), "from == to 没有夜晚")
    Assert.is_true(NightMode.isNight(0, 0, DAY))
    Assert.is_true(NightMode.isNight(DAY - 1, 0, DAY))
end

do -- 下一个切换点：最近的 from / to / 零点
    Assert.eq(NightMode.nextDelay(22 * 60 - 1, 30, 22 * 60, 7 * 60), 30)
    Assert.eq(NightMode.nextDelay(22 * 60, 0, 22 * 60, 7 * 60), 120 * 60, "开始后先等零点重算")
    Assert.eq(NightMode.nextDelay(60, 0, 22 * 60, 7 * 60), 6 * 60 * 60)
    Assert.eq(NightMode.nextDelay(DAY - 1, 59, 600, 600), 1, "至少 1 秒")
end

do -- 上海 2026-09-26（年内第 269 天，UTC+8），wttr.in 给 日出 05:45 / 日落 17:46
    local from, to = NightMode.sunWindow(269, 31.239, 121.504, 480)
    Assert.is_true(math.abs(from - (17 * 60 + 46)) <= 3, "日落 " .. from)
    Assert.is_true(math.abs(to - (5 * 60 + 45)) <= 3, "日出 " .. to)
end

do -- 当地时区由天气给的当地日出反推：北京 +8，纽约 -4（夏令时），24 小时制也认，取不到返回 nil
    Assert.eq(NightMode.siteTz("06:06 AM", 270, 39.929, 116.388), 480)
    Assert.eq(NightMode.siteTz("06:06", 270, 39.929, 116.388), 480)
    Assert.eq(NightMode.siteTz("06:54 AM", 270, 40.71, -74.01), -240)
    Assert.eq(NightMode.siteTz("05:45 AM", 270, 0, 0), 0)
    Assert.eq(NightMode.siteTz("05:45 PM", 270, 0, 0), 720, "PM 加 12 小时")
    Assert.is_nil(NightMode.siteTz(nil, 270, 39.929, 116.388))
    Assert.is_nil(NightMode.siteTz("No sunrise", 270, 39.929, 116.388))
    Assert.is_nil(NightMode.siteTz("10:00 AM", 172, 78.2, 15.6), "极昼没有日出")
end

do -- 极夜整天是夜，极昼没有夜
    local from, to = NightMode.sunWindow(355, 78.2, 15.6, 60)
    Assert.eq(from, 0)
    Assert.eq(to, DAY)
    from, to = NightMode.sunWindow(172, 78.2, 15.6, 120)
    Assert.eq(from, 0)
    Assert.eq(to, 0)
end

do -- 关闭：不切、不排程
    NightMode.tick()
    Assert.len(events, 0)
    Assert.is_nil(scheduled[NightMode.tick])
    Assert.is_nil(NightMode.window())
end

do -- 定时全天是夜：首次必切，同一状态不再切（保留用户手动切换）
    night.auto_night_from, night.auto_night_to = 0, DAY
    NightMode.setMode("schedule")
    Assert.eq(night.auto_night, "schedule")
    Assert.len(events, 1)
    Assert.eq(events[1].name, "SetNightMode")
    Assert.is_true(events[1].arg)
    Assert.not_nil(scheduled[NightMode.tick])
    NightMode.onResume()
    Assert.len(events, 1, "昼夜没交替不重复切")
    NightMode.onSuspend()
    Assert.is_nil(scheduled[NightMode.tick])
end

do -- 改规则后立即按新规则切
    night.auto_night_from, night.auto_night_to = 600, 600
    NightMode.setMode("schedule")
    Assert.len(events, 2)
    Assert.is_false(events[2].arg)
end

do -- 关闭后重新开启，即使状态相同也要切一次
    NightMode.setMode("off")
    Assert.len(events, 2)
    NightMode.setMode("schedule")
    Assert.len(events, 3)
end

do -- 定位成功落盘经纬度
    local ok, city
    saved = 0
    weather_reply = { latitude = 31.239, longitude = 121.504, city = "Pootung", sunrise = "05:45 AM" }
    -- 日出 05:45 只在春秋分前后对得上 UTC+8，日期必须钉死。
    local real_date = os.date
    os.date = function(fmt, t)
        if fmt == "*t" and not t then return { year = 2026, month = 9, day = 27, yday = 270 } end
        return real_date(fmt, t)
    end
    NightMode.locate(function(a, b) ok, city = a, b end)
    os.date = real_date
    Assert.is_true(ok)
    Assert.eq(city, "Pootung")
    Assert.eq(night.auto_night_lat, 31.239)
    Assert.eq(night.auto_night_lon, 121.504)
    Assert.eq(night.auto_night_tz, 480)
    Assert.eq(saved, 1)
end

do -- 时钟拨成本地、时区停在美东的 Kindle：按当地时区出窗口，不被设备时区带偏半天
    local real_date = os.date
    os.date = function(fmt, t)
        if fmt == "!*t" then return real_date("!*t", (t or os.time()) + 4 * 3600) end
        return real_date(fmt, t)
    end
    night.auto_night = "sun"
    local from, to = NightMode.window()
    os.date = real_date
    night.auto_night = "off"
    Assert.is_true(from > 16 * 60 and from < 20 * 60, "日落开 " .. from)
    Assert.is_true(to > 4 * 60 and to < 8 * 60, "日出关 " .. to)
end

do -- 定位失败不动已有经纬度
    local ok
    saved = 0
    weather_reply = {}
    NightMode.locate(function(a) ok = a end)
    Assert.is_false(ok)
    Assert.eq(night.auto_night_lat, 31.239)
    Assert.eq(saved, 0)
end

do -- 离线且没缓存：当场失败，不挂在 watch 上干等（离线任务只排队不通知）
    local ok
    local fetches, watchers = weather_fetches, #weather_watchers
    connected = false
    NightMode.locate(function(a) ok = a end)
    connected = true
    Assert.is_false(ok)
    Assert.eq(weather_fetches, fetches)
    Assert.len(weather_watchers, watchers)
end

do -- 有缓存但无坐标：当场失败，不干等 ensure
    local ok
    saved = 0
    weather_fetches = 0
    weather_current = { temp = "1" }
    NightMode.locate(function(a) ok = a end)
    Assert.is_false(ok)
    Assert.eq(weather_fetches, 0)
    Assert.eq(night.auto_night_lat, 31.239)
    Assert.eq(saved, 0)
    weather_current = nil
end

do -- 日出日落模式按落盘经纬度出窗口
    NightMode.setMode("sun")
    local from, to = NightMode.window()
    Assert.not_nil(from)
    Assert.not_nil(to)
    Assert.not_nil(scheduled[NightMode.tick])
    NightMode.setMode("off")
end

do -- 自动亮度关闭：不读传感器、不设亮度
    NightMode.sense()
    Assert.is_nil(NightMode.lightSource())
    Assert.len(lights, 0)
    Assert.is_nil(scheduled[NightMode.sense])
end

do -- 有传感器：按档位查表，档位不变不重设（保留手动调节），30 秒轮询
    night.auto_light = true
    night.auto_light_levels = { 15, 35, 20, 0, 0 }
    night.auto_light_periods = { 3, 8, 15, 20, 18, 12, 7, 3 }
    Assert.eq(NightMode.lightSource(), "sensor")
    sensor_level = 1
    NightMode.sense()
    Assert.len(lights, 1)
    Assert.eq(lights[1], 0.35)
    Assert.eq(scheduled[NightMode.sense], 30)
    NightMode.onResume()
    Assert.len(lights, 1, "档位没变不重设")
    sensor_level = 3
    NightMode.sense()
    Assert.eq(lights[2], 0, "明亮关灯")
    NightMode.applyLight()
    Assert.len(lights, 3, "改了设置立刻按当前档位重设")
    night.auto_night_from, night.auto_night_to = 0, DAY
    NightMode.setMode("schedule")
    Assert.len(lights, 3, "有传感器时昼夜切换不管亮度")
    NightMode.onSuspend()
    Assert.is_nil(scheduled[NightMode.sense])
    Assert.is_nil(scheduled[NightMode.tick])
    NightMode.setMode("off")
end

do -- 时段查找：边界归新时段，末段剩余算到零点
    local i, remain = NightMode.period(0)
    Assert.eq(i, 1)
    Assert.eq(remain, 5 * 60)
    i, remain = NightMode.period(5 * 60 - 1)
    Assert.eq(i, 1)
    Assert.eq(remain, 1)
    i = NightMode.period(5 * 60)
    Assert.eq(i, 2, "起点属于新时段")
    i = NightMode.period(12 * 60)
    Assert.eq(i, 4, "中午")
    i, remain = NightMode.period(DAY - 1)
    Assert.eq(i, 8, "深夜")
    Assert.eq(remain, 1)
end

-- 无传感器分支读 os.date("*t")，其他格式照常。
local real_date, fake_now = os.date, nil
os.date = function(fmt, t)
    if fmt == "*t" and t == nil and fake_now then return fake_now end
    return real_date(fmt, t)
end

do -- 无传感器（Kobo 等没有 hasLightSensor 方法）：按时段查表，与夜间模式无关
    lights = {}
    Device.hasLightSensor = nil
    Assert.is_false(NightMode.hasSensor())
    Assert.eq(NightMode.lightSource(), "clock")
    fake_now = { hour = 12, min = 30, sec = 10 }
    NightMode.applyLight()
    Assert.len(lights, 1)
    Assert.eq(lights[1], 0.2, "中午 20%")
    Assert.eq(scheduled[NightMode.sense], 30 * 60 - 10, "排到下一时段起点")
    NightMode.onResume()
    Assert.len(lights, 1, "同一时段不重设（保留手动调节）")
    fake_now = { hour = 13, min = 0, sec = 0 }
    NightMode.sense()
    Assert.eq(lights[2], 0.18, "进入下午")
    fake_now = { hour = 23, min = 59, sec = 59 }
    NightMode.sense()
    Assert.eq(lights[3], 0.03, "深夜")
    Assert.eq(scheduled[NightMode.sense], 1, "至少 1 秒")
    night.auto_light_periods[8] = 5
    NightMode.applyLight()
    Assert.eq(lights[4], 0.05, "改了设置立刻按当前时段重设")
    local switches = #events
    night.auto_night_from, night.auto_night_to = 0, DAY
    NightMode.setMode("schedule")
    Assert.len(events, switches + 1)
    Assert.len(lights, 4, "昼夜切换不碰亮度")
    NightMode.setMode("off")
    Assert.len(lights, 4)
    night.auto_light = false
    NightMode.applyLight()
    Assert.len(lights, 4, "关闭后不设亮度")
    Assert.is_nil(scheduled[NightMode.sense], "关闭后不排程")
end

do -- 开关自动亮度：落盘并立即生效，不依赖自动夜间模式
    lights, saved = {}, 0
    fake_now = { hour = 6, min = 0, sec = 0 }
    NightMode.setLight(true)
    Assert.is_true(night.auto_light)
    Assert.eq(saved, 1)
    Assert.eq(night.auto_night, "off")
    Assert.eq(lights[1], 0.08, "清晨 8%")
    NightMode.setLight(false)
    Assert.is_false(night.auto_light)
    Assert.len(lights, 1, "关闭不设亮度")
end

do -- 手动调亮度关闭自动亮度；自动设亮度、亮度没变（改色温）、关灯（休眠）都不算
    fake_now = { hour = 12, min = 0, sec = 0 }
    NightMode.setLight(true)
    Assert.is_true(night.auto_light, "自己设亮度触发的广播不算手动")
    NightMode.onFrontlightChanged()
    Assert.is_true(night.auto_light, "亮度没变不算")
    powerd.on = false
    NightMode.onFrontlightChanged()
    Assert.is_true(night.auto_light, "关灯不算")
    powerd.on, powerd.percent = true, 50
    NightMode.onFrontlightChanged()
    Assert.is_false(night.auto_light, "手动调了就关闭")
    Assert.is_nil(scheduled[NightMode.sense], "关闭后不排程")
    saved = 0
    NightMode.onFrontlightChanged()
    Assert.eq(saved, 0, "已关闭不再重复关")
end

do -- 自动设 0% 关了灯，用户手动开灯也算手动调节
    night.auto_light_periods[4] = 0
    NightMode.setLight(true)
    Assert.is_true(night.auto_light)
    Assert.is_false(powerd.on)
    powerd.on, powerd.percent = true, 21
    NightMode.onFrontlightChanged()
    Assert.is_false(night.auto_light)
    night.auto_light_periods[4] = 20
end

do -- 天气：白天时段乘倍率，每小时重看；夜间不看天气；离线取不到回落到 1
    lights = {}
    night.auto_light_periods = { 3, 8, 15, 20, 18, 12, 7, 3 }
    weather_current = { code = "rain" }
    fake_now = { hour = 12, min = 0, sec = 0 }
    NightMode.setLight(true)
    Assert.eq(lights[#lights], 0.32, "中午 20% × 雨天 1.6")
    Assert.is_true(night.auto_light, "天气重设亮度不算手动")
    Assert.eq(scheduled[NightMode.sense], 3600, "白天每小时重看天气")
    local count = #lights
    NightMode.sense()
    Assert.len(lights, count, "天气没变不重设")
    weather_current = { code = "overcast" }
    NightMode.sense()
    Assert.eq(lights[#lights], 0.3, "转阴 20% × 1.5")
    night.auto_light_periods[4] = 80
    NightMode.applyLight()
    Assert.eq(lights[#lights], 1, "封顶 100%")
    night.auto_light_periods[4] = 20
    weather_fetches = 0
    fake_now = { hour = 23, min = 0, sec = 0 }
    NightMode.sense()
    Assert.eq(lights[#lights], 0.03, "深夜不乘倍率")
    Assert.eq(weather_fetches, 0, "不自己拉网")
    Assert.eq(scheduled[NightMode.sense], 3600, "深夜到零点")
    weather_current = nil
    fake_now = { hour = 9, min = 0, sec = 0 }
    NightMode.sense()
    Assert.eq(lights[#lights], 0.15, "没有天气数据按原值")
    NightMode.setLight(false)
end

os.date = real_date

do -- 没有前光：不做任何亮度动作
    night.auto_light = true
    Device.hasFrontlight = function() return false end
    Assert.is_nil(NightMode.lightSource())
end

do -- 软件夜间：阅读页整页贴屏走 C，不逐像素
    local BB = require("ffi/blitbuffer")
    local paint = 200
    local fail = false
    local CreDocument = {}
    function CreDocument:drawCurrentView(target, x, y, rect)
        if fail then error("draw failed") end
        if not self.buffer then
            self.buffer = BB.new(rect.w, rect.h, BB.TYPE_BBRGB32)
        end
        -- cre 直接写原始字节，不看 inverse。夜间字是浅色。
        local px = self.buffer:getPixelP(0, 0)[0]
        px.r, px.g, px.b, px.alpha = paint, paint, paint, 255
        target:blitFrom(self.buffer, x, y, 0, 0, rect.w, rect.h)
    end
    package.loaded["document/credocument"] = CreDocument
    NightMode.alignDocumentBlit()

    local function stored(bb)
        return bb:getPixelP(0, 0)[0].r
    end
    local rect = { w = 2, h = 2 }
    local doc = setmetatable({}, { __index = CreDocument })
    local night = BB.new(2, 2, BB.TYPE_BBRGB32)
    night:setInverse(1)

    fail = true
    Assert.errors(function()
        doc:drawCurrentView(night, 0, 0, rect)
    end, "draw failed")
    fail = false
    local probe = BB.new(2, 2, BB.TYPE_BBRGB32)
    probe:getPixelP(0, 0)[0].r = 1
    night:blitFrom(probe, 0, 0, 0, 0, 2, 2)
    Assert.eq(probe:getInverse(), 0, "开画失败也要把贴图钩子摘掉")
    probe:free()

    doc:drawCurrentView(night, 0, 0, rect)
    Assert.eq(stored(night), 255 - paint, "软件夜间落的是反色字节")
    Assert.eq(doc.buffer:getInverse(), 1, "页缓冲标志与屏幕对齐")
    Assert.eq(stored(doc.buffer), 255 - paint)

    paint = 10
    doc:drawCurrentView(night, 0, 0, rect)
    Assert.eq(stored(night), 255 - paint, "下一页只反一次")
    Assert.eq(doc.buffer:getInverse(), 1)

    paint = 40
    local day = BB.new(2, 2, BB.TYPE_BBRGB32)
    doc:drawCurrentView(day, 0, 0, rect)
    Assert.eq(stored(day), paint, "白天不反页缓冲")
    Assert.eq(doc.buffer:getInverse(), 0)

    paint = 80
    local mt = debug.getmetatable(night)
    local prev = mt.__index
    mt.__index = function(obj, key)
        if key == "canUseCbb" then return function() return true end end
        if type(prev) == "function" then return prev(obj, key) end
        return prev[key]
    end
    doc:drawCurrentView(night, 0, 0, rect)
    mt.__index = prev
    Assert.eq(doc.buffer:getInverse(), 0, "Android 的 C 通道不看 inverse，不能再反一次")

    paint = 60
    local bb4 = BB.new(2, 2, BB.TYPE_BB4)
    bb4:setInverse(1)
    doc:drawCurrentView(bb4, 0, 0, rect)
    Assert.eq(doc.buffer:getInverse(), 0, "BB4 的 C 贴图是空操作，不预反")
    -- 60 收成 4bit 再展开不是 60；空白缓冲在 inverse=1 下读出来是 255。
    Assert.is_true(bb4:getPixel(0, 0):getColor8().a < 128, "BB4 仍由 Lua 贴上夜间的字")

    doc.buffer:free()
    night:free()
    day:free()
    bb4:free()
    package.loaded["document/credocument"] = nil
end

do -- 图书馆封面是 BB8。标志已是 1 时直接 invertRect，for 上界不是 number
    local BB = require("ffi/blitbuffer")
    local ImageWidget = { paintTo = function() end }
    package.loaded["ui/widget/imagewidget"] = ImageWidget
    NightMode.alignImageBlits()

    local raw = BB.new(2, 2, BB.TYPE_BB8)
    raw:setInverse(1)
    Assert.errors(function()
        raw:invertRect(0, 0, raw:getWidth(), raw:getHeight())
    end, "number")
    raw:free()

    local src = BB.new(2, 2, BB.TYPE_BB8)
    src:getPixelP(0, 0)[0].a = 10
    local screen = BB.new(1, 1, BB.TYPE_BB8)
    local widget = { hide = false, getSize = function() end, _bb = src }
    if BB.has_cblitbuffer then
        local function pixel(bb)
            return bb:getPixelP(0, 0)[0].a
        end
        screen:setInverse(1)
        ImageWidget.paintTo(widget, screen, 0, 0)
        Assert.eq(pixel(src), 245, "夜间把封面反一次")
        screen:setInverse(0)
        ImageWidget.paintTo(widget, screen, 0, 0)
        Assert.eq(pixel(src), 10, "回到白天再反回去")
        Assert.eq(src:getInverse(), 0)
    else
        -- 测试进程没有 C 贴图，BB8 的 Lua 反色本身就会崩。只确认反色前标志已被清回 0。
        local seen
        local mt = debug.getmetatable(src)
        local prev = mt.__index
        mt.__index = function(obj, key)
            if key == "invertRect" then
                return function(self)
                    seen = tonumber(self:getInverse())
                end
            end
            if type(prev) == "function" then return prev(obj, key) end
            return prev[key]
        end
        src:setInverse(1)
        local ok, err = pcall(ImageWidget.paintTo, widget, screen, 0, 0)
        mt.__index = prev
        Assert.is_true(ok, err)
        Assert.eq(seen, 0, "反色前标志必须是 0，否则 BB8 走 Lua 会崩")
        Assert.eq(src:getInverse(), 0)
    end
    src:free()
    screen:free()
end

do -- Kindle 4：屏幕白天就是 inverse=1 且没有 C 贴图，字形蒙版标志不能被改（否则字形反相）
    local BB = require("ffi/blitbuffer")
    NightMode.alignColorBlits()
    local was = BB:getUseCBB()
    BB:setUseCBB(false)
    local mask = BB.new(1, 1, BB.TYPE_BB8)
    mask:getPixelP(0, 0)[0].a = 255
    local screen = BB.new(1, 1, BB.TYPE_BB8)
    screen:setInverse(1)
    screen:colorblitFrom(mask, 0, 0, 0, 0, 1, 1, BB.COLOR_BLACK)
    Assert.eq(mask:getInverse(), 0, "没有 C 贴图时不动蒙版标志")
    Assert.eq(screen:getPixel(0, 0):getColor8().a, 0, "白天黑字")
    BB:setUseCBB(was)
    mask:free()
    screen:free()
end
