--[[--
阅读壁纸跟随屏幕昼夜状态，不受仅桌面生效的主题标志影响。
@module tests.features.wallpaper.reader_spec
--]]

local Assert = require("support.assert")
local BB = require("ffi/blitbuffer")
local Stubs = require("support.stubs")
Stubs.install()

local screen = {
    night_mode = false,
    getWidth = function() return 2 end,
    getHeight = function() return 2 end,
}
local conf = {
    wallpaper_enabled = true,
    wallpaper_reader = true,
    wallpaper_custom_image = "wallpaper.png",
    wallpaper_opacity = 100,
}
local pixels, backgrounds = {}, 0
package.loaded["device"] = { screen = screen }
package.loaded["utils.night"] = { on = function() return false end }
package.loaded["utils.settings"] = { get = function() return conf end }
package.loaded["utils.image"] = {
    ok = function() return true end,
    dimensions = function() return 2, 2 end,
}
package.loaded["utils.paths"] = {
    ensureCacheRoot = function() end,
    cacheDir = function() return require("support.config").dir() .. "/.moon/cache" end,
}
package.loaded["libs/libkoreader-lfs"] = { attributes = function() return "file" end }
package.loaded["ui.guard"] = { wrap = function(_label, fn) return fn end }
package.loaded["ui/renderimage"] = {
    renderImageFile = function()
        return { getWidth = function() return 2 end, getHeight = function() return 2 end }
    end,
}
package.loaded["ui/widget/imagewidget"] = {
    new = function(_class, opts)
        return {
            paintTo = function(_image, bb)
                bb.buffer:fill(BB.ColorRGB32(200, 200, 200, 255))
                -- ImageWidget 在真机上也会按该字段改写离屏像素。
                if screen.night_mode and opts.original_in_nightmode then
                    bb:invertRect(0, 0, 2, 2)
                end
            end,
            free = function() end,
        }
    end,
}
-- 保留真实 Blitbuffer 的像素运算，只把 PNG 写盘换成取样。
package.loaded["ffi/blitbuffer"] = setmetatable({
    new = function()
        local buffer = BB.new(2, 2, BB.TYPE_BBRGB32)
        return setmetatable({
            buffer = buffer,
            writePNG = function()
                pixels[#pixels + 1] = buffer:getPixel(0, 0):getR()
            end,
        }, { __index = function(_self, method)
            return function(_wrapper, ...)
                return buffer[method](buffer, ...)
            end
        end })
    end,
}, { __index = BB })

local document = {
    _nightmode_images = true,
    setBackgroundImage = function() backgrounds = backgrounds + 1 end,
}
local plugin = { ui = { document = document } }
local Wallpaper = require("features.wallpaper")
Wallpaper.onReaderReady(plugin)
Stubs.flush()
Assert.eq(pixels[1], 200, "白天保留亮壁纸")
Wallpaper.onReaderReady(plugin)
Stubs.flush()
Assert.eq(#pixels, 1, "同模式命中缓存，不重解码")
Assert.eq(backgrounds, 1)

for _idx, dim in ipairs({ true, false, true }) do
    -- 事件分发时 Screen 可能还没改变，必须等下一 tick 再读。
    Wallpaper.events.ToggleNightMode(plugin)
    screen.night_mode = dim
    Stubs.flush()
    Assert.eq(pixels[#pixels], dim and 50 or 200, "昼夜往返后壁纸仍匹配正文")
    Assert.is_true(document._nightmode_images, "不改变正文图片的原色偏好")
end
Assert.eq(backgrounds, 4)

document._nightmode_images = false
Wallpaper.onReaderReady(plugin)
Stubs.flush()
Assert.eq(pixels[#pixels], 205, "不保持图片原色时预补偿整屏反色")
Assert.eq(backgrounds, 5, "图片反色偏好也是缓存身份的一部分")

-- 队列里的旧夜间请求不能在已经切回白天时写盘。
document._nightmode_images = true
Wallpaper.onReaderReady(plugin)
screen.night_mode = false
Stubs.flush()
Assert.eq(#pixels, 5, "过期的夜间请求被丢弃")
Wallpaper.onReaderReady(plugin)
Stubs.flush()
Assert.eq(pixels[#pixels], 200)
