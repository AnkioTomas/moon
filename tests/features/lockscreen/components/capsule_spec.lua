--[[--
features.lockscreen.components.capsule：背景是当前书封面时不再放同一张缩略图，卡片半透明。

@module tests.features.lockscreen.components.capsule_spec
--]]

local Assert = require("support.assert")

local conf = {}
local stacked
local placed
package.preload["utils.settings"] = function()
    return { get = function() return conf end }
end
package.preload["features.lockscreen.components.cards"] = function()
    return { stack = function(_rect, opts) stacked = opts; return {} end }
end
package.preload["features.lockscreen.components.current"] = function()
    return { cache_key = function() return "k" end }
end
package.preload["features.lockscreen.layout"] = function()
    return {
        portraitSize = function() return 600, 800 end,
        panel = function(opts)
            placed = opts
            return { x = 40, y = 30, w = 520, h = opts.height }
        end,
    }
end
package.preload["features.lockscreen.settings"] = function()
    return {
        cardOpacity = function()
            if conf.lock_screen_card_opacity ~= nil then return conf.lock_screen_card_opacity end
            if conf.lock_screen_background == "cover" then return 75 end
            return 100
        end,
    }
end

package.loaded["features.lockscreen.components.capsule"] = nil
local Capsule = require("features.lockscreen.components.capsule")

conf.lock_screen_background = "bing"
Capsule.blocks("center-center", true)
Assert.is_true(stacked.thumb)
Assert.is_nil(stacked.lighten)
Assert.is_true(stacked.origin)
Assert.eq(placed.position, "center-center")
Assert.is_true(placed.exact)

conf.lock_screen_background = "cover"
Capsule.blocks("bottom-right", false)
Assert.is_false(stacked.thumb)
Assert.eq(stacked.lighten, 0.75)
Assert.eq(placed.position, "bottom-right")
Assert.is_false(placed.wide)

conf.lock_screen_card_opacity = 40
Capsule.blocks("top-left", true)
Assert.eq(stacked.lighten, 0.4)

conf.lock_screen_card_opacity = 0
Capsule.blocks("top-left", true)
Assert.eq(stacked.lighten, 0)

conf.lock_screen_card_opacity = 100
Capsule.blocks("top-left", true)
Assert.is_nil(stacked.lighten)
