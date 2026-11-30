--[[--
图书馆列表视图的书行，以及作者 / 系列 / 分类页签的封面堆。

  +------------------------------------------------------+
  | +----+ 书名                                          |
  | |封面| 作者                            [已下载]  ⋮   |
  | |    | 系列                                          |
  | +----+ [██████████··············]  42%              |
  +------------------------------------------------------+

书行整行点开书（打开中的状态条盖在封面上），⋮ 进详情；进度条拉到右侧列为止，
已读显示「已读完」、没读显示「未读」，都不画条。
分组两种：合集文件夹（顶上两层纸边；有书封时合集封面铺满整面，册数叠在右上角、组名叠在底部；没有时组名居中换行），或名称行（名称 + 「N 本书」）。

@module koplugin.book.desktop.pages.library.rows
--]]

require("l10n").apply()

local Blitbuffer = require("ffi/blitbuffer")
local CenterContainer = require("ui/widget/container/centercontainer")
local Geom = require("ui/geometry")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local LeftContainer = require("ui/widget/container/leftcontainer")
local LineWidget = require("ui/widget/linewidget")
local OverlapGroup = require("ui/widget/overlapgroup")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local Book = require("ui.widgets.book")
local Theme = require("ui.themes")
local Box = require("ui.themes.widgets.box")
local Icon = require("ui.themes.widgets.icon")
local Progress = require("ui.themes.widgets.progress")
local Row = require("ui.themes.widgets.row")
local Tap = require("ui.themes.widgets.tap")
local Text = require("ui.themes.widgets.text")
local _ = require("gettext")
local T = require("ffi/util").template

local Rows = {}

--- 书行底部：进度条 + 百分比，已读 / 未读只给文字。
---@param book Book
---@param w number
---@param t table 主题
---@return table
local function progressLine(book, w, t)
    local muted = { color = t.color.muted }
    if Book.isRead(book) then return Text.line("caption", _("已读完"), muted) end
    local pct = Book.pct(book)
    if pct <= 0 then return Text.line("caption", _("未读"), muted) end
    local label = Text.line("caption", string.format("%.0f%%", pct), muted)
    local gap = Theme.px(t.space.sm)
    return HorizontalGroup:new{
        align = "center",
        Progress:new{ width = math.max(1, w - gap - label:getSize().w), percent = pct },
        HorizontalSpan:new{ width = gap },
        label,
    }
end

