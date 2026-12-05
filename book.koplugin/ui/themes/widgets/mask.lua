--[[--
主题遮罩：每 4 像素一点的网状压暗，墨水屏上接近半透明。
设置 ui.mesh_mask 关闭时不画；吞点击由 Modal 负责，不受影响。

  Mask:new{ dimen = Geom:new{ w = w, h = h } }

@module koplugin.book.ui.themes.widgets.mask
--]]

local Blitbuffer = require("ffi/blitbuffer")
local Device = require("device")
local ffi = require("ffi")
local MoonSettings = require("utils.settings")
local Widget = require("ui/widget/widget")

---@class BookThemeMask : Widget
local Mask = Widget:extend{}

-- 网点铺满弹窗（通常是整屏）。每次 setPixel 都要查旋转和反色，1080×1440 一次就要几百毫秒，
-- 打开连接窗就卡一下。点阵只跟尺寸和夜间有关，画进一张透明缓冲，之后整块交给 C 混合。
local mesh

local function alignInverse(dest, src)
    -- Android 整屏在送显时反色一次：点阵保持夜间色（白点），送显后才是黑点。
    if os.getenv("IS_ANDROID") then return end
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
    -- 逐点 setPixel 在 Kindle 上要几秒（首次开面板 / 弹窗卡住）。点阵每 4 行重复一次：
    -- 先拼 4 条行模板，再整行 memcpy。像素字节序由 setPixel 在 1×1 缓冲里取出，不自己拼。
    local one = Blitbuffer.new(1, 1, Blitbuffer.TYPE_BBRGB32)
    one:setPixel(0, 0, night and Blitbuffer.COLOR_WHITE or Blitbuffer.COLOR_BLACK)
    local dot = ffi.cast("uint32_t*", one.data)[0]
    one:free()
    local step = 4
    local row_bytes = w * 4
    local templates = {}
    for phase = 0, step - 1 do
        local row = ffi.new("uint32_t[?]", w)
        for dx = phase, w - 1, step do row[dx] = dot end
        templates[phase] = row
    end
    local base = ffi.cast("uint8_t*", bb.data)
    for dy = 0, h - 1 do
        ffi.copy(base + dy * bb.stride, templates[dy % step], row_bytes)
    end
    mesh = { w = w, h = h, night = night, bb = bb }
    return bb
end

--- 弹窗关闭后释放整屏点阵缓冲（RGB32 整屏约 6MB，低内存 Kindle 上不能常驻）；下次开遮罩时按行模板重建，很快。
function Mask.release()
    if mesh then
        mesh.bb:free()
        mesh = nil
    end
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
