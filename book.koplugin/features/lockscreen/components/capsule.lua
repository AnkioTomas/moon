--[[--
主体：胶囊卡片。一组卡：封面书卡、进度、今日阅读 / 预计剩余。位置走九宫格。

@module koplugin.book.features.lockscreen.components.capsule
--]]

local Cards = require("features.lockscreen.components.cards")
local Layout = require("features.lockscreen.layout")
local MoonSettings = require("utils.settings")
local _ = require("gettext")

local M = {
    id = "capsule",
    realtime = true, -- 内容随阅读状态变，锁屏瞬间现生成
    label = _("胶囊卡片"),
    layout = "free",
    cache_key = require("features.lockscreen.components.current").cache_key,
}

--- 不透明度换成卡片的 lighten。100 是实心白（不传 lighten），0 不画底。
---@param opacity integer
---@return number|nil
local function lighten(opacity)
    if opacity >= 100 then return nil end
    return opacity / 100
end

---@param position string
---@param wide boolean
---@return table[]
function M.blocks(position, wide)
    local _sw, sh = Layout.portraitSize()
    local cover = MoonSettings.get("features.lockscreen").lock_screen_background == "cover"
    local opacity = require("features.lockscreen.settings").cardOpacity()
    -- 先按目标宽度从原点排出高度，再整组挪到九宫格。宽度与 Layout.panel 一致，避免左右边距算两次。
    local probe = Layout.panel({ position = position, wide = wide, height = 1, exact = true })
    local blocks = Cards.stack({ x = 0, y = 0, w = probe.w, h = sh }, {
        thumb = not cover, lighten = lighten(opacity),
        title_size = cover and 24 or 20, origin = true,
    })
    local stack_h = 1
    for _idx, block in ipairs(blocks) do
        local bottom = (block.y or 0) + (block.height or 0)
        if bottom > stack_h then stack_h = bottom end
    end
    local slot = Layout.panel({ position = position, wide = wide, height = stack_h, exact = true })
    for _idx, block in ipairs(blocks) do
        block.x = (block.x or 0) + slot.x
        block.y = (block.y or 0) + slot.y
    end
    return blocks
end

return M
