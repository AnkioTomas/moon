--[[--
ui/themes 组件测试用的最小 KOReader 控件桩。

只模拟主题组件真实用到的行为：
  - 类：extend / new（new 调 init），InputContainer 每实例一份 key_events / ges_events
  - 尺寸：容器按子件累加，Span / Line / Text 给固定可预测尺寸。
    VerticalGroup / HorizontalGroup 与 KOReader 一样在第一次 getSize 缓存偏移，
    之后追加子件必须 resetLayout，否则 paintTo 对空偏移取值
  - 绘制：容器把坐标传给子件，InputContainer 回写 dimen.x/y（点击命中靠它）
  - UIManager：记录 show / close / setDirty（含 region）/ scheduleIn / unschedule；close 触发 onCloseWidget；nextTick 同步执行
  - 设置：拥有者 ui 即 Kit.display，其余按文件名（拥有者路径末段）读 Kit.sections[name]（spec 自己塞），save 回写
  - 事件：ui/event 给 { handler, args }，控件 handleEvent 先逐子件下发再问自身 handler（同 KOReader）
  - 画布：Kit.canvas() 记录 paintRoundedRect / paintBorder / colorblitFrom(RGB32) 调用，setPixel 计数
  - 字体：ui/font 的 getFace 返回 { name, size }，主题图标 / 遮罩走真实实现

  local Kit = require("support.widget_stubs")
  Kit.install("bold")          -- 每个 spec 顶部调用；主题 id 写进 display.ui_theme
  Kit.use("soft")              -- 切主题（之后新建的组件生效）

@module tests.support.widget_stubs
--]]

local Kit = {}

Kit.SCREEN_W, Kit.SCREEN_H = 600, 800

local Rect = {}
Rect.__index = Rect

--- 点在矩形内（左闭右开）。
function Rect:intersectWith(o)
    return self.x >= o.x and self.x < o.x + o.w and self.y >= o.y and self.y < o.y + o.h
end

local function geom(o)
    return setmetatable(o or {}, Rect)
end

function Rect:copy()
    return geom{ x = self.x, y = self.y, w = self.w, h = self.h }
end

--- 最小类：extend 继承，new 调 _prep 再调 init。
local function class(proto)
    proto.__index = proto
    function proto:extend(sub)
        sub = sub or {}
        sub.__index = sub
        return setmetatable(sub, { __index = self })
    end
    function proto:new(o)
        o = setmetatable(o or {}, self)
        if self._prep then self._prep(o) end
        if o.init then o:init() end
        return o
    end
    return proto
end

--- 事件：同 KOReader WidgetContainer，先按子件顺序下发，没人接再问自己的 handler，任一返回真即停。
local function handleEvent(self, ev)
    for _, child in ipairs(self) do
        if type(child) == "table" and child.handleEvent and child:handleEvent(ev) then return true end
    end
    local handler = self[ev.handler]
    return handler and handler(self, unpack(ev.args)) and true or nil
end

local Widget = class{
    getSize = function(self) return self.dimen end,
    paintTo = function() end,
    handleEvent = handleEvent,
}

-- 同 KOReader：Widget 基类没有 free，WidgetContainer 才有；桩多给会掩盖对自绘控件调 free 的崩溃。
local Container = Widget:extend{
    free = function() end,
    getSize = function(self)
        return self.dimen or (self[1] and self[1]:getSize()) or geom{ w = 0, h = 0 }
    end,
    paintTo = function(self, bb, x, y)
        if self.dimen then self.dimen.x, self.dimen.y = x, y end
        if self[1] then self[1]:paintTo(bb, x, y) end
    end,
}

-- 同 KOReader：依次画全部子件，overlap_offset 是相对左上角的偏移。
local OverlapGroup = Container:extend{
    paintTo = function(self, bb, x, y)
        if self.dimen then self.dimen.x, self.dimen.y = x, y end
        for _idx, child in ipairs(self) do
            local off = child.overlap_offset or { 0, 0 }
            child:paintTo(bb, x + off[1], y + off[2])
        end
    end,
}

local InputContainer = Container:extend{}
function InputContainer._prep(o)
    o.key_events = o.key_events or {}
    o.ges_events = o.ges_events or {}
end

function InputContainer:onKeyPress(key)
    for name, seq in pairs(self.key_events) do
        for _idx, keys in ipairs(seq) do
            if key:match(keys) then
                return self:handleEvent(require("ui/event"):new(seq.event or name, seq.args, key))
            end
        end
    end
end

InputContainer.onKeyRepeat = InputContainer.onKeyPress

