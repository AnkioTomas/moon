--[[--
数值工具：区间钳制。纯 Lua，零 KOReader 依赖。

@module koplugin.book.utils.num
--]]

local Num = {}

--- 把数值钳到 [lo, hi]。
---@param value number
---@param lo number
---@param hi number
---@return number
function Num.clamp(value, lo, hi)
    if value < lo then return lo end
    if value > hi then return hi end
    return value
end

--- 把数值钳到 [0, 1]。
---@param value number
---@return number
function Num.clamp01(value)
    return Num.clamp(value, 0, 1)
end

return Num
