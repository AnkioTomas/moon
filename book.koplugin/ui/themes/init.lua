--[[--
界面主题：纸本 paper / 高对比 bold / 柔和 soft 三套令牌，组件在 ui/themes/widgets。

令牌是纯数据，不依赖 KOReader：
  颜色  8 位灰度（0x00 黑 … 0xFF 白）或 0xRRGGBB，组件经 Theme.color 变成颜色
  尺寸  逻辑像素，组件里经 Theme.px（DPI × ui_scale）
  字号  逻辑字号，组件里经 Theme.face（Font:getFace 自带 DPI，这里只乘 ui_scale）

三套主题的键集合完全一致（tests/ui/themes 校验），组件只读键、不判断主题 id。
当前主题读 ui.ui_theme，未设或写错回落 paper。
彩色渲染开启时，导航、图标、标题、书名和统计共用一个主题色（色板见
ui/themes/palettes.lua，含墨黑）；正文保持黑白。每个色板白天夜间各一个主题色，不支持自定义。
彩色令牌按主题缓存，不改原始灰度令牌。彩屏（Kindle Color / Kaleido）会把颜色
冲淡，主题色在收口处经 Theme.vivid 按 ui.color_saturation（低 / 标准 / 高 / 极致）
补饱和后再派生，存量配置不迁移；缺省「标准」= 原先的 1.7 倍。
「彩色用 accent / 灰度用 muted」走 Theme.chrome，别用 accent > 0xFF（墨黑是 0）。

ui/themes 自成一体：除 KOReader 自带模块与 utils.settings / l10n 外不依赖插件其他 UI 组件。
缩放沿用设置 ui.ui_scale（百分比，100–180，缺省 130），与旧桌面同一个键。

组件在 widgets/：基础件 box / text / icon / button / tap / progress / image / mask；布局件 row / titlebar / tabbar / pager / sections；
弹窗都继承 modal（confirm / toast / sheet / list / input / spin / icon_picker / path_picker / progress_dialog / qr / text_viewer），:show() / :close()。
组件内部取 Theme.current()，调用方不传主题；opts 的 width / height 是物理像素（文件头注明逻辑像素的除外）。
Modal 定位 anchor = center / top / 某个矩形（下拉）；弹窗一律带遮罩，只有全屏页（covers_fullscreen）不画，全局开关 ui.mesh_mask；dismissable、close_on_tap 控制点外关窗。
progress_dialog 点按不关窗，转后台只是关窗；后台任务的前台进度走 workers/ui/task_dialog.follow。
新增组件：放 widgets/，值一律从令牌取、不写死像素，不引用 ui/widgets；新增令牌三套主题同时加（init_spec 校验）。
新增主题：<id>.lua 键集合一致，再加进 Theme.ids。演示页在 book.koplugin/demo/（打包剔除）。

@module koplugin.book.ui.themes
--]]

local Device = require("device")
---@type BlitBufferModule
local Blitbuffer = require("ffi/blitbuffer")
local Font = require("ui/font")
local MoonSettings = require("utils.settings")
local Screen = Device.screen

---@class BookTheme
local Theme = {}

--- 主题 id，顺序即展示顺序。
Theme.ids = { "paper", "bold", "soft" }

local DEFAULT = "paper"
Theme.SCALE_MIN, Theme.SCALE_MAX, Theme.SCALE_STEP = 100, 180, 10
local known = {}
local colored = {}
for _idx, id in ipairs(Theme.ids) do known[id] = true end

--- 取指定主题的令牌表。
---@param id string
---@return table
function Theme.get(id)
    assert(known[id], "unknown ui theme: " .. tostring(id))
    return (require("ui.themes." .. id))
end

--- 当前主题 id。未设或写错回落 paper。
---@return string
function Theme.id()
    local id = MoonSettings.get("ui").ui_theme
    return known[id] and id or DEFAULT
end

--- 写入主题 id。未知 id 不落盘，返回当前 id。
---@param id string|nil
---@return string
function Theme.set(id)
    if not known[id] then return Theme.id() end
    local display = MoonSettings.get("ui")
    display.ui_theme = id
    MoonSettings.save("ui", display)
    return id
end

