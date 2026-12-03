--[[--
wallpaper：经 desktop.backdrop / modal.backdrop 挂点接入；没开不画，hollow 摘掉纯底色层并可还原。
@module tests.features.wallpaper.init_spec
--]]
---@diagnostic disable: missing-fields

local Assert = require("support.assert")
local Stubs = require("support.stubs")

Stubs.install()
local conf = { wallpaper_enabled = true, wallpaper_desktop = true, wallpaper_dialog = true }
package.loaded["utils.settings"] = {
    get = function(owner) assert(owner == "features.wallpaper"); return conf end,
    save = function() end,
}

package.loaded["device"] = {
    screen = {
        getWidth = function() return 100 end,
        getHeight = function() return 100 end,
        -- PW6/MTK：partial 默认 = REAGL(GLR16=4)
        waveform_partial = 4,
        waveform_reagl = 4,
    },
    isMTK = function() return true end,
}
package.loaded["utils.image"] = {
    ok = function() return true end,
    suffix = function(name) return name:match("%.png$") end,
}
package.loaded["utils.paths"] = { screensaverDir = function() return "/nonexistent" end }

local Ext = require("utils.extension")
Ext.reset()
package.loaded["features.wallpaper"] = nil
local Wallpaper = require("features.wallpaper")

local desktop = Ext.last("desktop.backdrop")
Assert.is_true(desktop ~= nil)
Assert.is_true(Ext.last("modal.backdrop") ~= nil)
Assert.is_false(desktop.skip_page_bg("home"))

local function tree()
    return { { box_w = 1, style = { bg = 1 } }, { box_w = 1, style = { bg = 1, radius = 4 } } }
end

-- 没选图源：不铺、不摘底色
do
    local page = tree()
    desktop.content(page)
    Assert.is_true(page[1].style.bg == 1)
    Assert.eq(Wallpaper.paintWindow({}, 0, 0, 10, 10, "dialog"), false)
end

-- 选了图源：只摘「只有 bg」的层，带圆角的卡片样式保留；关掉后还原
do
    conf.wallpaper_custom_image = "/tmp/g.png"
    Wallpaper.invalidate()
    local page = tree()
    Assert.is_true(Wallpaper.hollow(page, "desktop"))
    Assert.is_nil(page[1].style.bg)
    Assert.eq(page[2].style.radius, 4)
    conf.wallpaper_enabled = false
    Wallpaper.hollow(page, "desktop")
    Assert.eq(page[1].style.bg, 1)
end

-- 底色就是内容的方块（keep_bg）不摘
do
    conf.wallpaper_custom_image, conf.wallpaper_enabled, conf.wallpaper_desktop = "/tmp/g.png", true, true
    Wallpaper.invalidate()
    local page = { { box_w = 1, style = { bg = 1 }, keep_bg = true }, { box_w = 1, style = { bg = 1 } } }
    Wallpaper.hollow(page, "desktop")
    Assert.eq(page[1].style.bg, 1)
    Assert.is_nil(page[2].style.bg)
end

-- 作用面：没单独存过的界面沿用旧开关；单独关某一页不影响其它页
do
    conf.wallpaper_custom_image, conf.wallpaper_enabled = "/tmp/g.png", true
    conf.wallpaper_desktop, conf.wallpaper_dialog = true, false
    Wallpaper.invalidate()
    Assert.is_true(Wallpaper.enabled("home"))
    Assert.is_true(Wallpaper.enabled("subscribe"), "订阅页沿用桌面壁纸")
    Assert.is_true(Wallpaper.enabled("opds"))
    Assert.is_true(not Wallpaper.enabled("settings"))
    conf.wallpaper_settings = false
    conf.wallpaper_dialog = true
    Assert.is_true(not Wallpaper.enabled("settings"))
    Assert.is_true(Wallpaper.enabled("dialog"))
    Wallpaper.setScope("home", false)
    Assert.is_true(not Wallpaper.enabled("home"))
    Assert.is_true(Wallpaper.enabled("library"))
    -- 阅读页默认不开，不沿用旧开关
    Assert.is_true(not Wallpaper.enabled("reader"))
end

-- 专用图：没有全局图时只有设了专用图的界面铺；清除后回到全局
do
    conf.wallpaper_custom_image, conf.wallpaper_home, conf.wallpaper_library = nil, true, true
    Wallpaper.invalidate()
    Assert.is_true(not Wallpaper.enabled("home"))
    Wallpaper.setOverride("home", "image", "/tmp/own.png")
    Assert.is_true(Wallpaper.enabled("home"))
    Assert.is_true(not Wallpaper.enabled("library"))
    Wallpaper.setOverride("home", "image", nil)
    Assert.is_true(not Wallpaper.enabled("home"))
end

