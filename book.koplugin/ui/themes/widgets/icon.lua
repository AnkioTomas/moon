--[[--
主题图标：Material Symbols Outlined 字体图标（同名目录 icon/MaterialSymbolsOutlined-Regular.ttf）。

  widget（方盒居中）     label row              label column
  +----+                 +----------+           +----+
  | 🏠 |                 | 🏠 文案  |           | 🏠 |
  +----+                 +----------+           |文案|
                                                +----+

  Icon.widget{ name = "home", size = 24, color = c }   -- file = 图片路径时画图片代替字形（保比例缩进方盒）
  Icon.label{ name = "home", text = "首页", direction = "row"|"column",
              size = 24, color = c, text_color = c, face = "cfont", font_size = 14, gap = px, max_width = px,
              trailing = bool }  -- trailing：图标在文案后（下拉箭头）

name 写 Material Icons 原名：字体用 OpenType rlig 把 ASCII 合成字形，所以强制 use_xtext。
名字写错时显示英文字面，一眼可见。
size 是逻辑字号，经 Theme.fontSize（Font:getFace 自带 DPI）；占位方盒用 Theme.px(size) 与布局对齐。

@module koplugin.book.ui.themes.widgets.icon
--]]

local CenterContainer = require("ui/widget/container/centercontainer")
local Font = require("ui/font")
local FontList = require("fontlist")
local Geom = require("ui/geometry")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local TextWidget = require("ui/widget/textwidget")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local Theme = require("ui.themes")
local Text = require("ui.themes.widgets.text")

---@class BookThemeIcon
local Icon = {}

local FACE = "moon_icon"
local FONT_FILE = "MaterialSymbolsOutlined-Regular.ttf"

local _ensured = false
local _unavailable = false

--- 把图标字体登记进 FontList，并固定 moon_icon 字面（换 UI 字体不影响图标）。
local function ensureFont()
    if _ensured then return end
    local path = Theme.root() .. "ui/themes/widgets/icon/" .. FONT_FILE
    FontList:getFontList()
    local listed = false
    for _idx, p in ipairs(FontList.fontlist) do
        if p == path then listed = true break end
    end
    if not listed then table.insert(FontList.fontlist, 1, path) end
    Font.fontmap[FACE] = FONT_FILE
    _ensured = true
end

--- 图标字面。size 同 Font:getFace（未缩放的逻辑字号）；要和某段文字同高就传它 face 的 orig_size。
--- 调用方自建 TextWidget（text = 图标名，use_xtext = true）时用，便于缓存控件。
---@param size number
---@return table
function Icon.face(size)
    ensureFont()
    if not _unavailable then
        local face = Font:getFace(FACE, size)
        if face then return face end
        _unavailable = true
    end
    return Font:getFace("cfont", size)
end

---@param opts { name: string, size: number, color: table|nil, box: boolean|nil }
---@return table|nil
function Icon.widget(opts)
    opts = opts or {}
    if opts.file then
        local box = Theme.px(opts.size)
        return CenterContainer:new{
            dimen = Geom:new{ w = box, h = box },
            require("ui/widget/imagewidget"):new{
                file = opts.file, width = box, height = box, scale_factor = 0, alpha = true,
                original_in_nightmode = true,
            },
        }
    end
    if type(opts.name) ~= "string" or opts.name == "" then return nil end
    local face = Icon.face(Theme.fontSize(opts.size))
    local glyph = Text.tint(TextWidget:new{
        text = _unavailable and "?" or opts.name,
        face = face,
        fgcolor = opts.color or Theme.color(Theme.current().color.accent),
        use_xtext = true,
    })
    if opts.box == false then return glyph end
    local box = Theme.px(opts.size)
    return CenterContainer:new{
        dimen = Geom:new{ w = box, h = box },
        glyph,
    }
end

---@param opts table 见模块头
---@return table 横排 / 竖排组；group.text_widget 是文字控件（原地更新用，别按下标掏）
function Icon.label(opts)
    local color = opts.color or Theme.color(Theme.current().color.accent)
    local column = opts.direction == "column"
    local group = (column and VerticalGroup or HorizontalGroup):new{ align = "center" }
    local icon = Icon.widget{ name = opts.name, file = opts.file, size = opts.size, color = color }
    local text = Text.tint(TextWidget:new{
        text = opts.text,
        face = Theme.face(opts.face or "xx_smallinfofont", opts.font_size or 12),
        fgcolor = opts.text_color or color,
        max_width = opts.max_width,
    })
    if not column then Text.optical(text) end
    group[1] = opts.trailing and text or icon
    group[2] = (column and VerticalSpan or HorizontalSpan):new{ width = opts.gap or Theme.px(4) }
    group[3] = opts.trailing and icon or text
    -- 具名引用：调用方要原地更新文字（点赞数之类）时用，trailing / 布局一变下标就错。
    ---@diagnostic disable-next-line: inject-field
    group.text_widget = text
    return group
end

return Icon
