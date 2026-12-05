--[[--
自动夜间模式（定时或日出日落）与自动亮度。

只在昼夜交替那一刻切换，用户中途手动切的夜间模式不会被立刻改回。
日出日落离线计算（NOAA 简化算法，误差一两分钟）；经纬度在选模式时经天气接口按 IP / 天气地点取一次落盘。

自动亮度：有光线传感器（仅部分 Kindle）按环境光档位查表，否则按一天中的时段查表，与夜间模式无关。
无传感器时白天时段再乘天气倍率估算环境光（阴雨天更暗，多补光）。
目标亮度变了才改；用户手动调亮度即关闭自动亮度。

@module koplugin.book.features.nightmode
--]]

local MoonSettings = require("utils.settings")
local Text = require("utils.text")
local Guard = require("ui.guard")

local NightMode = {}

local DAY = 24 * 60
local SENSOR_INTERVAL = 30
local WEATHER_INTERVAL = 3600
-- 无传感器时各时段的起始分钟：凌晨、清晨、上午、中午、下午、傍晚、晚上、深夜，与 auto_light_periods 一一对应。
NightMode.PERIOD_STARTS = { 0, 5 * 60, 8 * 60, 11 * 60, 13 * 60, 17 * 60, 19 * 60, 22 * 60 }
-- 有天光、天气会影响环境光的时段（清晨到傍晚）。
local DAYLIGHT = { false, true, true, true, true, true, false, false }
-- 按 Weather.iconKey 分类的补光倍率；没列出的（晴、大风、未知、离线取不到）为 1。
local WEATHER_GAIN = { cloud = 1.2, haze = 1.3, snow = 1.4, overcast = 1.5, fog = 1.5, rain = 1.6 }
-- 当前天气倍率。
local gain = 1
--- 订阅 online.weather 的持久回调；进程内只挂一次。
local wx_watch
-- 上次应用的昼夜状态；nil 表示本进程还没应用过，下次 tick 必切。
local last
-- 上次设下的目标亮度百分比；nil 表示下次 sense 必设。
local last_percent
-- 自动亮度设下后读回的亮度百分比；nil 表示没在管亮度或正在设，此时的亮度变化不算手动调节。
local applied

---@param d number
---@return number
local function rad(d) return d * math.pi / 180 end

---@param r number
---@return number
local function deg(r) return r * 180 / math.pi end

--- 日出或日落的本地分钟数；极夜 / 极昼返回 nil 和 dark（true = 太阳不升起）。
---@param yday number 年内第几天
---@param lat number
---@param lon number
---@param tz number 本地时区偏移（分钟）
---@param rising boolean
---@return number|nil minute
---@return boolean|nil dark
local function sunEvent(yday, lat, lon, tz, rising)
    local lng_hour = lon / 15
    local t = yday + ((rising and 6 or 18) - lng_hour) / 24
    local m = 0.9856 * t - 3.289
    local l = (m + 1.916 * math.sin(rad(m)) + 0.020 * math.sin(rad(2 * m)) + 282.634) % 360
    local ra = deg(math.atan(0.91764 * math.tan(rad(l)))) % 360
    ra = (ra + math.floor(l / 90) * 90 - math.floor(ra / 90) * 90) / 15
    local sin_dec = 0.39782 * math.sin(rad(l))
    local cos_dec = math.cos(math.asin(sin_dec))
    local cos_h = (math.cos(rad(90.833)) - sin_dec * math.sin(rad(lat))) / (cos_dec * math.cos(rad(lat)))
    if cos_h > 1 or cos_h < -1 then return nil, cos_h > 1 end
    local h = deg(math.acos(cos_h))
    if rising then h = 360 - h end
    local ut = (h / 15 + ra - 0.06571 * t - 6.622 - lng_hour) % 24
    return math.floor(ut * 60 + tz + 0.5) % DAY
end

--- 按日出日落算夜间窗口 [日落, 日出)。极夜整天是夜，极昼没有夜。
---@param yday number
---@param lat number
---@param lon number
---@param tz number
---@return number from
---@return number to
function NightMode.sunWindow(yday, lat, lon, tz)
    local rise, rise_dark = sunEvent(yday, lat, lon, tz, true)
    local set, set_dark = sunEvent(yday, lat, lon, tz, false)
    if rise and set then return set, rise end
    if rise_dark or set_dark then return 0, DAY end
    return 0, 0