--- 补饱和倍率（ui.color_saturation）。标准 = 1.7，与改档位前行为一致。
Theme.SATURATION = {
    low = 1.15,
    standard = 1.7,
    high = 2.4,
    max = 3.2,
}

--- 当前补饱和倍率。
---@return number
function Theme.saturationFactor()
    local id = MoonSettings.get("ui").color_saturation
    return Theme.SATURATION[id] or Theme.SATURATION.standard
end

--- 补饱和：绕三通道均值拉开色差。彩色墨水屏的滤光层会把 RGB 往灰里冲，
--- 存量主题色和拿 accent 往灰里掺的派生色都靠它补回来；灰度与等通道色原样返回。
---@param value number 0xRRGGBB 或灰度
---@return number
function Theme.vivid(value)
    if value <= 0xFF then return value end
    local r = math.floor(value / 0x10000)
    local g = math.floor(value / 0x100) % 0x100
    local b = value % 0x100
    local mean = (r + g + b) / 3
    local factor = Theme.saturationFactor()
    local function boost(channel)
        return math.max(0, math.min(0xFF, math.floor(mean + (channel - mean) * factor + 0.5)))
    end
    return boost(r) * 0x10000 + boost(g) * 0x100 + boost(b)
end

--- 彩色渲染是否开启（主题色是否生效）。别用 accent > 0xFF 当代理：墨黑 accent 是 0。
---@return boolean
function Theme.colorful()
    return Screen.isColorEnabled and Screen:isColorEnabled() or false
end

--- 分节标题等「彩色用 accent、灰度用 muted」的取色。
---@param muted number|nil 灰度回退，默认当前主题 muted
---@return number
function Theme.chrome(muted)
    local t = Theme.current()
    if Theme.colorful() then return t.color.accent end
    return muted or t.color.muted
end

local NIGHT_KEYS = {
    page = true, ink = true, accent = true, muted = true, faint = true, disabled = true, rule = true,
    bg = true, border_color = true, shadow_color = true, track = true, fill = true,
}

--- 饱和度低于它的颜色算「偏灰、偏白」，夜间翻转明暗；更艳的颜色保持原样。
local NIGHT_GRAY_SATURATION = 0.25

--- 夜间色：灰度翻转明暗；偏灰偏白的彩色保持色相翻转明度；艳色不动。
---@param value number
---@return number
local function nightValue(value)
    if value <= 0xFF then return 0xFF - value end
    local r, g, b = math.floor(value / 0x10000) / 255, math.floor(value / 0x100) % 0x100 / 255, value % 0x100 / 255
    local max, min = math.max(r, g, b), math.min(r, g, b)
    if max > 0 and (max - min) / max >= NIGHT_GRAY_SATURATION then return value end
    local l = (max + min) / 2
    local d = max - min
    local h, sat = 0, 0
    if d > 0 then
        sat = d / (1 - math.abs(2 * l - 1))
        if max == r then h = ((g - b) / d) % 6
        elseif max == g then h = (b - r) / d + 2
        else h = (r - g) / d + 4 end
    end
    local nl = 1 - l
    local c = (1 - math.abs(2 * nl - 1)) * sat
    local x = c * (1 - math.abs(h % 2 - 1))
    local m = nl - c / 2
    local rr, gg, bb
    if h < 1 then rr, gg, bb = c, x, 0
    elseif h < 2 then rr, gg, bb = x, c, 0
    elseif h < 3 then rr, gg, bb = 0, c, x
    elseif h < 4 then rr, gg, bb = 0, x, c
    elseif h < 5 then rr, gg, bb = x, 0, c
    else rr, gg, bb = c, 0, x end
    local function byte(v) return math.max(0, math.min(255, math.floor((v + m) * 255 + 0.5))) end
    return byte(rr) * 0x10000 + byte(gg) * 0x100 + byte(bb)
end

local function nightCopy(source, override)
    local out = {}
    for key, value in pairs(source) do
        if type(value) == "table" then
            out[key] = nightCopy(value, type(override) == "table" and override[key] or nil)
        elseif type(value) == "number" and NIGHT_KEYS[key] then
            out[key] = nightValue(value)
        else
            out[key] = value
        end
    end
    if type(override) == "table" then
        for key, value in pairs(override) do
            if type(value) == "number" then out[key] = value end
        end
    end
    return out
