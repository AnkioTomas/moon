--[[--
快捷面板编辑叠层：风格同首页组件编辑。顶栏工具条，其余区域网状遮罩吞手势。

  +------------------------------+
  | [删] [<] [>]                 |
  |░░░░░░░░ 动作按钮 ░░░░░░░░░░░░|
  +------------------------------+

@module koplugin.book.features.panel.edit_overlay
--]]

require("l10n").apply()

local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local InputContainer = require("ui/widget/container/inputcontainer")
local OverlapGroup = require("ui/widget/overlapgroup")
local Box = require("ui.themes.widgets.box")
local Button = require("ui.themes.widgets.button")
local Mask = require("ui.themes.widgets.mask")
local Theme = require("ui.themes")
local _ = require("gettext")

---@class BookQuickPanelEditMeta
---@field id string 动作标识
---@field width number 按钮宽度，单位像素
---@field height number 按钮高度，单位像素
---@field index number 在启用列表中的 1-based 位次
---@field count number 当前启用动作总数

---@class BookQuickPanelEditHandlers
---@field on_move fun(id: string, delta: number) 前移 (-1) 或后移 (+1)
---@field on_disable fun(id: string) 从启用列表移除该动作

---@class BookQuickPanelEditAddOption
---@field id string 动作标识
---@field title string 展示标题
---@field category string|nil 分组页签文字
---@field hint string|nil 一行说明

---@class BookQuickPanelEditPlugin 「其他」页签：原生插件入口
---@field rows fun(): table[] 入口行（value = 入口）
---@field on_pick fun(entry: table) 选中入口

---@class BookQuickPanelEditOverlay
---@field wrap fun(widget: table, meta: BookQuickPanelEditMeta, handlers: BookQuickPanelEditHandlers): table
---@field showAddDialog fun(options: BookQuickPanelEditAddOption[], on_pick: fun(id: string), plugin: BookQuickPanelEditPlugin|nil): nil
local Edit = {}

--- 在命中范围内吞掉点按 / 长按 / 滑动 / 拖动，不让底层动作收到。
--- 斜向滑动例外：那是 KOReader 的截图手势（direction=northeast 等），要放行给下层。
---@param host table
---@param prefix string
local function swallowEvents(host, prefix)
    local Input = require("ui.input")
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

--- 把动作按钮包进编辑模板。磁贴比工具条窄时缩小按钮，避免叠到邻居上。
---@param widget table 参与布局或绘制的动作按钮 Widget
---@param meta BookQuickPanelEditMeta 尺寸与列表位次
---@param handlers BookQuickPanelEditHandlers 移动与停用回调
---@return table OverlapGroup 叠层根节点
function Edit.wrap(widget, meta, handlers)
    local t = Theme.current()
    local w, h = meta.width, meta.height
    local gap = Theme.px(t.space.xs)
    local pad = Theme.px(t.space.xs)
    local size = Theme.px(t.control.height)
    local buttons = 3
    local bar_w = size * buttons + gap * (buttons - 1) + pad * 2
    if bar_w > w then
        size = math.max(Theme.px(24), math.floor((w - pad * 2 - gap * (buttons - 1)) / buttons))
    end
    local can_prev = meta.index > 1
    local can_next = meta.index < meta.count
    local row = HorizontalGroup:new{ align = "center" }
    local function add(icon, enabled, on_tap)
        if #row > 0 then row[#row + 1] = HorizontalSpan:new{ width = gap } end
        row[#row + 1] = Button:new{
            icon = icon, variant = "ghost", enabled = enabled,
            width = size, height = size, callback = on_tap,
        }
    end
    add("delete", true, function() handlers.on_disable(meta.id) end)
    add("chevron_left", can_prev, function() handlers.on_move(meta.id, -1) end)
    add("chevron_right", can_next, function() handlers.on_move(meta.id, 1) end)
    local bar = Box:new{ style = t.raised, padding = pad, row }
    local tools = InputContainer:new{ dimen = Geom:new{ w = bar:getSize().w, h = bar:getSize().h }, bar }
    swallowEvents(tools, "PanelEditBar")

    local shield = InputContainer:new{
        dimen = Geom:new{ w = w, h = h },
        Box:new{
            style = { border = 1, border_color = t.color.ink },
            width = w,
            height = h,
            Mask:new{ dimen = Geom:new{ w = math.max(0, w - 2), h = math.max(0, h - 2) } },
        },
    }
    swallowEvents(shield, "PanelEditShield")

    local overlay = OverlapGroup:new{
        allow_mirroring = false,
        dimen = Geom:new{ w = w, h = h },
        widget,
        shield,
        tools,
    }
    --- 事件从顶到底：先工具条，再遮罩，避免点击穿透到底层动作。
    ---@param event table KOReader 事件对象
    ---@return boolean 是否已消费
    function overlay:propagateEvent(event)
        for i = #self, 1, -1 do
            if self[i]:handleEvent(event) then return true end
        end
        return false
    end
    return overlay
end

local PLUGIN_TAB = "\0plugin"

--- 从未启用动作里挑选要添加的项，同首页「添加组件」：按分组出页签；
--- 原生插件入口不混进各组，直接展开在「其他」页签。只有一个页签时是居中列表。
---@param options BookQuickPanelEditAddOption[] 可添加的动作选项
---@param on_pick fun(id: string) 选中后的回调
---@param plugin BookQuickPanelEditPlugin|nil
function Edit.showAddDialog(options, on_pick, plugin)
    local tabs, seen = {}, {}
    for _idx, option in ipairs(options) do
        local cat = option.category
        if cat and cat ~= "" and not seen[cat] then
            seen[cat] = true
            tabs[#tabs + 1] = { id = cat, text = cat }
        end
    end
    if plugin then tabs[#tabs + 1] = { id = PLUGIN_TAB, text = _("其他") } end
    local function rowsFor(cat)
        if cat == PLUGIN_TAB then
            local rows = plugin.rows()
            for _idx, row in ipairs(rows) do row.plugin = true end
            if #rows == 0 then rows[1] = { text = _("没有可添加的插件入口"), enabled = false } end
            return rows
        end
        local rows = {}
        for _idx, option in ipairs(options) do
            if cat == "all" or option.category == cat then
                rows[#rows + 1] = { text = option.title, subtitle = option.hint, icon = option.icon, value = option.id }
            end
        end
        return rows
    end
    local function on_select(value, item)
        if plugin and item and item.plugin then plugin.on_pick(value) else on_pick(value) end
    end
    local List = require("ui.themes.widgets.list")
    if #tabs < 2 then
        local items = rowsFor(tabs[1] and tabs[1].id or "all")
        if #items == 0 then items[1] = { text = _("没有可添加的动作"), enabled = false } end
        List:new{ title = _("添加动作"), centered = true, items = items, on_select = on_select }:show()
        return
    end
    table.insert(tabs, 1, { id = "all", text = _("全部") })
    List:new{
        title = _("添加动作"),
        items = rowsFor("all"),
        tabs = { place = "top", tabs = tabs, active = "all", on_tab = rowsFor },
        on_select = on_select,
    }:show()
end

---@type BookQuickPanelEditOverlay
return Edit