end

--- minute 是否落在夜间窗口 [from, to)；可跨零点，from == to 表示没有夜晚。
---@param minute number
---@param from number
---@param to number
---@return boolean
function NightMode.isNight(minute, from, to)
    if from <= to then return minute >= from and minute < to end
    return minute >= from or minute < to
end

--- 距下一个切换点（from / to / 零点重算）的秒数，至少 1 秒。
---@param minute number
---@param sec number
---@param from number
---@param to number
---@return number
function NightMode.nextDelay(minute, sec, from, to)
    local wait = DAY
    for _idx, mark in ipairs({ from, to, DAY }) do
        local d = (mark - minute) % DAY
        if d == 0 then d = DAY end
        if d < wait then wait = d end
    end
    return math.max(1, wait * 60 - sec)
end

---@param now number
---@return number
local function tzMinutes(now)
    local utc = os.date("!*t", now)
    utc.isdst = os.date("*t", now).isdst
    return os.difftime(now, os.time(utc)) / 60
end

--- 由当地日出时刻（"06:06 AM" / "06:06"）反推当地时区偏移（分钟，取整到 15 分钟）；解析不了或极昼极夜返回 nil。
--- 不用设备时区：不少 Kindle 时区停在出厂的美东、时钟是手动拨成本地的，设备算出的偏移会差半天。
---@param sunrise string|nil
---@param yday number
---@param lat number
---@param lon number
---@return number|nil
function NightMode.siteTz(sunrise, yday, lat, lon)
    local h, m, ap = (sunrise or ""):match("^(%d+):(%d+)%s*([AP]?M?)$")
    local utc = h and sunEvent(yday, lat, lon, 0, true)
    if not utc then return nil end
    h = tonumber(h)
    if ap == "AM" or ap == "PM" then h = h % 12 + (ap == "PM" and 12 or 0) end
    local d = (h * 60 + tonumber(m) - utc) % DAY
    if d > 14 * 60 then d = d - DAY end
    return math.floor(d / 15 + 0.5) * 15
end

--- 今天的夜间窗口；关闭时返回 nil。
---@param now number|nil
---@return number|nil from
---@return number|nil to
function NightMode.window(now)
    local conf = MoonSettings.get("features.nightmode")
    if conf.auto_night == "schedule" then
        return conf.auto_night_from, conf.auto_night_to
    end
    if conf.auto_night == "sun" then
        now = now or os.time()
        return NightMode.sunWindow(os.date("*t", now).yday, conf.auto_night_lat, conf.auto_night_lon,
            conf.auto_night_tz or tzMinutes(now))
    end
end

--- 设备有光线传感器。只有 Kindle 定义了 hasLightSensor，其他设备没有这个方法。
---@return boolean
function NightMode.hasSensor()
    local Device = require("device")
    return Device.hasLightSensor ~= nil and Device:hasLightSensor()
end

--- 自动亮度的来源；关闭或没有前光时返回 nil。
---@return "sensor"|"clock"|nil
function NightMode.lightSource()
    if not MoonSettings.get("features.nightmode").auto_light then return nil end
    if not require("device"):hasFrontlight() then return nil end
    return NightMode.hasSensor() and "sensor" or "clock"
end

--- minute 所在时段序号（1 起）与距下一时段起点的分钟数。
---@param minute number
---@return number index
---@return number remain
function NightMode.period(minute)
    local starts = NightMode.PERIOD_STARTS
    local i = #starts
    while starts[i] > minute do i = i - 1 end
    return i, (starts[i + 1] or DAY) - minute
end

--- 按时段（白天再乘天气倍率）算目标亮度与下次检查的秒数；白天至少每小时重看一次天气。
---@param percents number[]
---@return number percent
---@return number delay
---@return boolean daylight
local function clockTarget(percents)
    local t = os.date("*t")
    local i, remain = NightMode.period(t.hour * 60 + t.min)
    local delay = remain * 60 - t.sec
    if not DAYLIGHT[i] then return percents[i], math.max(1, delay), false end
    return math.min(100, math.floor(percents[i] * gain + 0.5)), math.max(1, math.min(delay, WEATHER_INTERVAL)), true
