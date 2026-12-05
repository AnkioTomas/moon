--[[--
主体：书架。按图书馆当前排序列出在架书封面，点封面开书，标题行「更多 ›」进图书馆。
行数可选一行 / 两到四行 / 自动（按分配高度能放几行放几行，配合编辑页的「填满」）；
只查放得下的那几本（LIMIT 行×列），不读整库。

@module koplugin.book.desktop.pages.home.shelf
--]]

local Book = require("ui.widgets.book")
local CoverCell = require("ui.widgets.cover")
local CenterContainer = require("ui/widget/container/centercontainer")
local Geom = require("ui/geometry")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local LeftContainer = require("ui/widget/container/leftcontainer")
local MoonSettings = require("utils.settings")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local Theme = require("ui.themes")
local Tap = require("ui.themes.widgets.tap")
local Text = require("ui.themes.widgets.text")
local _ = require("gettext")
local T = require("ffi/util").template

local MAX_ROWS, DEFAULT_ROWS = 4, 1
local MIN_COLS, MAX_COLS, DEFAULT_COLS = 3, 8, 4

---@class BookHomeShelf : BookHomeComponent
local M = {
    id = "shelf",
    label = _("书架"),
    icon = "shelves",
    category = "shelf",
    hint = _("在架书的封面"),
}
setmetatable(M, require("desktop.pages.home.base"))
M.__index = M

local function home() return MoonSettings.get("desktop.pages.home") end

local function save(key, value)
    local h = home()
    h[key] = value
    MoonSettings.save("desktop.pages.home", h)
end

--- 行数：1–4；0 为自动（按分配高度）。
---@return integer
function M.rows()
    local n = math.floor(tonumber(home().home_shelf_rows) or DEFAULT_ROWS)
    return (n >= 0 and n <= MAX_ROWS) and n or DEFAULT_ROWS
end

---@return integer
function M.cols()
    local n = math.floor(tonumber(home().home_shelf_cols) or DEFAULT_COLS)
    return math.max(MIN_COLS, math.min(MAX_COLS, n))
end

--- 封面下是否显示书名；独立开关，不跟图书馆的 library_title。
---@return boolean
function M.showTitle()
    return home().home_shelf_show_title ~= false
end

--- 封面下是否显示作者；独立开关，不跟图书馆的 library_author。
---@return boolean
function M.showAuthor()
    return home().home_shelf_show_author == true
end

--- 编辑态设置表单：行数（含自动）、每行本数、书名 / 作者。
---@param desktop BookDesktop
function M:showSettings(desktop)
    local function refresh() desktop:onEvent("home_refresh") end
    require("ui.themes.widgets.settings"):new{
        title = M.label,
        items = function(page)
            return {
                { title = _("行数"), icon = "view_agenda",
                  items = {
                      { value = 1, text = _("一行") }, { value = 2, text = _("两行") },
                      { value = 3, text = _("三行") }, { value = 4, text = _("四行") },
                      { value = 0, text = _("自动") },
                  },
                  current = M.rows(),
                  on_select = function(value)
                      save("home_shelf_rows", value)
                      refresh()
                  end },
                { title = _("每行数量"), icon = "grid_view", chevron = true, status = T(_("%1 本"), M.cols()),
                  callback = function()
                      require("ui.themes.widgets.spin"):new{
                          title = _("每行数量"),
                          fields = { { value = M.cols(), min = MIN_COLS, max = MAX_COLS } },
                          callback = function(value)
                              save("home_shelf_cols", math.max(MIN_COLS, math.min(MAX_COLS, math.floor(tonumber(value) or DEFAULT_COLS))))
                              refresh()
                              page:updateView()
                          end,
                      }:show()
                      return false
                  end },
                { title = _("显示书名"), toggle = true, checked = M.showTitle(),
                  callback = function() save("home_shelf_show_title", not M.showTitle()) refresh() end },
                { title = _("显示作者"), toggle = true, checked = M.showAuthor(),
                  callback = function() save("home_shelf_show_author", not M.showAuthor()) refresh() end },
            }
        end,
    }:show()
end