-- 铺法与透明度：界面没覆盖就跟全局，覆盖后只影响它自己
do
    Wallpaper.setOpacity(60)
    Assert.eq(Wallpaper.opacity("library"), 60)
    Wallpaper.setOverride("library", "opacity", 30)
    Assert.eq(Wallpaper.opacity("library"), 30)
    Assert.eq(Wallpaper.opacity("home"), 60)
    Wallpaper.setOverride("library", "opacity", nil)
    Assert.eq(Wallpaper.opacity("library"), 60)
    -- 布尔覆盖不能当成透明度，否则解码里和数字比较，每帧重解
    Wallpaper.setOverride("library", "opacity", true)
    Assert.eq(Wallpaper.opacity("library"), 60)
    Wallpaper.setOverride("library", "opacity", nil)
end

-- 文件夹壁纸（全局与单个界面都可以是文件夹）：同一轮固定，唤醒后换一张
do
    local dir = os.tmpname()
    os.remove(dir)
    os.execute("mkdir -p " .. dir)
    for _idx, name in ipairs({ "a.png", "b.png", "c.txt" }) do io.open(dir .. "/" .. name, "w"):close() end
    Wallpaper.setImage(dir)
    local first = Wallpaper.path()
    Assert.is_true(first == dir .. "/a.png" or first == dir .. "/b.png")
    Assert.eq(Wallpaper.path(), first, "同一轮固定")
    Wallpaper.onResume()
    Assert.is_true(Wallpaper.path() ~= first, "唤醒后换另一张")
    Wallpaper.setImage("/tmp/g.png")
    Wallpaper.setOverride("library", "image", dir)
    local own = Wallpaper.path("library")
    Assert.is_true(own == dir .. "/a.png" or own == dir .. "/b.png")
    Assert.eq(Wallpaper.path("home"), "/tmp/g.png", "其它界面仍用全局图")
    Wallpaper.setOverride("library", "image", nil)
    os.execute("rm -rf " .. dir)
end

-- 真实组件的指示条和统计柱不是页面背景，透底后仍须绘制。
do
    local Kit = require("support.widget_stubs")
    Kit.install("paper")
    local Theme = require("ui.themes")
    local Box = require("ui.themes.widgets.box")
    local Tabbar = require("ui.themes.widgets.tabbar")
    local Chart = require("ui.widgets.chart")
    conf.wallpaper_custom_image, conf.wallpaper_enabled, conf.wallpaper_desktop = "/tmp/g.png", true, true
    Wallpaper.invalidate()
    for _idx, color_enabled in ipairs({ false, true }) do
        Kit.color_enabled = color_enabled
        local fill = Theme.current().progress.fill
        local page = Box:new{
            style = { bg = Theme.current().color.page }, width = 300, height = 200,
            Tabbar.widget{
                width = 300, active = "home",
                tabs = { { id = "home", text = "首页", icon = "home" }, { id = "library", text = "书架", icon = "book" } },
            },
            Chart.bars{ width = 300, height = 80, values = { 30, 60 } },
        }
        local content = Kit.find(page, function(widget)
            return widget.box_w ~= nil and widget.style.bg == fill and widget.keep_bg
        end)
        Assert.len(content, 3, "一个选中指示条、两个统计柱")
        Assert.is_true(Wallpaper.hollow(page, "desktop"))
        Assert.is_nil(page.style.bg, "页面底色仍正常透底")
        for _content_idx, widget in ipairs(content) do
            Assert.eq(widget.style.bg, fill, "透底不能抹掉内容色条")
        end
    end
end

-- 阅读壁纸：从 drawn-images 统计扣掉平铺背景整屏，避免被当成正文图片页。
do
    local raw_count, raw_coverage = 1, 1.0
    local document = {
        getDrawnImagesStatistics = function()
            return raw_count, raw_coverage
        end,
    }
    Wallpaper.ignoreReaderBackgroundStats(document)
    Assert.eq(document:getDrawnImagesStatistics(), 0)
    local _count, coverage = document:getDrawnImagesStatistics()
    Assert.eq(coverage, 0)

    raw_count, raw_coverage = 2, 1.25
    Assert.eq(select(1, document:getDrawnImagesStatistics()), 1)
    Assert.eq(select(2, document:getDrawnImagesStatistics()), 0.25)

    raw_count, raw_coverage = 0, 0
    Assert.eq(select(1, document:getDrawnImagesStatistics()), 0)
    Assert.eq(select(2, document:getDrawnImagesStatistics()), 0)

    -- 同一 document 只包一层
    local before = document.getDrawnImagesStatistics
    Wallpaper.ignoreReaderBackgroundStats(document)
    Assert.eq(document.getDrawnImagesStatistics, before)
end

