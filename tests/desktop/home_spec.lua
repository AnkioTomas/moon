--[[--
首页拼装器：首显按屏高分页落盘；每次 updateView 新建整页；组件 resume / pause 只看「首页前台 + 本页可见」；
翻页 / 滑动 / 编辑 / 删除 / 添加都经 desktop:updateView 重建；暂停退出编辑并保存；换源不重复重建。
@module tests.desktop.home_spec
--]]
---@diagnostic disable: undefined-field, missing-fields, redundant-parameter, missing-parameter, inject-field, assign-type-mismatch, param-type-mismatch, cast-type-mismatch, return-type-mismatch, cast-local-type

local Assert = require("support.assert")
local Kit = require("support.widget_stubs")
Kit.install("paper")
local Themed = require("support.theme_stubs")
Themed.install()

local Widget = require("ui/widget/widget")
local Base = require("desktop.pages.home.base")

local log, heights, events = {}, {}, {}
local IDS = {
    "clock", "weather", "clock_weather", "weather_forecast", "stats", "tiles", "heatmap", "calendar", "calendar_day", "hitokoto", "excerpt",
    "history", "news", "recent_hero", "recent_list", "recent_cards", "random", "shelf",
}
for _, id in ipairs(IDS) do
    package.preload["desktop.pages.home." .. id] = function()
        local M = setmetatable({ id = id, label = id }, Base)
        M.__index = M
        function M:heightRange() return { height = heights[id] or 300 } end
        function M:createWidget() return Widget:new{ dimen = { w = self.opts.width, h = self.opts.height } } end
        function M:onActivate() log[#log + 1] = id .. ".resume" end
        function M:onDeactivate() log[#log + 1] = id .. ".pause" end
        function M:onDestroy() log[#log + 1] = id .. ".destroy" end
        function M:onEvent(event) events[#events + 1] = id .. ":" .. event end
        if id == "weather" then function M:showSettings(d) self.settings_for = d end end
        return M
    end
end

Kit.sections.home = {}
local Home = require("desktop.pages.home")
local Registry = require("desktop.pages.home.registry")

local desktop = { tab = "home", closed = false, updates = 0 }
function desktop:ctx() return { desktop = self, width = 600, height = 800, source = self.source } end
function desktop:updateView()
    self.updates = self.updates + 1
    self.root = self.home:updateView()
end
local home = Home:new{ desktop = desktop }
desktop.home = home
local function drain() local out = table.concat(log, ","); log = {}; return out end
local function placements() return Registry.widgets() end

do -- 首显：默认只有时间天气和当前阅读，按屏高分页并落盘；未 resume 的首页不启动组件
    Assert.is_nil(Kit.sections.home.home_widgets)
    desktop:updateView()
    local list = placements()
    Assert.len(list, 2)
    Assert.eq(list[1].id, "clock_weather")
    Assert.eq(list[2].id, "recent_hero")
    Assert.eq(list[1].page, 1)
    Assert.eq(list[2].page, 1)
    Assert.eq(home.pages, 1)
    Assert.is_true(home.visible.clock_weather and home.visible.recent_hero)
    Assert.is_nil(home.visible.clock)
    Assert.eq(drain(), "", "首页不在前台不启动组件")
    Assert.eq(desktop.root:getSize().h, 800)

    Registry.saveWidgets({
        { id = "recent_hero", page = 1, order = 1, height = "default" },
        { id = "recent_list", page = 2, order = 1, height = "default" },
    })
    desktop:updateView()
    Assert.eq(home.pages, 2)
    Assert.is_nil(home.components.clock_weather, "移出布局的组件退役")
    Assert.matches(drain(), "clock_weather%.destroy")
    desktop.updates = 1
end

do -- switchTab 语义：activate(true) 只记前台，紧随其后的 updateView 启动本页组件
    home:activate(true)
    Assert.eq(desktop.updates, 1, "传 changed 不自己重建")
    desktop:updateView()
    Assert.eq(drain(), "recent_hero.resume")
    home:activate()
    Assert.eq(desktop.updates, 2, "唤醒由 Desktop:activate 统一重建，页自己不再重建")
    Assert.eq(drain(), "", "已活跃的组件不重复 resume")
end

do -- 翻页：离开的页暂停，新页恢复；越界不重建；滑动同翻页
    home:turn(1)
    Assert.eq(home.page, 2)
    Assert.eq(drain(), "recent_hero.pause,recent_list.resume")
    local before = desktop.updates
    home:turn(1)
    Assert.eq(desktop.updates, before, "越界不重建")
    home:onEvent("swipe", { direction = "east" })
    Assert.eq(home.page, 1)
    Assert.eq(drain(), "recent_list.pause,recent_hero.resume")
    local pager = Kit.buttons(desktop.root)
    pager[#pager].callback()
    Assert.eq(home.page, 2, "翻页条下一页")
    home:onEvent("swipe", { direction = "east" })
    drain()
end

do -- 事件：转给组件；home_refresh / detail_dirty 重建，换源不重建（Desktop 会 switchTab）
    local before = desktop.updates
    home:onEvent("source_changed")
    Assert.eq(desktop.updates, before)
    Assert.contains(events, "recent_hero:source_changed")
    home:onEvent("home_refresh")
    Assert.eq(desktop.updates, before + 1)
    home:onEvent("home_changed")
    Assert.eq(desktop.updates, before + 2)
    desktop.tab = "library"
    home:onEvent("home_refresh")
    Assert.eq(desktop.updates, before + 2, "不在首页前台不重建")
    desktop.tab = "home"
end

do -- 长按进编辑：翻页条中间换成「添加 / 完成」；添加塞不下落新页
    heights.recent_hero, heights.recent_list = 100, 100
    Kit.sections.home.home_widgets = {
        { id = "recent_hero", page = 1, order = 1, height = "default" },
        { id = "recent_list", page = 1, order = 2, height = "default" },
    }
    desktop:updateView()
    drain()
    Assert.is_true(home.visible.recent_list)
    local function arrows()
        local n = 0
        for _, b in ipairs(Kit.buttons(desktop.root)) do
            if b.icon == "chevron_left" or b.icon == "chevron_right" then n = n + 1 end
        end
        return n
    end
    Assert.eq(home.pages, 1)
    Assert.eq(arrows(), 0, "单页底部不显示翻页")
    Assert.eq(desktop.root:getSize().h, 800, "整页高度不变，翻页条的高度还给正文")
    desktop.root:onHoldHomeEdit()
    Assert.is_true(home.editing)
    Assert.eq(arrows(), 2, "编辑态仍显示左右翻页")
    Assert.is_nil(desktop.root.onHoldHomeEdit, "编辑态不再挂长按")
    local texts = {}
    for _, b in ipairs(Kit.buttons(desktop.root)) do texts[#texts + 1] = b.text or b.icon end
    Assert.contains(texts, "添加")
    Assert.contains(texts, "完成")
    Assert.len(Kit.find(desktop.root, function(w) return w.onHomeEditShieldTap ~= nil end), 2, "每个组件盖遮罩")

    for _, b in ipairs(Kit.buttons(desktop.root)) do if b.text == "添加" then b.callback() end end
    local list = Themed.last("list")
    Assert.eq(list.title, "添加组件")
    Assert.len(list.items, #IDS - 2, "只列未摆上的组件")
    heights.news = 700
    for i, item in ipairs(list.items) do if item.text == "news" then Themed.choose(list, i) end end
    local news = placements()[3]
    Assert.eq(news.id, "news")
    Assert.eq(news.page, 2, "当前页塞不下落新页")
    Assert.eq(home.page, 2)
    Assert.not_nil(home.components.news, "新组件实例由 sync 创建")
end

do -- 编辑工具：删除 / 移动 / 高度；设置按钮只给有 showSettings 的组件
    home:turn(-1)
    local bars = Kit.find(desktop.root, function(w) return w.onHomeEditBarTap ~= nil end)
    Assert.len(bars, 2)
    Kit.buttons(bars[2])[2].callback()
    local move = Themed.last("sheet")
    Assert.eq(move.title, "移动组件")
    Assert.is_true(move.items[1].buttons[1].enabled, "第二个可上移")
    Assert.is_false(move.items[1].buttons[2].enabled, "末尾不可下移")
    move.items[1].buttons[1].callback()
    Assert.eq(Registry.widgets()[1].id, "recent_list")

    bars = Kit.find(desktop.root, function(w) return w.onHomeEditBarTap ~= nil end)
    Kit.buttons(bars[1])[3].callback()
    Themed.last("list").items[2].callback()
    Assert.eq(Registry.widgets()[1].height, "fill")

    drain()
    Kit.buttons(bars[2])[1].callback()
    Assert.is_nil(home.components.recent_hero, "删除后退役实例")
    Assert.matches(drain(), "recent_hero%.pause,recent_hero%.destroy", "删除走完暂停 + 销毁")
end

do -- 允许删光：空首页保持空白、可再添加，重载不回填默认
    local bars = Kit.find(desktop.root, function(w) return w.onHomeEditBarTap ~= nil end)
    while #bars > 0 do
        Kit.buttons(bars[1])[1].callback()
        bars = Kit.find(desktop.root, function(w) return w.onHomeEditBarTap ~= nil end)
    end
    Assert.len(Registry.widgets(), 0, "最后一个组件也可以删掉")
    Assert.len(Kit.sections.home.home_widgets, 0, "空数组落盘")
    Assert.is_nil(Themed.last("toast"), "删空不弹提示")
    Assert.eq(home.pages, 1)
    Assert.eq(desktop.root:getSize().h, 800)
    local texts = {}
    for _, b in ipairs(Kit.buttons(desktop.root)) do texts[#texts + 1] = b.text or b.icon end
    Assert.contains(texts, "添加", "空状态仍可添加")
    Assert.contains(texts, "完成", "空状态仍可退出编辑")

    home:exitEdit()
    Assert.is_false(home.editing)
    Assert.is_nil(next(home.visible), "浏览态空首页没有组件")
    Assert.not_nil(desktop.root.onHoldHomeEdit, "空白区域长按仍可进编辑")
    -- 模拟重新打开：再读一次已落盘的空配置。
    Assert.len(Registry.widgets(), 0)
    Assert.is_false(Registry.needsLayout(), "空表不是未初始化")
    desktop:updateView()
    Assert.len(Registry.widgets(), 0, "重载空配置不回填默认")
    Assert.len(Kit.sections.home.home_widgets, 0)

    desktop.root:onHoldHomeEdit()
    Assert.is_true(home.editing)
    for _, b in ipairs(Kit.buttons(desktop.root)) do if b.text == "添加" then b.callback() end end
    local add = Themed.last("list")
    Assert.eq(add.title, "添加组件")
    Assert.len(add.items, #IDS, "空首页可把全部组件加回来")
    heights.clock = 80
    Themed.choose(add, 1)
    Assert.eq(Registry.widgets()[1].id, add.items[1].value)
    Assert.len(Registry.widgets(), 1)
    Assert.not_nil(home.components[Registry.widgets()[1].id])
end

do -- 暂停退出编辑并保存；销毁全部组件
    Assert.is_true(home.editing)
    home:deactivate()
    Assert.is_false(home.editing)
    Assert.is_false(home.active)
    for _, child in pairs(home.components) do Assert.is_false(child.active) end
    home:destroy()
    Assert.is_nil(next(home.components))
end

do -- 未构建的跨页组件（ctx 为 nil，如第三方扩展组件）不收 onEvent，避免 nil ctx 报错
    local fresh = Home:new{ desktop = desktop }
    fresh.active = true
    Kit.sections.home.home_widgets = {
        { id = "recent_hero", page = 1, order = 1, height = "default" },
        { id = "recent_list", page = 2, order = 1, height = "default" },
    }
    heights.recent_hero, heights.recent_list = 400, 400
    events = {}
    fresh:updateView()
    -- 第 2 页的 recent_list 尚未 build，ctx 仍为 nil
    Assert.not_nil(fresh.components.recent_hero.ctx)
    Assert.is_nil(fresh.components.recent_list.ctx)
    fresh:onEvent("shelf_changed")
    Assert.contains(events, "recent_hero:shelf_changed")
    local leaked = false
    for _idx, ev in ipairs(events) do
        if ev == "recent_list:shelf_changed" then leaked = true end
    end
    Assert.is_false(leaked, "ctx 为 nil 的未构建组件不得收到 onEvent")
    fresh:destroy()
    Assert.is_nil(next(fresh.components))
end
