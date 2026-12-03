--[[--
彩色主题色板：配色移植自 mooncolor（W-Boat/mooncolor，月读的彩墨扩展）。

mooncolor 是 12 套主题 × 多角色分色；月读实测分角色和全场单色看不出区别，
不值一套角色管线，这里只取每套的代表色做单色主题。混色主题压成单色后
主色重复的（极光 / 日落 / 竹影 / 浆果）不进名单；另加墨黑：彩屏开彩色时
封面/插图仍彩色，UI 用纯黑避免中等饱和色被滤光层冲淡后发灰发淡。

色值是存储值，Theme.current 派生时统一经 Theme.vivid 补饱和（彩屏会冲淡），
这里不要预先补。墨黑是 0，vivid 原样返回。

@module koplugin.book.ui.themes.palettes
--]]

---@class BookPalette
---@field id string
---@field name string
---@field rgb number 0xRRGGBB 白天主题色
---@field night number 0xRRGGBB 夜间主题色（深底上够亮，不支持自定义）

local Palettes = {}

Palettes.list = {
    { id = "ink", name = "墨黑", rgb = 0x000000, night = 0xE8E8E8 },
    { id = "ocean", name = "深海蓝", rgb = 0x205CA8, night = 0x6FA3E8 },
    { id = "pine", name = "松石绿", rgb = 0x16685C, night = 0x4FC4B0 },
    { id = "clay", name = "赤陶红", rgb = 0xA34434, night = 0xE8806E },
    { id = "garden", name = "花园", rgb = 0x246648, night = 0x5FC48A },
    { id = "nord", name = "北境", rgb = 0x285D88, night = 0x6FB0E0 },
    { id = "sakura", name = "樱花", rgb = 0xA34454, night = 0xEE8DA0 },
    { id = "lavender", name = "薰衣草", rgb = 0x66509A, night = 0xB39DEB },
    { id = "amber", name = "琥珀", rgb = 0x865E20, night = 0xE0A94F },
}

local by_id = {}
for _idx, palette in ipairs(Palettes.list) do by_id[palette.id] = palette end

---@param id string|nil
---@return BookPalette|nil
function Palettes.find(id)
    return id and by_id[id] or nil
end

--- 没选过色板时的默认主题色。
Palettes.DEFAULT = { id = "default", name = "默认", rgb = 0x0756AD, night = 0x6FA8F0 }

--- 当前生效的色板；没选或 id 不认识用默认。主题色只能从色板里选，白天夜间成对，不支持自定义。
---@param id string|nil
---@return BookPalette
function Palettes.current(id)
    return Palettes.find(id) or Palettes.DEFAULT
end

---@param id string|nil
---@return number 0xRRGGBB 白天主题色（未补饱和）
function Palettes.color(id)
    return Palettes.current(id).rgb
end

---@param id string|nil
---@return number 0xRRGGBB 夜间主题色（未补饱和）
function Palettes.night(id)
    return Palettes.current(id).night
end

return Palettes
