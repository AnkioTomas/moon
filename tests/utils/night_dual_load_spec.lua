--[[--
utils.night 被加载两份时，Screen.moon_in_desktop 在副本间共享，
离开桌面后阅读页切换夜间模式必须正确翻转 Screen.night_mode（#233）。

@module tests.utils.night_dual_load_spec
--]]

local Assert = require("support.assert")

local raw_toggles = 0
local Screen = {
    night_mode = false,
    toggleNightMode = function(self)
        raw_toggles = raw_toggles + 1
        self.night_mode = not self.night_mode
    end,
}
package.loaded["device"] = { screen = Screen }
package.loaded["ui/uimanager"] = {
    _window_stack = {},
    setDirty = function() end,
    nextTick = function(_self, fn) fn() end,
}

-- 加载副本 A（模拟 FM/桌面侧）并进入桌面
package.loaded["utils.night"] = nil
local NightA = require("utils.night")
NightA.setDesktop(true)
Assert.is_true(Screen.moon_in_desktop)

-- 加载副本 B（模拟阅读器侧二次加载）并离开桌面
package.loaded["utils.night"] = nil
local NightB = require("utils.night")
NightB.setDesktop(false)
Assert.is_false(Screen.moon_in_desktop)

-- 阅读页触发夜间模式切换：Screen.toggleNightMode（由副本 A 安装）必须看到 in_desktop == false 并真正反色
Screen:toggleNightMode()
Assert.is_true(Screen.moon_night)
Assert.is_true(Screen.night_mode, "离开桌面后开启夜间模式必须翻转 Screen.night_mode")
Assert.eq(raw_toggles, 1)
