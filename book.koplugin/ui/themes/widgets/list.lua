--[[--
主题选项列表（替代 Menu / Popup.list）：分页不滚动，单选或多选。

  全屏（默认）                         居中（centered=true）
  +-------------------------------+    +---------------------+
  | [<]       标题          [×]   |    | 标题                |
  |-------------------------------|    | (o) 选项一          |
  | (o) 选项一          当前值 >  |    | (•) 选项二          |
  | (•) 选项二                    |    | [<]   1 / 2    [>]  |
  | …                             |    +---------------------+
  | [<]        1 / 3         [>]  |
  |  [分栏一]  [分栏二]  [分栏三] |   tabs 缺省钉在底部；place="top" 则改到标题栏下
  +-------------------------------+   顶部分类一行放不下时左右翻页，不把名字截成省略号

subtitle 只在全屏标题栏里显示；居中面板点外面关，全屏点右上角或返回键关；左右滑翻页。
居中面板可给 anchor 矩形（贴着按钮弹出，每页行数按锚点上下较大一侧的空间算）与 inner_width（内容宽上限，物理像素）。
columns：每行几项（默认 1），按行优先排；多列时不画右侧状态字，每页条数 = 列数 × 行数。
左上角按钮：left_icon + left_callback（仅全屏）。
items：{ text, value, icon, mandatory（右侧状态字）, widget（右侧控件，优先于 mandatory；
         可给函数，翻到该页才构建）, image / image_w / image_h（缩略图，逻辑像素）,
         enabled, checked, callback, keep_open, chevron（画右箭头，如进入子菜单） }
  checked 为 nil 的项不画选择标记；非 nil 时单选画 radio、多选画 checkbox。
  callback：单选时代替 on_select 调 callback()；多选时先 callback(checked, item) 再 on_toggle。
单选：点按即关窗（keep_open 的项不关），再 callback() 或 on_select(value, item)；
      打开时翻到第一个 checked 项所在页，该项按选中样式画。
      给了 current 时不看 checked：value == current 的项选中，每项都画 radio（不改调用方的 items）。
多选：点按就地翻转 item.checked（会改调用方的 items）并 on_toggle(value, checked, item)，不关窗；
      结果在 close_callback 里读 items。
分栏：tabs = { tabs = { { id, text, icon } }, active = id, on_tab = fun(id): items, place? = "top" }；
      切栏时 on_tab 返回新项，翻到其 checked 项所在页。place = "top" 画在标题栏下，缺省钉底栏。
      顶部分类按整词排，一行放不下就分页，左右按钮只在多于一页时出现。

  List:new{ title = "排序", items = items, on_select = fn }:show()
  list:setItems(items)   -- 异步加载后替换内容，停留在原页（越界则夹到末页）

@module koplugin.book.ui.themes.widgets.list
--]]

local UIManager = require("ui/uimanager")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local Theme = require("ui.themes")
local Box = require("ui.themes.widgets.box")
local Button = require("ui.themes.widgets.button")
local Modal = require("ui.themes.widgets.modal")
local Pager = require("ui.themes.widgets.pager")
local Row = require("ui.themes.widgets.row")
local Tabbar = require("ui.themes.widgets.tabbar")
local Tabs = require("ui.themes.widgets.tabs")
local TitleBar = require("ui.themes.widgets.titlebar")

---@class BookThemeListTabs
---@field tabs table[] { id, text, icon }
---@field place "top"|nil "top" 时页签在标题栏下；缺省钉在底部
---@field active any
---@field on_tab fun(id: any): table[]

