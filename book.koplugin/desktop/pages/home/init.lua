--[[--
首页拼装器：钉页组件板。长按进编辑。
浏览态只有一页时底部不放翻页条，高度还给正文；超过一页才放。
编辑态翻页条中间是「添加 / 完成」，一页也留着。

  +-----------------------------+
  | [组件]                      |   Layout:build 按钉页记录排当前页
  | [组件]                      |
  | [<]       ·  ●  ·       [>] |   多页或编辑态
  +-----------------------------+

每次 updateView 都新建整页（组件 build 新建各自的槽）；页内变化走 desktop:updateView。
组件的 activate / deactivate 只由 applyVisible 按「首页前台 + 本页可见」驱动。

@module koplugin.book.ui.home
--]]

local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local InputContainer = require("ui/widget/container/inputcontainer")
local VerticalGroup = require("ui/widget/verticalgroup")
local Layout = require("desktop.pages.home.layout")
local Components = require("desktop.pages.home.registry")
local Widgets = require("desktop.pages.home.placements")
local Edit = require("desktop.pages.home.edit")
local Theme = require("ui.themes")
local Box = require("ui.themes.widgets.box")
local Button = require("ui.themes.widgets.button")
local Pager = require("ui.themes.widgets.pager")
local Input = require("ui.input")
local _ = require("gettext")

---@class BookHome
---@field desktop BookDesktop
---@field components table<string, BookHomeComponent>
---@field page number
---@field pages number
---@field visible table<string, boolean>
---@field editing boolean
---@field active boolean 首页 Tab 处于前台
---@field shelf_memo table 本轮组装共用的最近书架读取结果（Base.readShelf），shelf_changed 作废
---@field stats_memo table 本轮组装共用的阅读统计日表（stats_data），stats_changed 作废
---@field calendar_pick { ym: string, ymd: string } 阅读月历选中的月份与日期，月历和「当日阅读」共用；跨整页重建保留
---@field focus string|nil 下次组装时优先显示含该组件的页，用完即清
local Home = {}
Home.__index = Home

---@param opts table { desktop }
---@return BookHome
function Home:new(opts)
    opts.components = {}
    opts.page, opts.pages = 1, 1
    opts.visible = {}
    opts.editing = false
    opts.active = false
    opts.shelf_memo = {}
    opts.stats_memo = {}
    opts.calendar_pick = { ym = os.date("%Y-%m"), ymd = os.date("%Y-%m-%d") }
    return setmetatable(opts, self)
end

--- 首页在前台时整页重建；否则等下次切回首页（switchTab 必然重建）。
---@param self BookHome
local function redraw(self)
    local desktop = self.desktop
    if desktop.closed or desktop.tab ~= "home" then return end
    desktop:updateView()
end

--- 按组件注册顺序把同一事件和参数分发给子视图。
---@param self BookHome 当前视图或布局实例
---@param method string 子组件上的方法名
---@param ... any 原样传给目标方法的参数
local function broadcast(self, method, ...)
    for _i, id in ipairs(Components.enabledLayout()) do
        local child = self.components[id]
        -- 还没翻到的页，组件没构建过、没有 ctx；翻过去时 build 会取最新数据。
        if child and child.ctx and child[method] then child[method](child, ...) end
    end
end

--- 暂停离开当前页的组件，仅恢复当前首页中可见的组件。
---@param self BookHome 当前视图或布局实例
local function applyVisible(self)
    local front = self.active and self.desktop.tab == "home"
    for _i, id in ipairs(Components.enabledLayout()) do
        local child = self.components[id]
        if child and not (front and self.visible[id]) then child:deactivate() end
    end
    if not front then return end
    for id in pairs(self.visible) do
        local child = self.components[id]
        if child then child:activate() end
    end
end

--- 按启用配置创建缺失组件，按生命周期退役不再需要的实例。
function Home:sync()
    local wanted = {}
    for _i, id in ipairs(Components.enabledLayout()) do
        wanted[id] = true
        if not self.components[id] then
            local class = Components.find(id)
            if class then self.components[id] = class:new{ home = self } end
        end
    end
    for id, child in pairs(self.components) do
        if not wanted[id] then
            child:destroy()
            self.components[id] = nil
        end
    end
end

