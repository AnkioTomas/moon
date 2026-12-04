--[[-- 下划线线色：选了颜色且开着彩色显示才生效，灰度屏仍走灰度。 --]]

local Assert = require("support.assert")

package.preload["gettext"] = function() return function(value) return value end end
local color_on = false
package.preload["device"] = function()
    return { screen = { isColorEnabled = function() return color_on end } }
end

local MarkStyle = require("reader.mark_style")
local keys = { style = "s", gray = "g", opacity = "o", offset = "f", color = "c" }
local conf = { s = "solid", g = 73, o = 100, f = 0, c = "blue" }

local _style, _gray, _alpha, _offset, color = MarkStyle.resolve(conf, keys)
Assert.is_nil(color)
color_on = true
_style, _gray, _alpha, _offset, color = MarkStyle.resolve(conf, keys)
Assert.eq(color, 0x1565C0)
conf.c = "off"
Assert.is_nil(select(5, MarkStyle.resolve(conf, keys)))