---@class BookThemeList : BookThemeModal
---@field title string|nil
---@field subtitle string|nil
---@field items table[]
---@field multi boolean
---@field centered boolean
---@field left_icon string|nil
---@field left_callback fun()|nil
---@field tabs BookThemeListTabs|nil
---@field current any 单选当前值；非 nil 时代替各项 checked
---@field inner_width number|nil 居中面板内容宽上限（物理像素）；缺省标准弹窗宽
---@field on_select fun(value: any, item: table)|nil
---@field on_toggle fun(value: any, checked: boolean, item: table)|nil
---@field page integer
---@field per_page integer
---@field header table|fun(width: number): table|nil 标题栏下方的固定内容（卷列表的续读卡）
---@field row_height number|nil 行高（逻辑像素）；nil 用主题行高
local List = Modal:extend{
    title = nil,
    subtitle = nil,
    items = nil,
    multi = false,
    centered = false,
    left_icon = nil,
    left_callback = nil,
    tabs = nil,
    current = nil,
    on_select = nil,
    on_toggle = nil,
    header = nil,
    row_height = nil,
}

--- 固定头部：给了函数就每次重建（续读进度会变），给了控件就复用。
---@return table|nil
function List:buildHeader()
    local header = self.header
    if type(header) == "function" then header = header(self.row_w) end
    return header
end

function List:init()
    self.covers_fullscreen = not self.centered
    Modal.init(self)
    self:updateView()
end

--- 列表中是否存在带副标题的行；用于按真实行高算每页条数，避免双行内容把翻页条顶出屏幕。
---@param items table[]|nil
---@return boolean
local function hasSubtitle(items)
    for _idx, item in ipairs(items or {}) do
        if item.subtitle and item.subtitle ~= "" then return true end
    end
    return false
end

--- 分栏占位高度。顶部页签按画出来的高度算，底栏用固定高度。
---@return number
function List:tabChrome()
    if not self.tabs then return 0 end
    if self.tabs.place == "top" then return self:tabBar():getSize().h end
    return Tabbar.plainHeight()
end

