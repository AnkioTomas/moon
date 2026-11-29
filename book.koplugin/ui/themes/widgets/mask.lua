--[[--
主题遮罩：每 4 像素一点的网状压暗，墨水屏上接近半透明。
设置 ui.mesh_mask 关闭时不画；吞点击由 Modal 负责，不受影响。

  Mask:new{ dimen = Geom:new{ w = w, h = h } }

@module koplugin.book.ui.themes.widgets.mask
--]]

local Blitbuffer = require("ffi/blitbuffer")
local Device = require("device")
local MoonSettings = require("utils.settings")
local Widget = require("ui/widget/widget")

---@class BookThemeMask : Widget
local Mask = Widget:extend{}

-- 网点铺满弹窗（通常是整屏）。每次 setPixel 都要查旋转和反色，1080×1440 一次就要几百毫秒，
-- 打开连接窗就卡一下。点阵只跟尺寸和夜间有关，画进一张透明缓冲，之后整块交给 C 混合。
local mesh

local function alignInverse(dest, src)
    if not (dest.getInverse and src.setInverse) then return end
    if dest:getInverse() == src:getInverse() then return end
    -- 标志已经是 1 时 invertRect 走 Lua，size_t 上界会让 for 崩。先清回 0。
    if src.getInverse and src:getInverse() ~= 0 then src:setInverse(0) end
    src:invertRect(0, 0, src:getWidth(), src:getHeight())
    if dest:getInverse() ~= src:getInverse() then src:setInverse(dest:getInverse()) end
end

local function meshBuffer(w, h, night)
    if mesh and mesh.w == w and mesh.h == h and mesh.night == night then return mesh.bb end
    if mesh and mesh.bb then mesh.bb:free() end
    local bb = Blitbuffer.new(w, h, Blitbuffer.TYPE_BBRGB32)
    local dot = night and Blitbuffer.COLOR_WHITE or Blitbuffer.COLOR_BLACK
    local step = 4
    for dy = 0, h - 1 do
        for dx = dy % step, w - 1, step do
            bb:setPixel(dx, dy, dot)
        end
    end
    mesh = { w = w, h = h, night = night, bb = bb }
    return bb
end

function Mask:paintTo(bb, x, y)
    if not MoonSettings.get("ui").mesh_mask then return end
    local w, h = self.dimen.w, self.dimen.h
    if w < 1 or h < 1 then return end
    local src = meshBuffer(w, h, Device.screen.night_mode and true or false)
    alignInverse(bb, src)
    bb:alphablitFrom(src, x, y, 0, 0, w, h)
end

return Mask