function InputContainer:onGesture(ges)
    for name, seq in pairs(self.ges_events) do
        for _idx, range in ipairs(seq) do
            local bounds = type(range.range) == "function" and range.range() or range.range
            if range.ges == ges.ges and ges.pos:intersectWith(bounds) then
                if self:handleEvent(require("ui/event"):new(seq.event or name, seq.args, ges)) then return true end
            end
        end
    end
end

--- 固定尺寸容器：子件按 kind 在框内对齐。
local function aligned(kind)
    return Container:extend{
        paintTo = function(self, bb, x, y)
            self.dimen.x, self.dimen.y = x, y
            local child = self[1]
            if not child then return end
            local cs = child:getSize()
            local dx = kind == "center" and math.floor((self.dimen.w - cs.w) / 2)
                or kind == "right" and self.dimen.w - cs.w or 0
            child:paintTo(bb, x + dx, y + math.floor((self.dimen.h - cs.h) / 2))
        end,
    }
end

local function group(vertical)
    return Widget:extend{
        getSize = function(self)
            if not self._size then
                self._size = { w = 0, h = 0 }
                self._offsets = {}
                for i, c in ipairs(self) do
                    local s = c:getSize()
                    if vertical then
                        self._offsets[i] = { y = self._size.h }
                        self._size.h = self._size.h + s.h
                        if s.w > self._size.w then self._size.w = s.w end
                    else
                        self._offsets[i] = { x = self._size.w, y = s.h }
                        self._size.w = self._size.w + s.w
                        if s.h > self._size.h then self._size.h = s.h end
                    end
                end
            end
            return geom{ w = self._size.w, h = self._size.h }
        end,
        paintTo = function(self, bb, x, y)
            local size = self:getSize()
            for i, c in ipairs(self) do
                local off = self._offsets[i]
                if vertical then
                    c:paintTo(bb, x, y + off.y)
                else
                    local dy = self.align == "center" and math.floor((size.h - off.y) / 2)
                        or self.align == "bottom" and size.h - off.y or 0
                    c:paintTo(bb, x + off.x, y + dy)
                end
            end
        end,
        resetLayout = function(self)
            self._size = nil
            self._offsets = {}
        end,
        free = function() end,
    }
end