--- 首次显示时按真实屏幕高度生成默认分页并落盘。
---@param self BookHome 当前视图或布局实例
---@param ctx table 构建上下文，提供尺寸、数据源和桌面宿主
---@param body_h number 扣除固定控件后的正文高度，单位像素
local function ensureLayout(self, ctx, body_h)
    if not Components.needsLayout() then return end
    local placements = Components.widgets()
    local inner_w, inner_h, gap = Layout.metrics(ctx.width, body_h)
    local ranges = {}
    for _i, place in ipairs(placements) do
        local comp = self.components[place.id]
        if comp then
            local range = comp:heightRange(ctx, { width = inner_w, height = inner_h })
            range.id = place.id
            ranges[#ranges + 1] = range
        end
    end
    local packs = Layout.paginate(ranges, inner_h, gap)
    local next_list = Widgets.applyPacks(placements, packs)
    Components.saveWidgets(next_list)
end

--- 移除指定组件的摆放记录并刷新首页布局。
---@param self BookHome 当前视图或布局实例
---@param id string 组件、分页或数据源的标识
local function deleteWidget(self, id)
    local list = Components.widgets()
    local out = {}
    for _i, item in ipairs(list) do
        if item.id ~= id then out[#out + 1] = item end
    end
    Components.saveWidgets(out)
    redraw(self)
end

--- 定位组件的摆放记录、所在页的有序记录及其页内序号。
---@param list table 组件摆放记录
---@param id string 组件标识
---@return table|nil item, table page_items, integer|nil pos
local function locate(list, id)
    local item = Widgets.find(list, id)
    if not item then return nil, {}, nil end
    local page_items = Widgets.onPage(list, item.page)
    for i, row in ipairs(page_items) do
        if row.id == id then return item, page_items, i end
    end
    return item, page_items, nil
end

--- 在当前页内移动指定组件，保存顺序并重新排版。
---@param self BookHome 当前视图或布局实例
---@param id string 组件、分页或数据源的标识
---@param delta number 相对于当前位置的偏移量
local function moveInPage(self, id, delta)
    local list = Components.widgets()
    local _item, page_items, pos = locate(list, id)
    if not pos then return end
    local next_pos = pos + delta
    if next_pos < 1 or next_pos > #page_items then return end
    local a, b = page_items[pos], page_items[next_pos]
    a.order, b.order = b.order, a.order
    Components.saveWidgets(list)
    redraw(self)
end

--- 把指定组件移到相邻页，保存分页位置并重新排版。
---@param self BookHome 当前视图或布局实例
---@param id string 组件、分页或数据源的标识
---@param delta_page number 目标页相对于当前页的偏移量
local function movePage(self, id, delta_page)
    local list = Components.widgets()
    local item = Widgets.find(list, id)
    if not item then return end
    local target = item.page + delta_page
    if target < 1 then return end
    local pages = Widgets.pageCount(list)
    if target > pages + 1 then target = pages + 1 end
    item.page = target
    item.order = #Widgets.onPage(list, target) + 1
    Components.saveWidgets(Widgets.reindex(list))
    self.page = target
    redraw(self)
end

--- 根据当前组件位置生成可用的页内移动和跨页移动操作。
---@param self BookHome 当前视图或布局实例
---@param id string 组件、分页或数据源的标识
local function showMove(self, id)
    local item, page_items, pos = locate(Components.widgets(), id)
    if not item then return end
    Edit.showMoveDialog({
        can_up = pos ~= nil and pos > 1,
        can_down = pos ~= nil and pos < #page_items,
        can_prev_page = item.page > 1,
        can_next_page = true,
        on_up = function() moveInPage(self, id, -1) end,
        on_down = function() moveInPage(self, id, 1) end,
        on_prev_page = function() movePage(self, id, -1) end,
        on_next_page = function() movePage(self, id, 1) end,
    })
end

--- 打开组件高度设置，应用默认高度、填满或指定高度后重排。
---@param self BookHome 当前视图或布局实例
---@param id string 组件、分页或数据源的标识
---@param range BookHomeHeightSpec 组件内容高度
---@param placement table 当前组件保存的页码、顺序和高度记录
local function showHeight(self, id, range, placement)
    local comp = Components.find(id)
    Edit.showHeightDialog({
        label = comp and comp.label or id,
        range = range,
        current = placement.height,
        on_apply = function(height)
            local list = Components.widgets()
            local item = Widgets.find(list, id)
            if not item then return end
            item.height = height
            Components.saveWidgets(list)
            redraw(self)
        end,
    })
end

--- 打开组件上下左右边距设置，写回放置表后重排。
---@param self BookHome
---@param id string
---@param placement table
local function showMargin(self, id, placement)
    local comp = Components.find(id)
    Edit.showMarginDialog({
        label = comp and comp.label or id,
        current = placement.margin,
        on_apply = function(margin)
            local list = Components.widgets()
            local item = Widgets.find(list, id)
            if not item then return end
            item.margin = margin
            Components.saveWidgets(list)
            redraw(self)
        end,
    })
end

--- 尚未摆上首页的已注册组件。
---@return table[] candidates { id, label, icon, category, hint } 列表，按注册顺序
local function unplaced()
    local placed = {}
    for _i, item in ipairs(Components.widgets()) do placed[item.id] = true end
    local candidates = {}
    for _i, comp in ipairs(Components.list()) do
        if not placed[comp.id] then
            candidates[#candidates + 1] = {
                id = comp.id,
                label = comp.label,
                icon = comp.icon,
                category = comp.category,
                hint = comp.hint,
            }
        end
    end
    return candidates
end

--- 未上屏的组件均可添加；当前页放不下则落到新页。
---@param self BookHome 当前视图或布局实例
---@param body_h number 扣除固定控件后的正文高度，单位像素
---@param width number 目标宽度，单位像素
local function showAdd(self, body_h, width)
    local candidates = unplaced()
    if #candidates == 0 then return end
    Edit.showAddDialog(candidates, function(id)
        local next_list = Components.widgets()
        local ctx = self.desktop:ctx()
        local inner_w, inner_h, gap = Layout.metrics(width, body_h)
        local page_items = Widgets.onPage(next_list, self.page)
        local mins = {}
        for _i, place in ipairs(page_items) do
            local spec = self.components[place.id] or Components.find(place.id)
            if spec then
                local range = spec:heightRange(ctx, { width = inner_w, height = inner_h })
                range.placement = place
                mins[#mins + 1] = Layout.packHeight(range)
            end
        end
        local spec = Components.find(id)
        local need = spec and spec:heightRange(ctx, { width = inner_w, height = inner_h }).height or 1
        local fits = #page_items == 0 or Widgets.canFit(mins, need, inner_h, gap)
        local page, order = Widgets.appendSlot(next_list, self.page, fits)
        self.page = page
        next_list[#next_list + 1] = {
            id = id,
            page = page,
            order = order,
            height = "default",
        }
        Components.saveWidgets(next_list)
        redraw(self)
    end)
end

--- 编辑态翻页条中间：「添加」（还有没摆上的组件时）+「完成」。
---@param self BookHome
---@param body_h number 正文高
---@param w number 宽
---@return table
local function editActions(self, body_h, w)
    local row = HorizontalGroup:new{ align = "center" }
    if #unplaced() > 0 then
        row[#row + 1] = Button:new{ icon = "add", text = _("添加"), callback = function() showAdd(self, body_h, w) end }
        row[#row + 1] = HorizontalSpan:new{ width = Theme.px(Theme.current().space.sm) }
    end
    row[#row + 1] = Button:new{ icon = "check", text = _("完成"), variant = "primary",
        callback = function() self:exitEdit() end }
    return row
end

--- 按当前尺寸和配置拼装整页：组件区 + 翻页条；非编辑态长按进编辑。
---@param self BookHome
---@return table
local function assemble(self)
    local ctx = self.desktop:ctx()
    local t = Theme.current()
    local w, h = ctx.width, ctx.height
    local pager_h = Theme.px(t.control.height)
    -- 浏览态按上次是否多页决定留不留翻页条；排出来页数和这个猜测不符才重排一次。
    -- 编辑态翻页条中间是「添加 / 完成」，始终留着。
    local show_pager = self.editing or self.pages > 1
    local body_h = show_pager and math.max(1, h - pager_h) or h
    -- 本次组装的组件共用一份最近书架 / 统计日表；对应事件作废。
    self.shelf_memo = {}
    self.stats_memo = {}
    ctx.shelf_memo = self.shelf_memo
    ctx.stats_memo = self.stats_memo
    ensureLayout(self, ctx, body_h)

    local wrap
    if self.editing then
        wrap = function(widget, meta)
            local child = self.components[meta.id] --[[@as table]]
            local open = child.showSettings
            return Edit.wrap(widget, meta, {
                on_delete = function(id) deleteWidget(self, id) end,
                on_move = function(id) showMove(self, id) end,
                on_height = function(id, range, placement) showHeight(self, id, range, placement) end,
                on_margin = function(id, placement) showMargin(self, id, placement) end,
                on_settings = type(open) == "function" and function() open(child, self.desktop) end or nil,
            })
        end
    end

    local body
    body, self.page, self.pages, self.visible = Layout.build(ctx, self.components, self.page, {
        body_height = body_h,
        wrap = wrap,
        focus = self.focus,
    })
    self.focus = nil
    if not self.editing and show_pager ~= (self.pages > 1) then
        body:free()
        show_pager = not show_pager
        body_h = show_pager and math.max(1, h - pager_h) or h
        body, self.page, self.pages, self.visible = Layout.build(ctx, self.components, self.page, {
            body_height = body_h,
            wrap = wrap,
        })
    end
    local column = { align = "left", body }
    if show_pager then
        column[#column + 1] = Pager.widget({
            width = w,
            page = self.page,
            pages = self.pages,
            dots = true,
            center = self.editing and editActions(self, body_h, w) or nil,
            keys = false,
            on_page = function(page) self:turn(page - self.page) end,
        })
    end
    local holder = InputContainer:new{
        dimen = Geom:new{ w = w, h = h },
        Box:new{
            style = { bg = t.color.page },
            width = w,
            height = h,
            VerticalGroup:new(column),
        },
    }
    if not self.editing then
        holder.ges_events = {
            HoldHomeEdit = { GestureRange:new{ ges = "hold", range = function() return holder.dimen end } },
        }
        holder.onHoldHomeEdit = function()
            self:enterEdit()
            return true
        end
    end
    return holder
end

--- 把首页页码限制在有效范围内，页码变化时重建。
---@param delta number 相对于当前位置的偏移量
function Home:turn(delta)
    local next_page = Input.page(self.page + delta, self.pages)
    if next_page == self.page then return end
    self.page = next_page
    redraw(self)
end

--- 当前页第一个组件：浏览态会把超高的钉页拆成多页，页码和编辑态不一致，切换时按它定位。
---@param self BookHome
local function firstVisible(self)
    for _idx, place in ipairs(Components.widgets()) do
        if self.visible[place.id] then return place.id end
    end
end

function Home:enterEdit()
    if self.editing then return end
    self.editing = true
    self.focus = firstVisible(self)
    redraw(self)
    -- 组件上叠网点遮罩，局刷会留残影。ui 波形清灰阶，不用 full：
    -- full 会让下一次桌面重绘在墨水屏 ioctl 里堵住 1 秒以上。
    local desktop = self.desktop
    if desktop.active and desktop.tab == "home" and require("utils.settings").get("ui").mesh_mask then
        require("ui/uimanager"):setDirty(desktop, "ui")
    end
end

--- 返回键：编辑态下退出编辑（而非退回首页 / 退出 KOReader）；浏览态交回上层处理。
---@return boolean
function Home:onBack()
    if not self.editing then return false end
    self:exitEdit()
    return true
end

--- 退出编辑模式；每个编辑动作已各自落盘。
function Home:exitEdit()
    if not self.editing then return end
    self.editing = false
    self.focus = firstVisible(self)
    redraw(self)
end

--- 同步组件实例、新建整页，再按可见性驱动组件 activate / deactivate。
---@return table
function Home:updateView()
    self:sync()
    local widget = assemble(self)
    applyVisible(self)
    return widget
end

--- 只记前台：调用方（switchTab / Desktop:activate）紧接着整页重建，组件由 applyVisible 启动。
---@param _changed boolean|nil
function Home:activate(_changed)
    self.active = true
end

--- 退出编辑态，然后暂停全部组件。
function Home:deactivate()
    self.active = false
    self.editing = false
    applyVisible(self)
end

function Home:destroy()
    self.active = false
    for _id, child in pairs(self.components) do child:destroy() end
    self.components = {}
    self.editing = false
end

--- 布局设置 / 换源 / 首页刷新 / 详情变化重建整页；滑动翻页；其余事件转给组件。
---@param event string|table 父组件转发的事件名称或事件对象
---@param payload any 与事件一起传入的数据
function Home:onEvent(event, payload)
    if event == "home_changed" then
        redraw(self)
        return
    end
    if event == "swipe" then
        if self.editing then return end
        if payload.direction == "west" then
            self:turn(1)
        elseif payload.direction == "east" then
            self:turn(-1)
        end
        return
    end
    if event == "shelf_changed" then self.shelf_memo.key = nil end
    -- 组件 ctx 仍引用同一张 memo：清字段再广播，同页多组件只重读一次。
    if event == "stats_changed" then
        local memo = self.stats_memo
        memo.scope_key, memo.daily, memo.day_books = nil, nil, nil
        memo.finished_year, memo.finished_year_for = nil, nil
    end
    broadcast(self, "onEvent", event, payload)
    if event == "home_refresh" or event == "detail_dirty" then redraw(self) end
end

return Home