end

--- 读环境光档位或按时段估算，目标亮度变了才设，然后排下一次读取（传感器轮询，时段等到下一个起点）。
NightMode.sense = Guard.wrap("nightmode sense", function()
    local UIManager = require("ui/uimanager")
    UIManager:unschedule(NightMode.sense)
    local source = NightMode.lightSource()
    if not source then
        last_percent, applied = nil, nil
        return
    end
    local conf = MoonSettings.get("features.nightmode")
    local percent, delay, daylight
    if source == "sensor" then
        percent, delay = conf.auto_light_levels[require("device"):ambientBrightnessLevel() + 1], SENSOR_INTERVAL
    else
        percent, delay, daylight = clockTarget(conf.auto_light_periods)
    end
    if percent ~= last_percent then
        local Panel = require("features.panel.desktop")
        last_percent, applied = percent, nil
        Panel.setLevel("brightness", percent / 100)
        applied = Panel.lightPercent("brightness")
    end
    UIManager:scheduleIn(delay, NightMode.sense)
    if daylight then NightMode.refreshWeather() end
end)

--- 取当前天气（只读缓存并订阅，不自己拉网：首页放了天气组件才会有数据）。没有数据时倍率为 1。
function NightMode.refreshWeather()
    local Weather = require("online.weather")
    local home = MoonSettings.get("desktop.pages.home")
    Weather.city = Text.trim(home.home_weather_city)
    Weather.source = home.home_weather_source
    local function apply(wx)
        local g = WEATHER_GAIN[Weather.iconKey(wx and wx.code, wx and wx.desc)] or 1
        if g == gain then return end
        gain = g
        NightMode.sense()
    end
    apply(Weather:current())
    if not wx_watch then
        wx_watch = apply
        Weather:watch(wx_watch)
    end
end

--- 前光变化（FrontlightStateChanged，同步广播）：灯亮着且亮度不是自动设的值，就是用户手动调了，关掉自动亮度。
--- 关灯不算：休眠和自动设 0% 都会关灯；改色温不动亮度。
function NightMode.onFrontlightChanged()
    if not applied or require("device"):getPowerDevice():isFrontlightOff() then return end
    if require("features.panel.desktop").lightPercent("brightness") == applied then return end
    NightMode.setLight(false)
end

--- 亮度设置改了：立刻按当前档位 / 时段重设一次亮度，不碰夜间模式。
function NightMode.applyLight()
    last_percent = nil
    NightMode.sense()
end

--- 开关自动亮度并立即生效。
---@param on boolean
function NightMode.setLight(on)
    local conf = MoonSettings.get("features.nightmode")
    conf.auto_light = on
    MoonSettings.save("features.nightmode")
    NightMode.applyLight()
end

--- 按当前时刻判定昼夜，状态变了才切，然后排到下一个切换点。
NightMode.tick = Guard.wrap("nightmode tick", function()
    local UIManager = require("ui/uimanager")
    UIManager:unschedule(NightMode.tick)
    local now = os.time()
    local from, to = NightMode.window(now)
    if not from then
        last = nil
        return
    end
    local t = os.date("*t", now)
    local minute = t.hour * 60 + t.min
    local night = NightMode.isNight(minute, from, to)
    if night ~= last then
        last = night
        UIManager:broadcastEvent(require("ui/event"):new("SetNightMode", night))
    end
    UIManager:scheduleIn(NightMode.nextDelay(minute, t.sec, from, to), NightMode.tick)
end)

--- 切换模式并立即按新规则应用一次。
---@param mode "off"|"schedule"|"sun"
function NightMode.setMode(mode)
    local conf = MoonSettings.get("features.nightmode")
    conf.auto_night = mode
    MoonSettings.save("features.nightmode")
    last = nil
    NightMode.tick()
end

