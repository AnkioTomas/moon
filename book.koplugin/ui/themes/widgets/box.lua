--[[--
主题表面：一个子件 + 底色 / 边框 / 圆角 / 右下阴影，全部自绘，不走 FrameContainer。

  +--------------+
  |    child     |▓   ← shadow 偏移，计入尺寸，不挤占 width/height
  +--------------+▓
   ▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓

  Box:new{ style = theme.card, width = w, height = h, padding = p, child }

style 取 card / raised / dialog 这类表面令牌（bg/border/border_color/radius/shadow/shadow_color，
逻辑像素）；缺 bg 不填底。width/height/padding 是物理像素，不给宽高时按子件加内边距撑开，
子件在框内居中。圆角大于 0 时，先抄角外底色（在画阴影之前），子件画完再还回去，
直角图不会冒出框；阴影偏右下，若画完阴影再抄，底角会还原成阴影色、看起来像直角。
尺寸在 init 定死：内容变化的调用方重建 Box。

@module koplugin.book.ui.themes.widgets.box
--]]

local Geom = require("ui/geometry")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local Theme = require("ui.themes")

---@class BookThemeBox : WidgetContainer
---@field style table 表面令牌
---@field padding number 物理像素内边距
---@field width number|nil 物理像素外框宽（不含阴影）
---@field height number|nil 物理像素外框高（不含阴影）
---@field bg_alpha number|nil 底色不透明度百分比（缺省 100）；<100 时底色按比例叠在下层内容上，底色须为白
---@field box_w number 实际外框宽（init 算定，不含阴影）
---@field box_h number 实际外框高（init 算定，不含阴影）
local Box = WidgetContainer:extend{
    style = nil,
    padding = 0,
    width = nil,
    height = nil,
}

function Box:init()
    local size = self[1] and self[1]:getSize() or { w = 0, h = 0 }
    self.box_w = self.width or size.w + self.padding * 2
    self.box_h = self.height or size.h + self.padding * 2
    self.shadow = Theme.px(self.style.shadow or 0)
    self.dimen = Geom:new{ x = 0, y = 0, w = self.box_w + self.shadow, h = self.box_h + self.shadow }
end

---@return table Geom
function Box:getSize()
    return self.dimen
end

--- 圆角方块的角外像素。圆心在 (r, r)，和 paintRoundedRect 的圆角同一套。
---@param i number 距该角外侧的横向像素
---@param j number 距该角外侧的纵向像素
---@param r number
---@return boolean
local function outsideCorner(i, j, r)
    local dx, dy = r - i, r - j
    return dx * dx + dy * dy > r * r
end

-- 每行角外像素是行首连续一段（i 增大时离圆心越近），按半径缓存各行段长。
local run_cache = {}

---@param r number
---@return integer[] runs runs[j + 1] = 第 j 行（离外边缘 j 像素）角外段长
local function cornerRuns(r)
    local runs = run_cache[r]
    if runs then return runs end
    runs = {}
    for j = 0, r - 1 do
        local n = 0
        while n < r and outsideCorner(n, j, r) do n = n + 1 end
        runs[j + 1] = n
    end
    run_cache[r] = runs
    return runs
end

--- 四个 r×r 角块各抄进一张 2r×2r 的小位图（原生 blit，不逐像素走 Lua），按行段还原。
--- 逐像素 getPixel/setPixel 在 Kindle 上每个框要上千次 Lua 调用，快捷面板一次重绘就卡几百毫秒。
---@param bb BlitBuffer
---@param x number
---@param y number
---@param w number
---@param h number
---@param r number
---@return table|nil 越出画布时返回 nil，走逐像素路径
local function snapshotCornersNative(bb, x, y, w, h, r)
    if x < 0 or y < 0 or x + w > bb:getWidth() or y + h > bb:getHeight() then return nil end
    local tmp = require("ffi/blitbuffer").new(2 * r, 2 * r, bb:getType())
    local right, bottom = x + w - r, y + h - r
    tmp:blitFrom(bb, 0, 0, x, y, r, r)
    tmp:blitFrom(bb, r, 0, right, y, r, r)
    tmp:blitFrom(bb, 0, r, x, bottom, r, r)
    tmp:blitFrom(bb, r, r, right, bottom, r, r)
    return { tmp = tmp, x = x, y = y, right = right, bottom = bottom, r = r }
end