-- 阅读壁纸：REAGL partial 临时降到 GL16，关书还原（否则 MTK 每页 UPD=FULL）。
do
    -- widget_stubs 可能换过 device：补上 MTK 波形字段，demote 读的是 require("device").screen。
    local device = require("device")
    device.isMTK = device.isMTK or function() return true end
    local screen = device.screen
    screen.waveform_partial, screen.waveform_reagl = 4, 4
    Wallpaper.demoteReaderReagl()
    Assert.eq(screen.waveform_partial, 3, "REAGL→GL16")
    Wallpaper.demoteReaderReagl()
    Assert.eq(screen.waveform_partial, 3, "重复调用不叠层")
    Wallpaper.restoreReaderPartial()
    Assert.eq(screen.waveform_partial, 4, "关书还原 REAGL")
    Wallpaper.restoreReaderPartial()
    Assert.eq(screen.waveform_partial, 4, "未替换时还原是空操作")

    -- 本机 partial 本来就不是 REAGL：不动
    screen.waveform_partial, screen.waveform_reagl = 5, 4
    Wallpaper.demoteReaderReagl()
    Assert.eq(screen.waveform_partial, 5)
    Wallpaper.restoreReaderPartial()
    Assert.eq(screen.waveform_partial, 5)
end

-- 非全屏弹窗不按整屏 dimen 贴壁纸，否则会盖掉下层页面只剩淡壁纸+网点。
do
    local calls = {}
    local function stub(bb, x, y, w, h, scope)
        calls[#calls + 1] = { scope = scope, w = w, h = h }
        bb.wiped = true
        return true
    end
    local orig = Wallpaper.paintWindow
    Wallpaper.paintWindow = stub
    local backdrop = Ext.last("modal.backdrop")
    local panel = tree()
    local popup = {
        name = "book_theme_confirm",
        mask = true,
        covers_fullscreen = false,
        dimen = { w = 100, h = 100 },
        [1] = panel,
    }
    local bb = { wiped = false }
    backdrop(popup, bb, 0, 0)
    Assert.eq(#calls, 0, "带遮罩的小弹窗不得整屏贴壁纸")
    Assert.is_true(not bb.wiped, "下层画布必须保留")
    Assert.eq(panel[1].style.bg, 1, "未铺壁纸时面板底色还原/保留")

    -- 未标 covers_fullscreen 的弹窗同样不能盖住下层（Confirm / Spin 的默认情况）。
    local implied = { name = "spin", mask = true, dimen = { w = 100, h = 100 }, [1] = tree() }
    local bb_implied = { wiped = false }
    backdrop(implied, bb_implied, 0, 0)
    Assert.eq(#calls, 0, "covers_fullscreen 为空时也不整屏贴壁纸")
    Assert.is_true(not bb_implied.wiped)

    conf.wallpaper_custom_image, conf.wallpaper_enabled = "/tmp/g.png", true
    conf.wallpaper_settings, conf.wallpaper_dialog = true, true
    Wallpaper.invalidate()
    local settings = {
        name = "book_settings_overlay",
        mask = false,
        covers_fullscreen = true,
        dimen = { w = 100, h = 100 },
        [1] = tree(),
    }
    local bb_settings = { wiped = false }
    backdrop(settings, bb_settings, 0, 0)
    Assert.eq(#calls, 1)
    Assert.eq(calls[1].scope, "settings")
    Assert.eq(calls[1].w, 100)
    Assert.eq(calls[1].h, 100)
    Assert.is_true(bb_settings.wiped, "全屏设置页仍铺界面壁纸")
    Wallpaper.paintWindow = orig
end

do -- 阅读页切夜间：菜单发的是 ToggleNightMode，不重铺底部壁纸就停在旧亮度
    local ticks = 0
    package.loaded["ui/uimanager"] = {
        nextTick = function(_, fn) ticks = ticks + 1; return fn end,
    }
    local plugin = { ui = { document = {} } }
    Wallpaper.events.ToggleNightMode(plugin)
    Wallpaper.events.SetNightMode(plugin, false)
    Assert.eq(ticks, 2, "两种切换都要重铺阅读壁纸")
    ticks = 0
    Wallpaper.events.ToggleNightMode({ ui = {} })
    Assert.eq(ticks, 0, "不在阅读页不铺")
end

do -- 开着书关掉阅读背景：已挂上的背景立刻摘掉，不等下次开书
    local set_to, dirty = "unset", 0
    local document = {
        _moon_wallpaper_key = "k",
        setBackgroundImage = function(_, path) set_to = path end,
    }
    package.loaded["ui/uimanager"] = { setDirty = function() dirty = dirty + 1 end }
    package.loaded["apps/reader/readerui"] = { instance = { book = { ui = { document = document } }, document = document } }
    conf.wallpaper_reader = false
    Wallpaper.setScope("reader", false)
    Assert.is_nil(set_to)
    Assert.is_nil(document._moon_wallpaper_key)
    Assert.eq(dirty, 1)
    package.loaded["apps/reader/readerui"] = nil
end