--- 经天气接口取经纬度与当地时区并落盘（时区取不到时清掉，回落设备时区）。天气地点留空时按 IP。
--- 已有未过期缓存就当场结束（无坐标算失败）；离线直接失败（任务离线只排队不通知）；否则 ensure。
---@param cb fun(ok: boolean, city: string|nil)
function NightMode.locate(cb)
    local Weather = require("online.weather")
    local home = MoonSettings.get("desktop.pages.home")
    Weather.city = Text.trim(home.home_weather_city)
    Weather.source = home.home_weather_source
    local function finish(wx)
        if not (wx and wx.latitude and wx.longitude) then return cb(false) end
        local conf = MoonSettings.get("features.nightmode")
        conf.auto_night_lat, conf.auto_night_lon = wx.latitude, wx.longitude
        conf.auto_night_tz = NightMode.siteTz(wx.sunrise, os.date("*t").yday, wx.latitude, wx.longitude)
        MoonSettings.save("features.nightmode")
        cb(true, wx.city)
    end
    local cached = Weather:current()
    if cached then return finish(cached) end
    if not require("ui/network/manager"):isConnected() then return cb(false) end
    local function once(data)
        Weather:unwatch(once)
        finish(data)
    end
    Weather:watch(once)
    Weather:ensure()
end

-- ── 生命周期（Features 钩子）───────────────────────

--- 字形蒙版走 colorblit。夜间屏幕 inverse=1 时 C 通道直接拒绝，整段文字退回逐像素。
--- 蒙版只是透明度，不能把像素反色（反了字就没了）。跟上标志后走 C，颜色按 Lua 那条
--- 预先反一次：C 写原始字节，不看 inverse。
local function alignColorBlits()
    local Blitbuffer = require("ffi/blitbuffer")
    local function install(mt)
        if type(mt) ~= "table" or mt._moon_color then return end
        local raw = mt.__index
        if type(raw) ~= "function" then return end
        local cache = {}
        local function wrapped(rgb, fn)
            return function(self, source, dest_x, dest_y, offs_x, offs_y, width, height, color)
                -- 没有 C 贴图（Kindle 4 等）：Lua 路径自己按标志反色，蒙版标志被改就是反相字形。
                if not Blitbuffer:getUseCBB() then
                    return fn(self, source, dest_x, dest_y, offs_x, offs_y, width, height, color)
                end
                if source and source.setInverse and self.getInverse
                        and self:getInverse() ~= source:getInverse() then
                    source:setInverse(self:getInverse())
                end
                -- Android 的 C 通道也不看 inverse，但整屏在送显时反色一次：这里再预反就成了两次。
                if color and not os.getenv("IS_ANDROID") and self.canUseCbbTogether
                        and self:canUseCbbTogether(source) and self:getInverse() == 1 then
                    local got = rgb and color:getColorRGB32() or color:getColor8A()
                    color = got:invert()
                end
                return fn(self, source, dest_x, dest_y, offs_x, offs_y, width, height, color)
            end
        end
        mt._moon_color = true
        mt.__index = function(self, key)
            if key == "colorblitFrom" or key == "colorblitFromRGB32" then
                local fn = cache[key]
                if not fn then
                    fn = wrapped(key == "colorblitFromRGB32", raw(self, key))
                    cache[key] = fn
                end
                return fn
            end
            return raw(self, key)
        end
    end
    for id = 0, 6 do
        local ok, buf = pcall(Blitbuffer.new, 1, 1, id)
        if ok and buf then
            install(debug.getmetatable(buf))
            buf:free()
        end
    end
end

--- 软件夜间把屏幕缓冲标成 inverse。图片位图没跟上时，C 贴图整块退回 Lua，
--- 换一页书库封面就要一秒以上。像素反一次再贴，观感和逐像素那条相同。
local function alignImageBlits()
    local ImageWidget = require("ui/widget/imagewidget")
    if ImageWidget._moon_align then return end
    ImageWidget._moon_align = ImageWidget.paintTo
    function ImageWidget:paintTo(bb, x, y)
        -- Android 整屏在送显时反色一次，这里再预反图标就成了两次。
        if not self.hide and bb.getInverse and not os.getenv("IS_ANDROID") then
            self:getSize()
            local src = self._bb
            if src and src.setInverse and bb:getInverse() ~= src:getInverse() then
                -- 标志已经是 1 时 invertRect 走 Lua。BB8 封面的 stride 是 size_t，
                -- for 上界不是 number，图书馆一绘制就崩。先清回 0，反色走 C。
                if src:getInverse() ~= 0 then src:setInverse(0) end
                src:invertRect(0, 0, src:getWidth(), src:getHeight())
                if bb:getInverse() ~= src:getInverse() then src:setInverse(bb:getInverse()) end
            end
        end
        return ImageWidget._moon_align(self, bb, x, y)
    end
