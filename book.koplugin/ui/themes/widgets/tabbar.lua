--[[--
主题底栏 Tab：顶部分割线 + 等分格子；选中格用 selected 令牌（底色 / 文字色 / 底部指示条）。

  +-----------------------------------------+
  | ─────────────────────────────────────── |
  |  [icon]    [icon]    [icon]    [icon]   |
  |   首页      书架      书城      设置    |
  |   ━━━                                   |   selected.mark > 0 才画
  +-----------------------------------------+

  Tabbar.widget({ width = w, tabs = { { id = "home", text = "首页", icon = "home" } },
      active = "home", on_tab = function(id) … end })

opts.translucent：壁纸透底时用，选中格浅色底按 50% 叠在壁纸上（深色或彩色选中底不处理，字会看不清）。
opts.plain：壁纸透底时用，未选中格的图标文字用主文字色而不是 faint（选中格不变）。
Tabbar.plain / Tabbar.plainHeight：不受扩展改写的版本，页内页签用。
opts.show_labels：false 时只显示图标；高度与触摸区不变。

未选中格：页面底色 + faint 文字；点当前格不回调，但照样吞掉点按（不漏给下层手势）。
on_hold(id)：长按格子。
on_tab(id, rect) 的 rect 是被点格子的屏幕矩形，可作弹层锚点。

@module koplugin.book.ui.themes.widgets.tabbar
--]]

local Blitbuffer = require("ffi/blitbuffer")
local CenterContainer = require("ui/widget/container/centercontainer")
local Geom = require("ui/geometry")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local LineWidget = require("ui/widget/linewidget")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local Icon = require("ui.themes.widgets.icon")
local Theme = require("ui.themes")
local Box = require("ui.themes.widgets.box")
local Tap = require("ui.themes.widgets.tap")

---@class BookThemeTabbar
local Tabbar = {}

local function plainHeight()
    local t = Theme.current()
    return Theme.px(t.control.height + t.space.lg)
end

--- 缺省底栏高度（含顶部分割线），供全屏页扣减内容区。
---@return number 物理像素
function Tabbar.height()
    return plainHeight()
end

---@param opts table
---@param total_h number
---@return table
local function build(opts, total_h)
    local t = Theme.current()
    local rule = math.max(1, Theme.px(t.row.divider))
    local cell_h = total_h - rule
    local cell_w = math.floor(opts.width / #opts.tabs)
    local sel = t.selected
    local plain = opts.plain
    local mark = Theme.px(sel.mark)
    local inactive_ink = plain and t.color.ink or t.color.faint
    local row = HorizontalGroup:new{ align = "top" }
    for _idx, tab in ipairs(opts.tabs) do
        local active = tab.id == opts.active
        local ink = active and sel.ink or inactive_ink
        local label = opts.show_labels == false and Icon.widget{
            name = tab.icon,
            file = tab.icon_file,
            size = t.control.icon,
            color = Theme.color(ink),
        } or Icon.label{
            name = tab.icon,
            file = tab.icon_file,
            text = tab.text,
            direction = "column",
            size = t.control.icon,
            color = Theme.color(ink),
            face = active and "cfont" or "xx_smallinfofont",
            font_size = t.font.caption + (active and 2 or 0),
            max_width = cell_w,
            gap = Theme.px(t.space.xs),
        }
        local cell = VerticalGroup:new{
            align = "center",
            Box:new{
                -- 选中格多带一个 border 键：壁纸只摘「只有 bg」的页底色，选中底色不能被摘掉。
                style = active and { bg = sel.bg, border = 0 } or { bg = t.color.page },
                width = cell_w,
                height = cell_h - mark,
                bg_alpha = active and opts.translucent and type(sel.bg) == "number" and sel.bg >= 0xC0
                    and sel.bg <= 0xFF and 50 or nil,
                label,
            },
        }
        if mark > 0 then
            -- 没选中的格留空隙而不是画页面色线：壁纸透底时页面色线会成为一道白条。
            cell[#cell + 1] = active and CenterContainer:new{
                dimen = Geom:new{ w = cell_w, h = mark },
                Box:new{
                    style = { bg = t.progress.fill },
                    width = math.floor(cell_w / 3), height = mark, keep_bg = true,
                },
            } or VerticalSpan:new{ width = mark }
        end
        local tap
        tap = Tap.wrap(cell, opts.on_tab and function()
            if not active then opts.on_tab(tab.id, tap.dimen) end
        end or nil, opts.on_hold and function()
            opts.on_hold(tab.id)
        end or nil)
        row[#row + 1] = tap
    end
    return VerticalGroup:new{
        align = "left",
        LineWidget:new{ background = Blitbuffer.Color8(t.color.rule), dimen = Geom:new{ w = opts.width, h = rule } },
        row,
    }
end

---@param opts table width/tabs/active/on_tab/height
---@return table
function Tabbar.widget(opts)
    return build(opts, opts.height or Tabbar.height())
end

--- 原样底栏：不经 Tabbar.widget / Tabbar.height 上被扩展（如月华美化）换图标、重排、加屋檐的那一层。
--- 只有桌面底栏用 Tabbar.widget（扩展的改写入口）；其余页内页签（侧栏、列表分页、字体页等）一律用它，
--- 图标与文字才不会被桌面皮肤覆盖。
---@param opts table 同 Tabbar.widget
---@return table
function Tabbar.plain(opts)
    return build(opts, opts.height or plainHeight())
end

--- 与 Tabbar.plain 配套的高度。
---@return number 物理像素
function Tabbar.plainHeight()
    return plainHeight()
end

return Tabbar