--- 书行。
---@param ctx table 构建上下文（plugin / source / desktop）
---@param book Book
---@param w number 行宽
---@param h number 行高（含分隔线）
---@param on_open fun(book: Book, cover: table, cw: number, ch: number)
---@param on_more (fun(dimen: table))|nil 「更多」动作；nil 不画按钮
---@return table
function Rows.book(ctx, book, w, h, on_open, on_more)
    local t = Theme.current()
    local pad, gap = Theme.px(t.space.md), Theme.px(t.space.md)
    local rule = Theme.px(t.row.divider)
    local inner_h = h - rule
    local ch = inner_h - Theme.px(t.space.sm) * 2
    local cw = math.floor(ch * 2 / 3)
    -- 打开中的状态条要追加到封面子件里，Book.cover 无角标时只返回 Box，统一包一层。
    local cover = OverlapGroup:new{
        dimen = Geom:new{ w = cw, h = ch },
        (Book.cover(ctx.plugin, ctx.source, book, cw, ch, { source_tag = true, show_parent = ctx.desktop })),
    }

    local more
    if on_more then
        local more_w = Theme.px(t.control.height)
        more = Book.tappable(more_w, inner_h, on_more)
        more[1] = CenterContainer:new{
            dimen = Geom:new{ w = more_w, h = inner_h },
            Icon.widget{ name = "more_vert", size = t.control.icon, color = Theme.color(t.color.accent) },
        }
    end
    local side = HorizontalGroup:new{ align = "center" }
    -- 已缓存优先：同时成立时打开实际走本地缓存，标「已下载」会误导（05 A5）。
    if book.cache_mark then
        side[1] = Box:new{
            style = { border = 1, border_color = t.color.ink },
            padding = Theme.px(t.space.xs),
            Text.line("caption", _("已缓存")),
        }
    elseif book.downloaded then
        side[1] = Box:new{
            style = { border = 1, border_color = t.color.ink },
            padding = Theme.px(t.space.xs),
            Text.line("caption", _("已下载")),
        }
    end
    if more then side[#side + 1] = more end
    local side_w = 0
    for _idx, child in ipairs(side) do side_w = side_w + child:getSize().w end

    local mid_w = math.max(1, w - pad * 2 - cw - gap * 2 - side_w)
    local meta = VerticalGroup:new{
        align = "left",
        Text.line("body", Book.title(book), { width = mid_w, bold = true, color = t.color.accent }),
    }
    local author = Book.author(book)
    meta[2] = Text.line("caption", author ~= "" and author or _("未知作者"), { width = mid_w, color = t.color.muted })
    if book.series and book.series ~= "" then
        meta[3] = Text.line("caption", book.series, { width = mid_w, color = t.color.muted })
    end
    local bottom = progressLine(book, mid_w, t)
    local mid_h = math.max(ch, meta:getSize().h + bottom:getSize().h)
    -- Text.line 的 width 只是上限，不固定宽度时右侧列会随书名长短漂移。
    local mid = LeftContainer:new{
        dimen = Geom:new{ w = mid_w, h = mid_h },
        VerticalGroup:new{
            align = "left",
            meta,
            VerticalSpan:new{ width = mid_h - meta:getSize().h - bottom:getSize().h },
            bottom,
        },
    }

    local row = VerticalGroup:new{
        align = "left",
        HorizontalGroup:new{
            align = "center",
            HorizontalSpan:new{ width = pad },
            cover,
            HorizontalSpan:new{ width = gap },
            mid,
            HorizontalSpan:new{ width = gap },
            side,
            HorizontalSpan:new{ width = pad },
        },
        LineWidget:new{
            background = Blitbuffer.Color8(t.color.rule),
            dimen = Geom:new{ w = w, h = rule },
        },
    }
    return Tap.wrap(Box:new{ style = {}, width = w, height = h, row }, function()
        on_open(book, cover, cw, ch)
    end)
end

-- 文件夹灰底。主题没有这块灰：paper 的 track 可用，bold 的 track 是白的，跟页底分不开。
local FOLDER_BODY = 0xCC

--- 合集封面铺满给出的整面：一本就拉满；多本按块拼满，不留灰边，也不按 2:3 缩小。
---@param ctx table|nil
---@param books table[]
---@param w number
---@param h number
---@return table
local function collectionCover(ctx, books, w, h)
    local function coverAt(book, cw, ch)
        -- 只取封面控件。Book.cover 还返回宽高，放在表末尾会变成多余的子件。
        local widget = Book.cover(ctx and ctx.plugin, ctx and ctx.source, book, cw, ch, {
            shadow = false,
            show_parent = ctx and ctx.desktop,
        })
        return widget
    end
    local n = math.min(3, #books)
    local seam = n > 1 and math.max(1, Theme.px(1)) or 0
    if n == 1 or w <= seam + 1 or h <= seam + 1 then
        return coverAt(books[1], w, h)
    end
    if n == 2 then
        local right = math.max(1, math.floor((w - seam) / 2))
        local left = math.max(1, w - seam - right)
        return HorizontalGroup:new{
            coverAt(books[1], left, h),
            HorizontalSpan:new{ width = seam },
            coverAt(books[2], right, h),
        }
    end
    local right_w = math.max(1, math.floor((w - seam) * 0.38))
    local left_w = math.max(1, w - seam - right_w)
    local top_h = math.max(1, math.floor((h - seam) / 2))
    local bot_h = math.max(1, h - seam - top_h)
    return HorizontalGroup:new{
        coverAt(books[1], left_w, h),
        HorizontalSpan:new{ width = seam },
        VerticalGroup:new{
            coverAt(books[2], right_w, top_h),
            VerticalSpan:new{ width = seam },
            coverAt(books[3], right_w, bot_h),
        },
    }
end

--- 合集文件夹。顶上两层纸边。封面开关打开且该组有书时，合集封面铺满整面，
--- 册数叠在右上角，组名叠在底部。否则灰底正中是可换行的组名，册数仍在右上角。整卡点按进组。
---@param ctx table|nil plugin / source / desktop
---@param books table[]|nil
---@param name string
---@param count number
---@param slot_w number
---@param cw number
---@param ch number
---@param on_tap fun()
---@return table
function Rows.folder(ctx, books, name, count, slot_w, cw, ch, on_tap)
    local t = Theme.current()
    local pad = Theme.px(t.space.sm)
    local border = math.max(1, Theme.px(1))
    local sheet_h = Theme.px(3)
    local sheets = 2
    local min_card = Theme.px(48)
    if ch < min_card + sheets * sheet_h then
        sheet_h = math.max(0, math.floor((ch - min_card) / sheets))
        if sheet_h < 1 then sheets = 0 end
    end
    local card_h = math.max(1, ch - sheets * sheet_h)
    local frame = {
        bg = t.color.page, border = 1, border_color = t.color.ink,
        radius = 0, shadow = 0, shadow_color = 0,
    }
    local col = VerticalGroup:new{ align = "center" }
    for i = 1, sheets do
        local shrink = (sheets - i + 1) * Theme.px(4)
        col[#col + 1] = CenterContainer:new{
            dimen = Geom:new{ w = cw, h = sheet_h },
            Box:new{
                style = frame,
                width = math.max(1, cw - shrink),
                height = sheet_h,
            },
        }
    end
    local inner_w = math.max(1, cw - border * 2)
    local inner_h = math.max(1, card_h - border * 2)
    local count_line = Text.line("caption", tostring(count), { color = t.color.ink })
    local cs = count_line:getSize()
    local side = math.max(cs.w, cs.h) + Theme.px(4)
    local badge = Box:new{
        style = {
            bg = t.color.page, radius = 999, border = 1, shadow = 0,
            border_color = t.color.ink, shadow_color = 0,
        },
        width = side,
        height = side,
        padding = 0,
        count_line,
    }
    local shown = type(books) == "table" and math.min(3, #books) or 0
    local page_style = {
        bg = t.color.page, border = 0, border_color = 0, radius = 0, shadow = 0, shadow_color = 0,
    }
    local face
    if shown > 0 then
        local title_w = math.max(1, inner_w - pad * 2)
        local title = Text.box("body", name, title_w, {
            bold = true, align = "center", max_lines = 2, bg = t.color.page,
        })
        local title_h = math.max(1, math.min(math.floor(inner_h * 0.4), title:getSize().h + pad))
        local band = Box:new{
            style = page_style,
            width = inner_w,
            height = title_h,
            padding = 0,
            CenterContainer:new{
                dimen = Geom:new{ w = inner_w, h = title_h },
                title,
            },
        }
        band.overlap_offset = { 0, inner_h - title_h }
        badge.overlap_offset = { math.max(0, inner_w - side - pad), pad }
        face = OverlapGroup:new{
            dimen = Geom:new{ w = inner_w, h = inner_h },
            allow_mirroring = false,
            collectionCover(ctx, books, inner_w, inner_h),
            band,
            badge,
        }
    else
        local icon = Icon.widget{ name = "folder", size = 18, color = Theme.color(t.color.ink) }
        local icon_w = icon and icon:getSize().w or 0
        local icon_h = icon and icon:getSize().h or 0
        local rule = math.max(1, Theme.px(t.row.divider))
        local header_h = math.max(icon_h, side) + pad
        if header_h + rule >= inner_h then header_h = math.max(1, math.floor(inner_h * 0.35)) end
        local body_h = math.max(1, inner_h - header_h - rule)
        local header = Box:new{
            style = page_style,
            width = inner_w,
            height = header_h,
            padding = 0,
            HorizontalGroup:new{
                align = "center",
                HorizontalSpan:new{ width = pad },
                icon or HorizontalSpan:new{ width = 0 },
                HorizontalSpan:new{ width = math.max(0, inner_w - pad * 2 - icon_w - side) },
                badge,
                HorizontalSpan:new{ width = pad },
            },
        }
        local body = Box:new{
            style = {
                bg = FOLDER_BODY, border = 0, border_color = 0, radius = 0, shadow = 0, shadow_color = 0,
            },
            width = inner_w,
            height = body_h,
            padding = 0,
            CenterContainer:new{
                dimen = Geom:new{ w = inner_w, h = body_h },
                Text.box("body", name, math.max(1, inner_w - pad * 2), {
                    bold = true, align = "center", max_lines = 4, bg = FOLDER_BODY,
                }),
            },
        }
        face = VerticalGroup:new{
            align = "left",
            header,
            LineWidget:new{
                background = Blitbuffer.Color8(t.color.ink),
                dimen = Geom:new{ w = inner_w, h = rule },
            },
            body,
        }
    end
    col[#col + 1] = Box:new{
        style = frame,
        width = cw,
        height = card_h,
        padding = 0,
        face,
    }
    return Tap.wrap(CenterContainer:new{
        dimen = Geom:new{ w = slot_w, h = ch },
        col,
    }, on_tap)
end

--- 分组名称行高（含分隔线）。
---@return number
function Rows.groupHeight()
    return Row.height(false) + Theme.px(Theme.current().row.divider)
end

--- 分组名称行：名称 + 「N 本书」+ 箭头。
---@param name string
---@param count number
---@param w number
---@param on_tap fun()
---@return table
function Rows.group(name, count, w, on_tap)
    return Row.widget{
        width = w,
        title = name,
        status = T(_("%1 本书"), count),
        callback = on_tap,
    }
end

return Rows