end

local nighted = setmetatable({}, { __mode = "k" })

--- 夜间令牌：主题文件里的 night 表（同结构，只写要换的颜色）优先，
--- 其余灰、白类颜色自动翻转明暗，艳色保持。
---@param t table
---@return table
local function nightTokens(t)
    local hit = nighted[t]
    if not hit then
        hit = nightCopy(t, t.night)
        hit.id, hit.night = t.id, nil
        nighted[t] = hit
    end
    return hit
end

--- 当前主题令牌表。夜间返回夜间令牌。
---@return table
function Theme.current()
    local day = Theme.currentDay()
    if require("utils.night").on() then return nightTokens(day) end
    return day
end

--- 白天令牌表。彩色时全场共用一个主题色（色板见 ui/themes/palettes.lua）：
--- 按钮、图标、标题、导航、统计全部取 accent——分角色着色实测看不出区别，不值一套管线，别再拆。
---@return table
function Theme.currentDay()
    local base = Theme.get(Theme.id())
    if not Theme.colorful() then return base end
    local conf = MoonSettings.get("ui")
    local signature = tostring(conf.theme_preset) .. ":" .. tostring(conf.color_saturation)
    if not colored[base.id] or colored[base.id].signature ~= signature then
        local palettes = require("ui.themes.palettes")
        local accent = Theme.vivid(palettes.color(conf.theme_preset))
        local night_accent = Theme.vivid(palettes.night(conf.theme_preset))
        local t = {}
        for key, value in pairs(base) do t[key] = value end
        t.color = {}
        for key, value in pairs(base.color) do t.color[key] = value end
        t.color.accent = accent
        t.button = {
            normal = { bg = base.button.normal.bg, ink = accent, border_color = accent },
            -- 主题色一律当深色：主按钮上的字和图标用白，不再按亮度改黑。
            primary = { bg = accent, ink = 0xFF, border_color = accent },
            ghost = { ink = accent },
        }
        t.selected = {
            bg = base.selected.bg == base.color.ink and accent or base.selected.bg,
            ink = base.selected.ink == base.color.ink and accent or base.selected.ink,
            mark = base.selected.mark,
        }
        for _idx, name in ipairs({ "card", "raised", "dialog" }) do
            t[name] = {}
            for key, value in pairs(base[name]) do t[name][key] = value end
            t[name].border_color = accent
        end
        t.progress = {}
        for key, value in pairs(base.progress) do t.progress[key] = value end
        t.progress.fill, t.progress.border_color = accent, accent
        -- 夜间主题色：覆盖到主题自己的 night 表上。主按钮在亮色底上字改深，其余沿用夜间令牌的翻转。
        local night = {}
        local function merge(into, from)
            for key, value in pairs(from or {}) do
                if type(value) == "table" then
                    into[key] = type(into[key]) == "table" and into[key] or {}
                    merge(into[key], value)
                else
                    into[key] = value
                end
            end
        end
        merge(night, base.night)
        local nsel = {}
        if base.selected.bg == base.color.ink then nsel.bg = night_accent end
        if base.selected.ink == base.color.ink then nsel.ink = night_accent end
        merge(night, {
            color = { accent = night_accent },
            button = {
                normal = { ink = night_accent, border_color = night_accent },
                primary = { bg = night_accent, ink = 0, border_color = night_accent },
                ghost = { ink = night_accent },
            },
            selected = nsel,
            card = { border_color = night_accent },
            raised = { border_color = night_accent },
            dialog = { border_color = night_accent },
            progress = { fill = night_accent, border_color = night_accent },
        })
        t.night = night
        colored[base.id] = { signature = signature, tokens = t }
    end
    return colored[base.id].tokens
end

--- 颜色之间插值；不能直接对打包后的 RGB 整数做算术。
---@param from number
---@param to number
---@param fraction number
---@return number
function Theme.mix(from, to, fraction)
    if fraction == 0 then return from end
    if fraction == 1 then return to end
    local function mix(a, b) return math.floor(a + (b - a) * fraction + 0.5) end
    if from <= 0xFF and to <= 0xFF then return mix(from, to) end
    local function channel(value, divisor)
        return value <= 0xFF and value or math.floor(value / divisor) % 0x100
    end
    -- 掺灰本身就掉饱和，彩色结果补回来，否则热力图低档在彩屏上与灰阶无异。
    return Theme.vivid(mix(channel(from, 0x10000), channel(to, 0x10000)) * 0x10000
        + mix(channel(from, 0x100), channel(to, 0x100)) * 0x100
        + mix(channel(from, 1), channel(to, 1)))
