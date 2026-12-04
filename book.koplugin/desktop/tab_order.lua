--[[--
底栏页签顺序：用户排的 key 顺序记在 `desktop.tab_order`（空 = 内置顺序）。

key 是页签 id（拓展格子的 id 随装了哪些拓展变，变了就回到内置位置）。
排不到的页签（新加的、没记过的）保持内置顺序跟在已排的后面——与 moon-beautify 的 tab_order 同一规则，
它在 Tabbar.widget 上再排一次，有它自己的 tab_order 时以它为准，没有时这里的顺序原样透出。

@module koplugin.book.desktop.tab_order
--]]

local MoonSettings = require("utils.settings")

local TabOrder = {}

--- 按用户顺序排页签（稳定；没记过的跟在后面保持原顺序）。
---@param tabs table[]
---@return table[]
function TabOrder.sort(tabs)
    local rank, pos = {}, {}
    for index, id in ipairs(MoonSettings.get("desktop").tab_order) do rank[id] = rank[id] or index end
    for index, tab in ipairs(tabs) do pos[tab] = index end
    local out = { unpack(tabs) }
    table.sort(out, function(a, b)
        local ra, rb = rank[a.id] or math.huge, rank[b.id] or math.huge
        if ra ~= rb then return ra < rb end
        return pos[a] < pos[b]
    end)
    return out
end

--- 页签左移 / 右移一位并落盘，到头返回 false。
---@param tabs table[] 当前底栏顺序
---@param tab table 被移的页签
---@param delta integer -1 左移 / 1 右移
---@return boolean moved
function TabOrder.move(tabs, tab, delta)
    local ids, at = {}, nil
    for index, t in ipairs(tabs) do
        ids[index] = t.id
        if t == tab then at = index end
    end
    if not ids[at + delta] then return false end
    ids[at], ids[at + delta] = ids[at + delta], ids[at]
    MoonSettings.get("desktop").tab_order = ids
    MoonSettings.save("desktop")
    return true
end

return TabOrder