--- 固定列数下的单元格度量（宽度决定封面，封顶到 max_h）。最近阅读列表也用它。
---@param width number
---@param cols integer
---@param extra number 封面下书名 / 作者占高
---@param max_h number 封面高度上限
---@return number slot_w, number cw, number ch, number gap, number row_gap, number cell_h
function M.metrics(width, cols, extra, max_h)
    local slot_w, cw, ch, _cols, gap, row_gap, cell_h = CoverCell.denseCoverMetrics(math.max(1, width), 0, {
        title_extra = extra, max_h = max_h, min_cols = cols, max_cols = cols,
    })
    if ch > max_h then
        ch = max_h
        cw = CoverCell.stretchW(slot_w, math.max(1, math.min(slot_w, math.floor(ch * 2 / 3))), ch)
        cell_h = ch + extra
    end
    return slot_w, cw, ch, gap, row_gap, cell_h
end

--- 封面配置：title / author 取本组件自己的开关，不跟图书馆。
---@return table
local function coverConf()
    local lib = CoverCell.libraryConf()
    lib.home, lib.title, lib.author = true, M.showTitle(), M.showAuthor()
    return lib
end

local function metrics(width, lib)
    return M.metrics(width, M.cols(), Book.captionExtra(lib.title, lib.author, lib.kobo), CoverCell.gridCoverMaxH())
end

--- 区块标题行高（caption 实测 + xs 下边距）。
---@return number
function M.headerHeight()
    return Text.line("caption", "0"):getSize().h + Theme.px(Theme.current().space.xs)
end
local headerHeight = M.headerHeight

--- 自动行数默认按两行给内容高度，编辑页设成「填满」时再按分配高度多放。
---@return BookHomeHeightSpec
function M:heightRange(_ctx, opts)
    local _sw, _cw, _ch, _gap, row_gap, cell_h = metrics(opts.width, coverConf())
    local rows = M.rows() == 0 and 2 or M.rows()
    return { height = headerHeight() + cell_h * rows + row_gap * (rows - 1) }
end

--- 按图书馆当前排序取前 n 本在架书。
---@param ctx table
---@param n integer
---@return Book[] books, integer|nil count
function M.books(ctx, n)
    local Catalog = require("book.catalog")
    local source = ctx.source or (ctx.desktop and ctx.desktop.source)
    local scope = Catalog.libraryScope(source and source.id)
    if not (type(scope) == "string" and scope ~= "" or type(scope) == "table" and #scope > 0) then return {} end
    local library = ctx.desktop and ctx.desktop.library
    local sort = library and library.sort or MoonSettings.get("desktop").library_sort
    local rows, count = Catalog.listBooks(scope, { sort = sort, limit = n })
    return Catalog.toList(rows, count, type(scope) == "string" and scope or nil).data, count
end

---@return table
function M:createWidget()
    local ctx, opts = self.ctx, self.opts
    local t = Theme.current()
    local w, h = opts.width, opts.height
    local lib = coverConf()
    local slot_w, cw, ch, gap, row_gap, cell_h = metrics(w, lib)
    local grid_h = math.max(1, h - headerHeight())
    local fit = math.max(1, math.floor((grid_h + row_gap) / (cell_h + row_gap)))
    local rows = M.rows() == 0 and fit or math.min(M.rows(), fit)
    local cols = M.cols()
    local books, count = M.books(ctx, rows * cols)
    local body
    if #books > 0 then
        ctx.on_detail = function(book) require("desktop.detail").open(ctx.desktop, "library", book) end
        local on_open = CoverCell.opener(self, ctx, require("desktop.open").book)
        body = require("desktop.pages.library").buildGrid(ctx, books, {
            rows = rows, cols = cols, pad = 0, gap = gap, row_gap = row_gap, slot_w = slot_w, cw = cw, ch = ch,
        }, on_open, true, lib)
    else
        body = CenterContainer:new{
            dimen = Geom:new{ w = w, h = grid_h },
            Text.line("caption", _("没有书籍"), { color = t.color.muted }),
        }
    end
    local accent = Theme.chrome()
    local more = Tap.wrap(Text.line("caption", _("更多 ›"), { color = accent }), function()
        local desktop = ctx.desktop
        if not desktop then return end
        desktop.library:reset()
        desktop:switchTab("library")
    end)
    local more_size = more:getSize()
    local label_w = math.max(1, w - more_size.w)
    -- TextWidget 的 width 只是上限：外包定宽容器，「更多 ›」才能靠右。
    local label = LeftContainer:new{
        dimen = Geom:new{ w = label_w, h = more_size.h },
        Text.line("caption", (count or 0) > 0 and T(_("书架 · %1"), count) or _("书架"),
            { width = label_w, color = accent, bold = true }),
    }
    return VerticalGroup:new{
        align = "left",
        HorizontalGroup:new{ align = "center", label, more },
        VerticalSpan:new{ width = Theme.px(t.space.xs) },
        body,
    }
end

return M