--- 标题下的文字页签。一行排得下就原样返回；排不下按整词分页，左右按钮翻页。
--- 单个名字比分页后的行还宽时，这一页才截断，避免画出屏幕。
---@param self List
---@param on_tab fun(id: any)
---@return table
local function topTabs(self, on_tab)
    local width = self.row_w
    local tabs = self.tabs.tabs or {}
    local t = Theme.current()
    local tight = Theme.px(t.space.sm)
    local function row(list, row_w, rule, pad)
        return Tabs.row({
            width = row_w,
            tabs = list,
            active = self.tabs.active,
            on_tab = on_tab,
            pad = pad,
            rule = rule,
        })
    end
    local whole = row(tabs, width, true)
    if whole:getSize().w <= width then return whole end
    -- 默认间距只差一点点时先收紧，仍放不下再分页。
    whole = row(tabs, width, true, tight)
    if whole:getSize().w <= width then return whole end
    local h = Theme.px(t.control.height)
    local inner = math.max(1, width - h * 2)
    local pages, batch = {}, {}
    for _i, tab in ipairs(tabs) do
        batch[#batch + 1] = tab
        if #batch > 1 and row(batch, inner, false, tight):getSize().w > inner then
            local stay = {}
            for i = 1, #batch - 1 do stay[i] = batch[i] end
            pages[#pages + 1] = stay
            batch = { tab }
        end
    end
    if #batch > 0 then pages[#pages + 1] = batch end
    if #pages < 2 then
        return Tabs.row({
            width = width, tabs = tabs, active = self.tabs.active, on_tab = on_tab, fit = true,
        })
    end
    local page = self._tab_page
    if not page then
        page = 1
        for i, shown in ipairs(pages) do
            for _j, tab in ipairs(shown) do
                if tab.id == self.tabs.active then page = i end
            end
        end
    end
    if page > #pages then page = #pages end
    if page < 1 then page = 1 end
    local shown = pages[page]
    local labels = row(shown, inner, false, tight)
    if labels:getSize().w > inner then
        labels = Tabs.row({
            width = inner, tabs = shown, active = self.tabs.active,
            on_tab = on_tab, fit = true, rule = false,
        })
    end
    local function turn(dir)
        self._tab_page = page + dir
        self:refresh()
    end
    return VerticalGroup:new{
        align = "left",
        HorizontalGroup:new{
            align = "center",
            Button:new{
                icon = "chevron_left", variant = "ghost", width = h, height = h,
                enabled = page > 1, callback = function() turn(-1) end,
            },
            labels,
            Button:new{
                icon = "chevron_right", variant = "ghost", width = h, height = h,
                enabled = page < #pages, callback = function() turn(1) end,
            },
        },
        Tabs.rule(width, 1, t.color.faint),
    }
end

--- 分栏控件。place = "top" 是标题下的文字页签，否则是底栏图标格。
---@return table|nil
function List:tabBar()
    if not self.tabs then return nil end
    local function on_tab(id) self:switchTab(id) end
    if self.tabs.place == "top" then return topTabs(self, on_tab) end
    return Tabbar.plain({
        width = self.row_w,
        tabs = self.tabs.tabs,
        active = self.tabs.active,
        on_tab = on_tab,
    })
end

function List:updateView()
    local t = self.theme
    self.row_w = self.centered and self:innerWidth() or self.dimen.w
    self.row_h = self.row_height and Theme.px(self.row_height) or Row.height(hasSubtitle(self.items))
    self.pitch = self.row_h + Theme.px(t.row.divider)
    self.header_widget = self:buildHeader()
    local header_h = self.header_widget and self.header_widget:getSize().h or 0
    local chrome = TitleBar.height() + self:tabChrome()
    if self.centered then
        self:setDialog{ title = self.title }
        chrome = self[1]:getSize().h + Theme.px(t.space.sm) * 2
    end
    chrome = chrome + Theme.px(t.control.height) + header_h
    local room = self.dimen.h
    local a = self.anchor
    if type(a) == "table" then
        room = math.max(a.y, self.dimen.h - a.y - a.h) - Theme.px(t.space.sm) * 2
    end
    self.per_page = math.max(1, math.floor((room - chrome) / self.pitch)) * (self.columns or 1)
    self.page = math.max(1, math.min(self:pages(), self.page or self:checkedPage()))
    self:rebuild()
end

--- 居中面板内容宽：标准弹窗宽，给了 inner_width 时取较小者。
---@return number 物理像素
function List:innerWidth()
    return math.min(self.inner_width or math.huge, Modal.innerWidth(self))
end

--- 重画：嵌在别的窗口里时刷所在窗口。
--- 居中面板变矮时连底下窗口一起重画：网纹遮罩不盖底，只刷自己会把旧面板留在新面板外面。
function List:refresh()
    local old_h = self[1] and self[1]:getSize().h
    self:rebuild()
    local shrunk = self.centered and old_h and self[1]:getSize().h < old_h
    UIManager:setDirty(shrunk and "all" or self.show_parent or self, "ui")
end

---@return integer
function List:pages()
    return math.max(1, math.ceil(#self.items / self.per_page))
end

--- 项的选中态：给了 current 按值比，否则取 item.checked（nil 表示不画标记）。
---@param item table
---@return boolean|nil
function List:checked(item)
    if self.current ~= nil then return item.value == self.current end
    return item.checked
end

--- 第一个选中项所在页；没有则第 1 页。
---@return integer
function List:checkedPage()
    for i, item in ipairs(self.items) do
        if self:checked(item) then return math.ceil(i / self.per_page) end
    end
    return 1
end

--- 选择标记图标；未参与选择的项用自己的 icon。
---@param item table
---@return string|nil
function List:markIcon(item)
    local checked = self:checked(item)
    if checked == nil then return item.icon end
    if self.multi then return checked and "check_box" or "check_box_outline_blank" end
    return checked and "radio_button_checked" or "radio_button_unchecked"
end

---@param item table
function List:choose(item)
    if self.multi then
        item.checked = not item.checked
        if item.callback then item.callback(item.checked, item) end
        if self.on_toggle then self.on_toggle(item.value, item.checked, item) end
        self:refresh()
        return
    end
    if not item.keep_open then self:close() end
    if item.callback then
        item.callback()
    elseif self.on_select then
        self.on_select(item.value, item)
    end
end

--- 按当前页重建面板。
function List:rebuild()
    local t = self.theme
    local pages = self:pages()
    local rows = VerticalGroup:new{ align = "left" }
    local first = (self.page - 1) * self.per_page
    local columns = self.columns or 1
    local cell_w = math.floor(self.row_w / columns)
    local line
    for i = first + 1, math.min(#self.items, first + self.per_page) do
        local item = self.items[i]
        local status = item.widget
        if type(status) == "function" then status = status() end
        if columns > 1 then status = nil end
        local cell = Row.widget({
            width = cell_w,
            icon = self:markIcon(item),
            image = item.image,
            image_w = item.image_w,
            image_h = item.image_h,
            title = item.text,
            subtitle = item.subtitle,
            height = self.row_height,
            image_headers = item.image_headers,
            status = status or item.mandatory,
            chevron = item.chevron == true,
            action_icon = columns == 1 and item.action_icon or nil,
            action_callback = columns == 1 and item.action_callback or nil,
            selected = not self.multi and self:checked(item) == true,
            enabled = item.enabled,
            callback = function() self:choose(item) end,
        })
        if columns == 1 then
            rows[#rows + 1] = cell
        else
            if (i - first - 1) % columns == 0 then
                line = HorizontalGroup:new{ align = "top" }
                rows[#rows + 1] = line
            end
            line[#line + 1] = cell
        end
    end
    local pager = pages > 1 and Pager.widget({
        width = self.row_w,
        page = self.page,
        pages = pages,
        range = self.dimen,
        on_page = function(page) self:goPage(page) end,
    })
    if self.centered then
        local body = VerticalGroup:new{ align = "left", rows }
        if pager then
            -- 末页不满也补成整页高，翻页时面板和翻页条不跳位置。
            local shown = math.min(#self.items, first + self.per_page) - first
            local missing = math.ceil(self.per_page / columns) - math.ceil(shown / columns)
            body[#body + 1] = VerticalSpan:new{ width = missing * self.pitch }
            body[#body + 1] = pager
        end
        self:setDialog{ title = self.title, body = body }
        return
    end
    -- 全屏：翻页条钉在底部；分栏缺省也钉底部，place = "top" 时贴在标题栏下。行不满一页时中间补空。
    local bar = TitleBar.widget({
        width = self.row_w, title = self.title, subtitle = self.subtitle,
        left_icon = self.left_icon, left_callback = self.left_callback,
        right_icon = "close", right_callback = function() self:dismiss() end,
    })
    local tabbar = self:tabBar()
    local tabs_top = self.tabs and self.tabs.place == "top"
    self.header_widget = self:buildHeader()
    local header_h = self.header_widget and self.header_widget:getSize().h or 0
    local used = bar:getSize().h + header_h + rows:getSize().h
        + (pager and pager:getSize().h or 0) + (tabbar and tabbar:getSize().h or 0)
    local page = VerticalGroup:new{
        align = "left",
        bar,
    }
    if tabs_top and tabbar then page[#page + 1] = tabbar end
    if self.header_widget then page[#page + 1] = self.header_widget end
    page[#page + 1] = rows
    page[#page + 1] = VerticalSpan:new{ width = math.max(0, self.dimen.h - used) }
    if pager then page[#page + 1] = pager end
    if tabbar and not tabs_top then page[#page + 1] = tabbar end
    self:setPanel(Box:new{ style = { bg = t.color.page }, width = self.dimen.w, height = self.dimen.h, page })
end

---@param page integer
function List:goPage(page)
    self.page = math.max(1, math.min(self:pages(), page))
    self:refresh()
end

--- 替换全部项，停在原页（越界夹到末页）。
---@param items table[]
function List:setItems(items)
    self.items = items
    self:goPage(self.page)
end

--- 切分栏：换成 on_tab 返回的项，翻到其 checked 项所在页。
---@param id any
function List:switchTab(id)
    self.tabs.active = id
    self.items = self.tabs.on_tab(id)
    self:goPage(self:checkedPage())
end

return List