local TextWidget = Widget:extend{
    getSize = function(self)
        return geom{ w = math.min(#self.text * 5, self.max_width or math.huge), h = 10 }
    end,
    getBaseline = function() return 8 end,
    setText = function(self, text) self.text = text end,
    free = function() end,
}

local TextBoxWidget = Widget:extend{
    getSize = function(self) return geom{ w = self.width, h = self.height or 20 } end,
    getAllLineCount = function(self) return math.ceil(#self.text / 10) end,
    getLineHeight = function() return 10 end,
    getVisLineCount = function(self)
        return self.height and math.floor(self.height / 10) or self:getAllLineCount()
    end,
    scrollDown = function(self) self.scrolled = (self.scrolled or 0) + 1 end,
    scrollUp = function(self) self.scrolled = (self.scrolled or 0) - 1 end,
    scrollToTop = function(self) self.scrolled = 0 end,
    scrollToBottom = function(self) self.scrolled = math.ceil(self:getAllLineCount() / self:getVisLineCount()) - 1 end,
    free = function() end,
    dimen = geom{ w = 0, h = 0 },
    _bb = { getHeight = function() return 20 end },
}

local InputText = InputContainer:extend{
    getSize = function(self) return geom{ w = self.width, h = self.height or 10 } end,
    getText = function(self) return self.text end,
    focus = function(self) self.focused = true end,
    unfocus = function(self) self.focused = false end,
    onShowKeyboard = function(self) self.kb = true end,
    onCloseKeyboard = function(self) self.kb = false end,
    isKeyboardVisible = function(self) return self.kb == true end,
    getKeyboardDimen = function(self) return geom{ w = Kit.SCREEN_W, h = self.kb_h or 0 } end,
}

local Leaf = Widget:extend{}
function Leaf:init()
    local size = self.size or 10
    self.dimen = geom{ w = self.width or size, h = self.height or size }
end

--- 递归找满足条件的控件（只走数组子件）。
---@param root table
---@param pred fun(w: table): boolean
---@return table[]
function Kit.find(root, pred)
    local out = {}
    local function walk(w)
        if type(w) ~= "table" then return end
        if pred(w) then out[#out + 1] = w end
        for _, c in ipairs(w) do walk(c) end
    end
    walk(root)
    return out
end

--- 所有主题按钮（按树序）。
function Kit.buttons(root)
    return Kit.find(root, function(w) return w.onTapThemeButton ~= nil end)
end

--- 所有 Tap.wrap 点击区（按树序）。
function Kit.taps(root)
    return Kit.find(root, function(w) return w.onTapThemeArea ~= nil end)
end

--- 所有 TextWidget 文案（按树序）。
function Kit.texts(root)
    local out = {}
    for _, w in ipairs(Kit.find(root, function(w) return getmetatable(w) == TextWidget end)) do
        out[#out + 1] = w.text
    end
    return out
end

--- 点按手势。
function Kit.tap(x, y)
    return { pos = geom{ x = x, y = y, w = 0, h = 0 } }
end

--- 记录绘制调用的假画布（setPixel 只计数：遮罩逐像素画）。
function Kit.canvas()
    local ops = {}
    return {
        ops = ops,
        pixels = 0,
        setPixel = function(self) self.pixels = self.pixels + 1 end,
        setPixelClamped = function(self) self.pixels = self.pixels + 1 end,
        -- 与真机一致：返回带 getColorRGB32 的色值（灰度直接是自身）。
        getPixel = function()
            return { getColorRGB32 = function() return 0 end }
        end,
        getType = function() return nil end,
        paintRoundedRect = function(_, x, y, w, h, c, r)
            ops[#ops + 1] = { op = "rect", x = x, y = y, w = w, h = h, c = c, r = r }
        end,
        paintRoundedRectRGB32 = function(_, x, y, w, h, c, r)
            ops[#ops + 1] = { op = "rect", x = x, y = y, w = w, h = h, c = c, r = r, rgb = true }
        end,
        paintBorder = function(_, x, y, w, h, bw, c, r)
            ops[#ops + 1] = { op = "border", x = x, y = y, w = w, h = h, bw = bw, c = c, r = r }
        end,
        paintBorderRGB32 = function(_, x, y, w, h, bw, c, r)
            ops[#ops + 1] = { op = "border", x = x, y = y, w = w, h = h, bw = bw, c = c, r = r, rgb = true }
        end,
        getWidth = function() return Kit.SCREEN_W end,
        getHeight = function() return Kit.SCREEN_H end,
        blitFrom = function(self, _source, x, y, _ox, _oy, w, h)
            self.pixels = self.pixels + math.max(0, (w or 0) * (h or 0))
            ops[#ops + 1] = { op = "blit", x = x, y = y, w = w, h = h }
        end,
        -- 网点先画进离屏缓冲再整块贴上。ink 是缓冲里写过的点数，用来核对「每 4 像素一点」。
        alphablitFrom = function(self, src, x, y, _ox, _oy, w, h)
            self.pixels = self.pixels + (src and src.inked and src:inked() or src and src.ink or 0)
            ops[#ops + 1] = { op = "alphablit", x = x, y = y, w = w, h = h }
        end,
        colorblitFrom = function(_, _source, x, y, _ox, _oy, w, h)
            ops[#ops + 1] = { op = "colorblit", x = x, y = y, w = w, h = h }
        end,
        colorblitFromRGB32 = function(_, _source, x, y, _ox, _oy, w, h)
            ops[#ops + 1] = { op = "colorblitRGB", x = x, y = y, w = w, h = h }
        end,
        lightenRect = function(_, x, y, w, h)
            ops[#ops + 1] = { op = "lighten", x = x, y = y, w = w, h = h }
        end,
    }
end

--- 切换当前主题（写 display.ui_theme）。
function Kit.use(id)
    Kit.display.ui_theme = id
end

--- 安装全部桩并清空记录。
---@param theme string|nil 主题 id，缺省 paper
function Kit.install(theme)
    package.loaded["ui.input"] = nil
    -- ui_scale = 100 且 scaleBySize 恒等：逻辑像素 = 物理像素，断言可以直接写令牌值。
    Kit.display = { ui_theme = theme or "paper", ui_scale = 100, mesh_mask = true, swipe_dismiss = "down", library_tabs = { "books", "author", "series", "category", "folder" } }
    Kit.SCREEN_W, Kit.SCREEN_H = 600, 800
    Kit.rotation_mode = 0
    -- 主题边框和 FrameContainer 一样读 KOReader 的「界面抗锯齿」；离线没有这个全局时按默认开。
    -- saveSetting/flush：密码页关窗还原方向会走 utils.rotation.remember。
    _G.G_reader_settings = {
        nilOrTrue = function() return true end,
        isTrue = function() return false end,
        readSetting = function() return nil end,
        saveSetting = function(self) return self end,
        flush = function() end,
    }
    Kit.shown, Kit.closed, Kit.dirty, Kit.scheduled, Kit.unscheduled = {}, {}, {}, {}, {}
    Kit.color_enabled = false
    Kit.has_dpad = Kit.has_dpad == true
    Kit.sections = {}
    local modules = {
        ["ffi/blitbuffer"] = {
            Color8 = function(v) return v end,
            isColor8 = function(v) return type(v) == "number" and v <= 0xFF end,
            ColorRGB32 = function(r, g, b) return r * 0x10000 + g * 0x100 + b end,
            COLOR_BLACK = 0, COLOR_WHITE = 255,
            -- 离屏缓冲（立体封面梯形采样用）；像素按「行×宽+列」平铺。
            new = function(w, h, typ)
                local pixels = {}
                local function key(px, py) return py * w + px end
                local buf
                -- data / stride 模拟 RGB32 原始内存（遮罩直接 memcpy 行模板）；setPixel 也写进去，
                -- 非零即有墨，inked() 数出来。
                local data = require("ffi").new("uint32_t[?]", math.max(1, w * h))
                local function mark(px, py, color)
                    local k = key(px, py)
                    if pixels[k] == nil then buf.ink = buf.ink + 1 end
                    pixels[k] = color
                    data[k] = color + 1
                end
                buf = {
                    w = w, h = h, ink = 0, data = data, stride = w * 4,
                    inked = function()
                        local n = 0
                        for i = 0, w * h - 1 do
                            if data[i] ~= 0 then n = n + 1 end
                        end
                        return n
                    end,
                    getType = function() return typ end,
                    fill = function(_, color)
                        for py = 0, h - 1 do
                            for px = 0, w - 1 do mark(px, py, color) end
                        end
                    end,
                    getPixel = function(_, px, py) return pixels[key(px, py)] or 255 end,
                    setPixel = function(_, px, py, color) mark(px, py, color) end,
                    setPixelClamped = function(_, px, py, color)
                        if px >= 0 and py >= 0 and px < w and py < h then mark(px, py, color) end
                    end,
                    blitFrom = function(self, src, dx, dy, sx, sy, bw, bh)
                        for row = 0, (bh or 0) - 1 do
                            for col = 0, (bw or 0) - 1 do
                                self:setPixelClamped(dx + col, dy + row, src:getPixel(sx + col, sy + row))
                            end
                        end
                    end,
                    free = function() end,
                }
                return buf
            end,
        },
        ["ffi/util"] = {
            template = function(s, ...)
                local args = { ... }
                return (s:gsub("%%(%d)", function(i) return tostring(args[tonumber(i)]) end))
            end,
        },
        ["gettext"] = function(s) return s end,
        ["l10n"] = {
            apply = function() end,
            get = function() return require("gettext") end,
        },
        ["device"] = {
            screen = {
                DEVICE_ROTATED_UPRIGHT = 0,
                DEVICE_ROTATED_CLOCKWISE = 1,
                DEVICE_ROTATED_UPSIDE_DOWN = 2,
                DEVICE_ROTATED_COUNTER_CLOCKWISE = 3,
                getSize = function() return geom{ x = 0, y = 0, w = Kit.SCREEN_W, h = Kit.SCREEN_H } end,
                getWidth = function() return Kit.SCREEN_W end,
                getHeight = function() return Kit.SCREEN_H end,
                getRotationMode = function() return Kit.rotation_mode end,
                setRotationMode = function(_, mode)
                    local old = Kit.rotation_mode
                    Kit.rotation_mode = mode
                    if (old % 2) ~= (mode % 2) then
                        Kit.SCREEN_W, Kit.SCREEN_H = Kit.SCREEN_H, Kit.SCREEN_W
                    end
                end,
                scaleBySize = function(_, n) return n end,
                scaleByDPI = function(_, n) return n end,
                isColorEnabled = function() return Kit.color_enabled == true end,
            },
            hasKeys = function() return Kit.has_dpad == true end,
            hasFewKeys = function() return false end,
            hasDPad = function() return Kit.has_dpad == true end,
            isTouchDevice = function() return Kit.touch ~= false end,
            hasGSensor = function() return false end,
            hasEinkScreen = function() return true end,
            isSDL = function() return false end,
            input = { group = { Back = "Back" } },
        },
        -- 测试时钟（毫秒当量）：Kit.now 推进即模拟按住时长。
        ["ui/time"] = {
            now = function() return Kit.now or 0 end,
            since = function(t) return (Kit.now or 0) - t end,
            to_ms = function(d) return d end,
        },
        ["ui/geometry"] = { new = function(_, o) return geom(o) end },
        ["ui/bidi"] = { flipDirectionIfMirroredUILayout = function(d) return d end },
        ["ui/gesturerange"] = { new = function(_, o) return o end },
        ["ui/uimanager"] = {
            _window_stack = {},
            event_hook = { execute = function() end },
            show = function(self, w)
                Kit.shown[#Kit.shown + 1] = w
                self._window_stack[#self._window_stack + 1] = { widget = w }
            end,
            close = function(self, w)
                Kit.closed[#Kit.closed + 1] = w
                if w.onCloseWidget then w:onCloseWidget() end
                for i = #self._window_stack, 1, -1 do
                    if self._window_stack[i].widget == w then table.remove(self._window_stack, i) end
                end
            end,
            isSubwidgetShown = function(self, widget)
                local function contains(root)
                    if root == widget then return true end
                    for _idx, child in ipairs(root) do
                        if contains(child) then return true end
                    end
                    return false
                end
                for i = #self._window_stack, 1, -1 do
                    local root = self._window_stack[i].widget
                    if contains(root) then return true, 1, root end
                end
                return false
            end,
            setDirty = function(_, w, mode, region)
                Kit.dirty[#Kit.dirty + 1] = { widget = w, mode = mode, region = region }
            end,
            scheduleIn = function(_, delay, fn) Kit.scheduled[#Kit.scheduled + 1] = { delay = delay, fn = fn } end,
            nextTick = function(_, fn) fn() end,
            unschedule = function(_, fn) Kit.unscheduled[#Kit.unscheduled + 1] = fn end,
        },
        ["utils.settings"] = {
            get = function(owner)
                local name = owner:match("[^.]+$")
                if name == "ui" then return Kit.display end
                return assert(Kit.sections[name], "settings section not stubbed: " .. name)
            end,
            save = function(owner, values)
                local name = owner:match("[^.]+$")
                if name ~= "ui" and values then Kit.sections[name] = values end
                Kit.saved = (Kit.saved or 0) + 1
            end,
        },
        ["ui/event"] = {
            new = function(_, name, ...)
                return { name = name, handler = "on" .. name, args = { ... } }
            end,
        },
        ["ui/font"] = {
            fontmap = {},
            getFace = function(_, name, size) return { name = name, size = size } end,
        },
        ["fontlist"] = { fontlist = {}, getFontList = function() end },
        -- 图片内核（下载 / 解码）另有 tests/ui/themes/widgets/image/core_spec.lua；这里只记参数。
        ["ui.themes.widgets.image.core"] = {
            widget = function(opts)
                return Widget:new{
                    dimen = geom{ w = opts.width, h = opts.height }, src = opts.src, image_opts = opts,
                    cancel = function(self) self.cancelled = true end,
                }
            end,
            fetchAsync = function() end,
            invalidate = function() end,
            await = function() end,
        },
        ["ui/widget/widget"] = Widget,
        ["ui/widget/container/widgetcontainer"] = Container,
        ["ui/widget/container/inputcontainer"] = InputContainer,
        ["ui/widget/container/centercontainer"] = aligned("center"),
        ["ui/widget/container/leftcontainer"] = aligned("left"),
        ["ui/widget/container/rightcontainer"] = aligned("right"),
        ["ui/widget/container/framecontainer"] = Container,
        ["ui/widget/container/topcontainer"] = Container,
        ["ui/widget/container/bottomcontainer"] = Container,
        ["ui/widget/overlapgroup"] = OverlapGroup,
        ["ui/widget/verticalgroup"] = group(true),
        ["ui/widget/horizontalgroup"] = group(false),
        ["ui/widget/horizontalspan"] = { new = function(_, o) return Widget:new{ dimen = geom{ w = o.width, h = 0 } } end },
        ["ui/widget/verticalspan"] = { new = function(_, o) return Widget:new{ dimen = geom{ w = 0, h = o.width } } end },
        ["ui/widget/linewidget"] = Widget,
        ["ui/widget/textwidget"] = TextWidget,
        ["ui/widget/textboxwidget"] = TextBoxWidget,
        ["ui/widget/inputtext"] = InputText,
        ["ui/widget/qrwidget"] = Leaf,
    }
    for name, mod in pairs(modules) do
        package.preload[name] = function() return mod end
        package.loaded[name] = nil
    end
    for name in pairs(package.loaded) do
        if name == "ui.themes" or name:match("^ui%.themes%.") then package.loaded[name] = nil end
    end
end

return Kit
