--[[--
时间天气：左右两栏各占一半，顺序可配；生命周期原样转给两个子组件；设置 Sheet 改顺序后通知首页刷新。
@module tests.desktop.pages.home.clock_weather_spec
--]]
---@diagnostic disable: missing-fields
local Assert = require("support.assert")
local Kit = require("support.widget_stubs")
Kit.install("paper")
local Themed = require("support.theme_stubs")
Themed.install()

Kit.sections.home = { home_clock_weather_order = "weather_left", home_weather_city = "" }
package.preload["utils.text"] = function() return { trim = function(s) return s or "" end } end
local myrl, weather_fetches = 0, 0
package.preload["online.myrl"] = function()
    return {
        current = function() return nil end,
        watch = function() end,
        ensure = function() myrl = myrl + 1 end,
        unwatch = function() end,
    }
end
package.preload["online.weather"] = function()
    return {
        current = function() return nil end,
        watch = function() end,
        ensure = function() weather_fetches = weather_fetches + 1 end,
        unwatch = function() end,
        iconUrl = function(key) return key end,
        upcoming = function() return {} end,
    }
end

local ClockWeather = require("desktop.pages.home.clock_weather")
Assert.eq(ClockWeather.order(), "weather_left")
ClockWeather.saveOrder("clock_left")
Assert.eq(ClockWeather.order(), "clock_left")
ClockWeather.saveOrder("bogus")
Assert.eq(ClockWeather.order(), "weather_left", "未知值回退天气在左")

local comp = ClockWeather:new()
local slot = comp:build({ desktop = {} }, { width = 600, height = 96 })
Assert.eq(slot:getSize().h, 96)
local row = slot[1][1]
Assert.eq(row[1], comp.weather.slot, "天气在左")
Assert.eq(row[3], comp.clock.slot)
Assert.eq(comp.clock.slot:getSize().w, 296, "两栏等分（减去 sm 间距）")

comp:activate()
Assert.is_true(comp.clock.active and comp.weather.active)
Assert.eq(myrl, 0, "时钟已去掉农历，不再拉日报")
Assert.eq(weather_fetches, 1)
comp:onEvent("home_refresh")
Assert.eq(weather_fetches, 2, "首页刷新转给天气")
comp:deactivate()
Assert.is_false(comp.clock.active or comp.weather.active)

ClockWeather.saveOrder("clock_left")
comp:refresh()
Assert.eq(slot[1][1][1], comp.clock.slot, "时间在左")
comp:destroy()
Assert.is_nil(comp.clock)
Assert.is_nil(comp.weather)

local events = {}
ClockWeather:showSettings({ onEvent = function(_, e) events[#events + 1] = e end })
local form = Themed.last("settings")
Assert.eq(form.title, "时间天气")
local rows = form.items({ updateView = function() end })
Assert.eq(rows[1].title, "天气地点")
Assert.eq(rows[2].title, "数据源")
Assert.eq(rows[3].title, "左右顺序")
Assert.eq(rows[3].current, "clock_left")
rows[3].on_select("weather_left")
Assert.eq(ClockWeather.order(), "weather_left")
Assert.eq(events[1], "home_refresh")
rows[1].callback()
Assert.eq(Themed.last("input").title, "天气地点")