end

--- 灰度 / RGB 令牌转绘图颜色；灰度主题保留原来的 Color8 路径。
--- 已经是 Color 对象时原样返回：不能再和 0xFF 比较。
---@param value number|BlitColor
---@return BlitColor
function Theme.color(value)
    if type(value) ~= "number" then return value end
    if value <= 0xFF then return Blitbuffer.Color8(value) end
    return Blitbuffer.ColorRGB32(math.floor(value / 0x10000), math.floor(value / 0x100) % 0x100, value % 0x100, 0xFF)
end

--- 按键设备焦点态：沿控件外沿描一圈 accent 粗边框，内侧再贴一圈页面底色细线。
--- accent 实心的主按钮上外框与按钮同色会隐形，靠这圈内线显出来。焦点指示与控件配色解耦——
--- 不管按钮 / 点击区 / 封面什么底色都是同一种边框，统一由容器（Modal / Desktop）在焦点项 dimen 上画。
---@param bb table Blitbuffer
---@param x number
---@param y number
---@param w number
---@param h number
function Theme.focusBorder(bb, x, y, w, h)
    local t = Theme.current()
    local outer = Theme.px(t.control.border + 1)
    bb:paintBorder(x, y, w, h, outer, Theme.color(t.color.accent), 0)
    bb:paintBorder(x + outer, y + outer, w - outer * 2, h - outer * 2, Theme.px(1), Theme.color(t.color.page), 0)
end

--- 令牌或 Color 是否走 RGB32 绘图路径。Color 对象不能和数字比较。
---@param value any
---@return boolean
function Theme.isRgb(value)
    if type(value) == "number" then return value > 0xFF end
    return not (Blitbuffer.isColor8 and Blitbuffer.isColor8(value))
end

--- 当前 UI 缩放百分比（夹到 100–180）。
---@return number
function Theme.scale()
    local n = tonumber(MoonSettings.get("ui").ui_scale) or 130
    return math.max(Theme.SCALE_MIN, math.min(Theme.SCALE_MAX, n))
end

--- 写入 UI 缩放百分比，夹到 100–180 并按 10 取整。
---@param n number|nil
---@return number
function Theme.setScale(n)
    n = tonumber(n) or 130
    n = math.max(Theme.SCALE_MIN, math.min(Theme.SCALE_MAX, n))
    local step = Theme.SCALE_STEP
    n = math.floor((n + step / 2) / step) * step
    local display = MoonSettings.get("ui")
    display.ui_scale = n
    MoonSettings.save("ui", display)
    return n
end

--- 逻辑像素 → 物理像素（DPI × ui_scale）；0 保持 0，其余至少 1。
---@param n number
---@return number
function Theme.px(n)
    if n <= 0 then return 0 end
    return math.max(1, math.floor(Screen:scaleBySize(n) * Theme.scale() / 100 + 0.5))
end

--- 逻辑字号 → Font 字号（只乘 ui_scale；DPI 由 Font:getFace 自己乘，不能再过 px）。
---@param size number
---@return number
function Theme.fontSize(size)
    return math.max(10, math.floor(size * Theme.scale() / 100 + 0.5))
end

---@param name string Font.fontmap 字面名
---@param size number 逻辑字号
---@return table
function Theme.face(name, size)
    return Font:getFace(name, Theme.fontSize(size))
end

local _root

--- 插件根目录（…/book.koplugin/，带尾斜杠）：图标字体、相对路径图片按它解析。
---@return string
function Theme.root()
    if not _root then
        local src = debug.getinfo(1, "S").source
        _root = src:sub(1, 1) == "@" and src:sub(2):match("(.*/)ui/themes/[^/]+$") or ""
        if _root:sub(1, 1) ~= "/" then
            local cwd = require("libs/libkoreader-lfs").currentdir()
            _root = cwd .. "/" .. _root:gsub("^%./", "")
        end
    end
    return _root
end

return Theme