end

--- 软件夜间屏幕 inverse=1，crengine 页缓冲 inverse=0。
--- 这一下 blitFrom 对不上，整页退回 Lua 逐像素，翻页是一秒级。
--- cre 不看 inverse，开画前把标志清回 0（这一页会整块盖掉旧像素）。
--- 贴屏前在标志仍为 0 时整页反一次（这条走 C），再对齐标志，两端一致走 memcpy。
--- 硬件夜间 / Android 的 C 通道本来就不看 inverse。BB4 的 C 贴图是空操作，留在 Lua。
local function alignDocumentBlit()
    local ok, CreDocument = pcall(require, "document/credocument")
    if not ok or type(CreDocument) ~= "table" or CreDocument._moon_night_blit then return end
    local orig = CreDocument.drawCurrentView
    if type(orig) ~= "function" then return end
    local bb4 = require("ffi/blitbuffer").TYPE_BB4
    CreDocument._moon_night_blit = orig
    function CreDocument:drawCurrentView(target, x, y, rect, pos)
        local buffer = self.buffer
        if buffer and buffer.setInverse and buffer:getInverse() ~= 0 then
            buffer:setInverse(0)
        end
        local fast = target and target.getInverse and target:getInverse() == 1
            and target.getType and target:getType() ~= bb4
            and not (target.canUseCbb and target:canUseCbb())
        if not fast then
            return orig(self, target, x, y, rect, pos)
        end
        -- ffi.metatype 的 __index 是 C 函数，方法表上的 blitFrom 替换不到。
        -- 这一次开画期间换掉 __index，贴完立刻还原。
        local mt = debug.getmetatable(target)
        local prev = mt and mt.__index
        if type(prev) ~= "function" and type(prev) ~= "table" then
            return orig(self, target, x, y, rect, pos)
        end
        local function lookup(obj, key)
            if type(prev) == "function" then return prev(obj, key) end
            return prev[key]
        end
        mt.__index = function(obj, key)
            if key ~= "blitFrom" then return lookup(obj, key) end
            return function(dest, source, ...)
                mt.__index = prev
                if source and source.invertRect and source.getInverse and source:getInverse() == 0 then
                    source:invertRect(0, 0, source:getWidth(), source:getHeight())
                    source:setInverse(1)
                end
                return lookup(dest, "blitFrom")(dest, source, ...)
            end
        end
        local drew, err = pcall(orig, self, target, x, y, rect, pos)
        mt.__index = prev
        if not drew then error(err, 0) end
    end
end

--- 插件 onCreate：FM / Reader 两个实例都会调，tick 幂等。
NightMode.alignColorBlits = alignColorBlits
NightMode.alignDocumentBlit = alignDocumentBlit
NightMode.alignImageBlits = alignImageBlits

function NightMode.onCreate()
    require("utils.night").install()
    alignImageBlits()
    alignColorBlits()
    alignDocumentBlit()
    local UIManager = require("ui/uimanager")
    UIManager:nextTick(NightMode.tick)
    UIManager:nextTick(NightMode.sense)
end

function NightMode.onSuspend()
    local UIManager = require("ui/uimanager")
    UIManager:unschedule(NightMode.tick)
    UIManager:unschedule(NightMode.sense)
end

--- 唤醒：睡眠期间跨过切换点就补切，环境光换档 / 跨时段就调亮度，都没变不动。
function NightMode.onResume()
    NightMode.tick()
    NightMode.sense()
end

NightMode.events = {
    FrontlightStateChanged = NightMode.onFrontlightChanged,
}

return NightMode
