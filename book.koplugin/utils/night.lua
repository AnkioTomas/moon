--[[--
夜间模式：月读不反色。

KOReader 夜间模式整屏反色（软件 inverse 标志或面板硬件反色）。月读接管：
月读桌面里屏幕不反色，昼夜记在 Screen.moon_night；离开桌面（FM、阅读器）仍由 KOReader 整屏反色。设置项 night_mode 仍由 KOReader 的 DeviceListener 保存。

  主题色  取夜间令牌（主题文件的 night 表优先，没写的灰、白类颜色自动翻转明暗）
  图片    画的时候压暗，透明处保持透明
  壁纸    黑底压暗

KOReader 原生控件和排版引擎页面不跟着变。

@module koplugin.book.utils.night
--]]

local Night = {}

--- 夜间图片、壁纸保留的亮度比例。
Night.FACTOR = 0.6

local installed = false

Night.in_desktop = false

local function screen()
    return require("device").screen
end

---@param Screen table|nil
---@return boolean
local function inDesktop(Screen)
    if Screen and Screen.moon_in_desktop ~= nil then
        return Screen.moon_in_desktop == true
    end
    return Night.in_desktop == true
end

--- 把屏幕真实反色对齐到「夜间且不在月读桌面」。
local function applyInverse()
    local Screen = screen()
    local want = Screen.moon_night == true and not inDesktop(Screen)
    if (Screen.night_mode == true) ~= want then
        Screen.moon_raw_toggle(Screen)
        require("ui/uimanager"):setDirty("all", "full")
    end
end

--- 桌面显示 / 离开时调用。桌面自己画夜间色，屏幕不反色；离开桌面（FM、阅读器）交回 KOReader 反色。
--- 状态同时写入 Screen.moon_in_desktop，避免模块被加载两份时与 Screen.toggleNightMode 闭包脱节。
---@param shown boolean
function Night.setDesktop(shown)
    Night.install()
    local flag = shown == true
    Night.in_desktop = flag
    local Screen = screen()
    if Screen then
        Screen.moon_in_desktop = flag
        if Screen.moon_raw_toggle then applyInverse() end
    end
end

--- 幂等。启动时 Device 已按设置翻过一次反色，保持原样，进桌面时再翻回去。
function Night.install()
    if installed then return end
    local Screen = screen()
    if not Screen or not Screen.toggleNightMode then return end
    installed = true
    -- 月读的加载器可能把本文件加载两份，状态以 Screen 上的为准，别重置。
    if Screen.moon_night ~= nil then return end
    Screen.moon_night = Screen.night_mode == true
    Screen.moon_raw_toggle = Screen.toggleNightMode
    Screen.toggleNightMode = function(self)
        self.moon_night = not self.moon_night
        applyInverse()
        -- 颜色在建控件时取，昼夜切换后要让桌面重建
        local UIManager = require("ui/uimanager")
        UIManager:nextTick(function()
            for _i, win in ipairs(UIManager._window_stack) do
                local w = win.widget
                if w and w.name == "book_desktop" and w.updateView then w:updateView() end
            end
        end)
    end
end

---@return boolean
function Night.on()
    Night.install()
    local Screen = screen()
    return Screen ~= nil and Screen.moon_night == true and inDesktop(Screen)
end

Night.install()

return Night
