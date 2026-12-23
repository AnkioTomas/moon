--[[-- 窗口输入归属：只允许最上层非提示窗口及其子控件响应用户输入。
@module koplugin.book.ui.input
--]]

local UIManager = require("ui/uimanager")
local Settings = require("utils.settings")
local Input = {}

--- 单指斜向滑动（GestureDetector:getPath 给出 northeast 等四向斜线）。
--- KOReader Screenshoter 靠「接近屏对角线长度」的 swipe 截图，方向字段是斜向名，不是字面 "diagonal"；
--- "diagonal" 只出现在双指手势映射里，一并认。
---@param direction string|nil
---@return boolean
function Input.isDiagonalSwipe(direction)
    return direction == "northeast" or direction == "northwest"
        or direction == "southeast" or direction == "southwest"
        or direction == "diagonal"
end

--- 只有越过边界才循环；页数尚不完整时 cycle=false，保留向前加载语义。
---@param page integer
---@param pages integer
---@param cycle boolean|nil
---@return integer
function Input.page(page, pages, cycle)
    pages = math.max(1, pages)
    if cycle ~= false and Settings.get("ui").pager_cycle and pages > 1 then
        return (page - 1) % pages + 1
    end
    return math.max(1, math.min(pages, page))
end

---@param widget table
---@return boolean
function Input.isTop(widget)
    for i = #UIManager._window_stack, 1, -1 do
        local top = UIManager._window_stack[i].widget
        if not top.toast then
            -- 虚拟键盘独立上屏，未消费的输入仍需交给它所属的输入弹窗。
            if top.inputbox and top.inputbox.keyboard == top and top.inputbox.parent == widget then
                return true
            end
            if top == widget then return true end
            if widget.book_window and not widget.show_parent then return false end
            local shown, _depth, window = UIManager:isSubwidgetShown(widget)
            return shown and window == top or false
        end
    end
    return false
end

--- 编辑叠层用：在 host 命中范围内吞掉点按 / 长按 / 滑动 / 拖动，不让底层组件收到。
--- 斜向滑动例外：那是 KOReader 的截图手势（direction=northeast 等），放行给下层。
---@param host table
---@param prefix string 事件名前缀，同一窗口内各 host 不能重复
function Input.swallowEvents(host, prefix)
    local GestureRange = require("ui/gesturerange")
    host.ges_events = {}
    for _i, ges in ipairs({ "Tap", "Hold", "Swipe", "Pan" }) do
        host.ges_events[prefix .. ges] = {
            GestureRange:new{ ges = ges:lower(), range = function() return host.dimen end },
        }
        if ges == "Swipe" then
            host["on" .. prefix .. ges] = function(_self, _arg, ev)
                return not ev or not Input.isDiagonalSwipe(ev.direction)
            end
        else
            host["on" .. prefix .. ges] = function() return true end
        end
    end
end

--- 叠层事件改为从顶到底转发（OverlapGroup 默认从底到顶），上层遮罩 / 工具条先拿到事件。
---@param overlay table OverlapGroup
---@return table overlay
function Input.topFirstEvents(overlay)
    ---@param event table
    ---@return boolean
    function overlay:propagateEvent(event)
        for i = #self, 1, -1 do
            if self[i]:handleEvent(event) then return true end
        end
        return false
    end
    return overlay
end

return Input