---@param bb BlitBuffer
---@param saved table
local function restoreCornersNative(bb, saved)
    local runs, r, tmp = cornerRuns(saved.r), saved.r, saved.tmp
    -- 方法取一次：夜间模式给位图元表套了 Lua __index，循环里每次 bb:blitFrom 都多一层调用。
    local blit = bb.blitFrom
    for j = 0, r - 1 do
        local n = runs[j + 1]
        if n > 0 then
            local k = r - 1 - j
            blit(bb, tmp, saved.x, saved.y + j, 0, j, n, 1)
            blit(bb, tmp, saved.right + r - n, saved.y + j, r + r - n, j, n, 1)
            blit(bb, tmp, saved.x, saved.bottom + k, 0, r + k, n, 1)
            blit(bb, tmp, saved.right + r - n, saved.bottom + k, r + r - n, r + k, n, 1)
        end
    end
    tmp:free()
end

--- 子件绘制前抄下四角圆外的颜色，画完写回。直角位图就停在圆角里面。
---@param bb BlitBuffer
---@param x number
---@param y number
---@param w number
---@param h number
---@param r number
---@return table|nil
local function snapshotCorners(bb, x, y, w, h, r)
    if not bb.getPixel or not bb.getWidth then return nil end
    if bb.blitFrom and bb.getType and bb:getType() then
        local native = snapshotCornersNative(bb, x, y, w, h, r)
        if native then return native end
    end
    local bw, bh = bb:getWidth(), bb:getHeight()
    local saved = {}
    local function take(px, py)
        if px < 0 or py < 0 or px >= bw or py >= bh then return end
        local color = bb:getPixel(px, py)
        -- 真机 getPixel 的 cdata 是画布像素的引用（不是拷贝）。子件画完角位会被盖掉，
        -- 必须先 getColorRGB32 成独立 Color；只判 table 会漏掉 cdata，圆角裁切等于没做。
        -- 灰度桩可能直接给 number，没有 getColorRGB32。
        if type(color) ~= "number" and color.getColorRGB32 then
            color = color:getColorRGB32()
        end
        saved[#saved + 1] = { px, py, color }
    end
    for j = 0, r - 1 do
        for i = 0, r - 1 do
            if outsideCorner(i, j, r) then
                take(x + i, y + j)
                take(x + w - 1 - i, y + j)
                take(x + i, y + h - 1 - j)
                take(x + w - 1 - i, y + h - 1 - j)
            end
        end
    end
    return saved
end

---@param bb BlitBuffer
---@param saved table|nil
local function restoreCorners(bb, saved)
    if not saved then return end
    if saved.tmp then return restoreCornersNative(bb, saved) end
    for _idx, pixel in ipairs(saved) do bb:setPixel(pixel[1], pixel[2], pixel[3]) end
end

-- KOReader 的 paintRoundedRect 圆角逐像素填，大圆角（胶囊、圆章）在设备上一次要几百毫秒。
-- 圆角外每行只是行首一段，改成逐行 paintRect（C 贴块）。边缘没有抗锯齿，有边框时由边框盖住。
---@param bb BlitBuffer
---@param rgb boolean
local function fillRounded(bb, rgb, x, y, w, h, color, r)
    local rect = rgb and bb.paintRectRGB32 or bb.paintRect
    for row = 0, r - 1 do
        local dy = r - row - 0.5
        local inset = r - math.floor(math.sqrt(r * r - dy * dy) + 0.5)
        rect(bb, x + inset, y + row, w - 2 * inset, 1, color)
        rect(bb, x + inset, y + h - 1 - row, w - 2 * inset, 1, color)
    end
    rect(bb, x, y + r, w, h - 2 * r, color)
end

--- 圆角实心矩形，其余调用方（滑轨、进度条、角标）共用。r 超过半边时收到半边。
---@param bb BlitBuffer
---@param rgb boolean 颜色是否 RGB32
function Box.paintRounded(bb, rgb, x, y, w, h, color, r)
    r = math.min(r, math.floor(w / 2), math.floor(h / 2))
    if r > 0 and bb.blitFrom and bb.getType and bb:getType() then
        fillRounded(bb, rgb, x, y, w, h, color, r)
    else
        (rgb and bb.paintRoundedRectRGB32 or bb.paintRoundedRect)(bb, x, y, w, h, color, r)
    end
end

---@param bb BlitBuffer 目标画布
---@param x number
---@param y number
-- paintBorder 的圆角走 paintRoundedCorner：每个像素 8 次 setPixelClamped（Lua），
-- 一个带圆角边框的框在 Kindle 上要几十毫秒，整个菜单绘制 400ms 以上主要耗在这里。
-- 改成逐行 paintRect 画圆环：上下各 r 行按内外圆算两段，中段两条竖边。边缘没有抗锯齿。
local function paintRoundedRing(bb, rgb, x, y, w, h, bw, color, r)
    local rect = rgb and bb.paintRectRGB32 or bb.paintRect
    local ri = math.max(0, r - bw)
    for row = 0, r - 1 do
        local dy = r - row - 0.5
        local outer = r - math.floor(math.sqrt(r * r - dy * dy) + 0.5)
        local top, bottom = y + row, y + h - 1 - row
        if dy >= ri then
            rect(bb, x + outer, top, w - 2 * outer, 1, color)
            rect(bb, x + outer, bottom, w - 2 * outer, 1, color)
        else
            local inner = r - math.floor(math.sqrt(ri * ri - dy * dy) + 0.5)
            rect(bb, x + outer, top, inner - outer, 1, color)
            rect(bb, x + w - inner, top, inner - outer, 1, color)
            rect(bb, x + outer, bottom, inner - outer, 1, color)
            rect(bb, x + w - inner, bottom, inner - outer, 1, color)
        end
    end
    rect(bb, x, y + r, bw, h - 2 * r, color)
    rect(bb, x + w - bw, y + r, bw, h - 2 * r, color)
end

--- 圆角边框，调用方（美化插件）共用。r 超过半边时收到半边。
---@param rgb boolean
function Box.paintRing(bb, rgb, x, y, w, h, bw, color, r)
    r = math.min(r, math.floor(w / 2), math.floor(h / 2))
    if r > 0 and bb.blitFrom and bb.getType and bb:getType() then
        paintRoundedRing(bb, rgb, x, y, w, h, bw, color, r)
    else
        (rgb and bb.paintBorderRGB32 or bb.paintBorder)(bb, x, y, w, h, bw, color, r)
    end
end

function Box:paintTo(bb, x, y)
    self.dimen.x, self.dimen.y = x, y
    local s = self.style
    local w, h = self.box_w, self.box_h
    -- paintBorder 不夹半径，这里统一夹到短边一半，radius=999 即胶囊。
    local r = math.min(Theme.px(s.radius or 0), math.floor(math.min(w, h) / 2))
    if self.shadow > 0 then
        if r > 0 and bb.blitFrom and bb.getType and bb:getType() then
            fillRounded(bb, Theme.isRgb(s.shadow_color), x + self.shadow, y + self.shadow, w, h,
                Theme.color(s.shadow_color), r)
        else
            bb:paintRoundedRect(x + self.shadow, y + self.shadow, w, h, Theme.color(s.shadow_color), r)
        end
    end
    -- 角外底色在阴影之后、本体之前抄：阴影偏右下，角外该露阴影的地方还原成阴影，
    -- 否则右下角会被还原成白底，把阴影的圆角切出一块白色矩形。
    local saved = r > 0 and snapshotCorners(bb, x, y, w, h, r) or nil
    local draw_bg = s.bg and not (self.skip_bg and self.skip_bg())
    if draw_bg and self.bg_alpha and self.bg_alpha < 100 then
        -- 白底按比例向白提亮即「白色 + 透明度」；直角提亮冒出的角外靠收尾还原。
        bb:lightenRect(x, y, w, h, self.bg_alpha / 100)
    elseif draw_bg then
        -- Theme.isRgb：令牌是数字时 >0xFF 走 RGB32；已是 ColorRGB32 时不能和 0xFF 比。
        local rgb = Theme.isRgb(s.bg)
        if r > 0 and bb.blitFrom and bb.getType and bb:getType() then
            fillRounded(bb, rgb, x, y, w, h, Theme.color(s.bg), r)
        else
            local paint = rgb and bb.paintRoundedRectRGB32 or bb.paintRoundedRect
            paint(bb, x, y, w, h, Theme.color(s.bg), r)
        end
    end
    local border = Theme.px(s.border or 0)
    if border > 0 then
        -- 只有边框收 anti_alias（paintRoundedRect 不收）：和 FrameContainer 一样靠它盖住底色的锯齿，
        -- 也和它一样听 KOReader「界面抗锯齿」设置。
        local rgb = Theme.isRgb(s.border_color)
        if r > 0 and bb.blitFrom and bb.getType and bb:getType() then
            paintRoundedRing(bb, rgb, x, y, w, h, border, Theme.color(s.border_color), r)
        else
            local paint = rgb and bb.paintBorderRGB32 or bb.paintBorder
            paint(bb, x, y, w, h, border, Theme.color(s.border_color), r,
                G_reader_settings:nilOrTrue("anti_alias_ui"))
        end
    end
    local child = self[1]
    if not child then
        restoreCorners(bb, saved)
        return
    end
    local cs = child:getSize()
    child:paintTo(bb, x + math.floor((w - cs.w) / 2), y + math.floor((h - cs.h) / 2))
    restoreCorners(bb, saved)
end

return Box
