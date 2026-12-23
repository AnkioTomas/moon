--[[--
年度回顾全屏故事流（Stories 风格）：顶部进度条 + 7 章画布 + Logo + 年度热力图 + 海报截图分享。
彩色屏每章一套深/暖色氛围底；黑白墨水屏不铺底色：纯白底（夜间纯黑底）+ 黑色排版 + 细边框/分割线分层，
卡片、徽标、按钮都不填灰底，避免灰底抖动与残影。

@module koplugin.book.features.rewind.ui
--]]

require("l10n").apply()

local Blitbuffer = require("ffi/blitbuffer")
local BottomContainer = require("ui/widget/container/bottomcontainer")
local CenterContainer = require("ui/widget/container/centercontainer")
local GestureRange = require("ui/gesturerange")
local Geom = require("ui/geometry")
local Guard = require("ui.guard")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local LeftContainer = require("ui/widget/container/leftcontainer")
local OverlapGroup = require("ui/widget/overlapgroup")
local RightContainer = require("ui/widget/container/rightcontainer")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local Widget = require("ui/widget/widget")
local Theme = require("ui.themes")
local Box = require("ui.themes.widgets.box")
local Icon = require("ui.themes.widgets.icon")
local Image = require("ui.themes.widgets.image")
local Modal = require("ui.themes.widgets.modal")
local Tap = require("ui.themes.widgets.tap")
local Text = require("ui.themes.widgets.text")
local Book = require("ui.widgets.book")
local Catalog = require("book.catalog")
local Paths = require("utils.paths")
local spread = require("utils.spread")
local Cards = require("features.rewind.cards")
local Stats = require("features.rewind.stats")
local _ = require("gettext")
local T = require("ffi/util").template

local WEEKDAY_NAMES = {
    [0] = _("周日"), [1] = _("周一"), [2] = _("周二"), [3] = _("周三"),
    [4] = _("周四"), [5] = _("周五"), [6] = _("周六"),
}

--- 彩色屏每章故事的独立视觉氛围（高质感深/暖色系）。黑白墨水屏见下方 PLAIN_*。
local PALETTES = {
    overview = {
        color = { bg = 0x101B2E, ink = 0xFFFFFF, sub = 0x9FB2CC, accent = 0xF5B942, card = 0x1A2942, track = 0x263A59 },
    },
    moments = {
        color = { bg = 0x1B1628, ink = 0xFAF7FF, sub = 0xB4A9CC, accent = 0xE8B468, card = 0x28213A, track = 0x3A3152 },
    },
    books = {
        color = { bg = 0x231815, ink = 0xFFF8F0, sub = 0xC8B5A6, accent = 0xE89B5B, card = 0x33241F, track = 0x4A362F },
    },
    finished = {
        color = { bg = 0xF6F2EA, ink = 0x1A1816, sub = 0x6E675F, accent = 0xC84B31, card = 0xEDE6DA, track = 0xD5CBBC },
    },
    heatmap = {
        color = { bg = 0x12191E, ink = 0xF2F7F5, sub = 0x8FA3AD, accent = 0x3ECF8E, card = 0x1B252C, track = 0x26333C },
    },
    rhythm = {
        color = { bg = 0x131D36, ink = 0xFFFFFF, sub = 0x99A9CC, accent = 0x64B5F6, card = 0x1D2B4D, track = 0x2B3D66 },
    },
    author = {
        color = { bg = 0x102420, ink = 0xF5FBF8, sub = 0x9BB8B0, accent = 0x5ED3A6, card = 0x1A3630, track = 0x284C44 },
    },
    -- ticket：票根卡（暖纸底）内部的文字颜色，与外层画布的 ink/sub/accent 不同色域。
    summary = {
        color = { bg = 0x111318, ink = 0xFFFFFF, sub = 0x9AA1B0, accent = 0xF5B942, card = 0xFAF7F0, track = 0x262B36,
            ticket = { ink = 0x1A1816, sub = 0x6E675F, acc = 0xC84B31, rule = 0xDDD4C6 } },
    },
}

--- 黑白墨水屏「无底色」配色：plain 标记卡片 / 徽标 / 按钮不填底，只描 line 细边框。
--- 白天纯白底黑字，月读桌面夜间（屏幕不整屏反色）纯黑底白字；次要文字用深灰保证对比。
local PLAIN_DAY = {
    plain = true,
    bg = 0xFF, ink = 0x00, sub = 0x44, accent = 0x00, card = 0xFF, track = 0x99, line = 0x00,
    ticket = { ink = 0x00, sub = 0x44, acc = 0x00, rule = 0x66 },
}
local PLAIN_NIGHT = {
    plain = true,
    bg = 0x00, ink = 0xFF, sub = 0xBB, accent = 0xFF, card = 0x00, track = 0x66, line = 0xFF,
    ticket = { ink = 0xFF, sub = 0xBB, acc = 0xFF, rule = 0x99 },
}

--- 月读桌面夜间：桌面内屏幕不反色，界面要自己画夜间色。
---@return boolean
local function desktopNight()
    local ok, night = pcall(require, "utils.night")
    return ok and type(night) == "table" and type(night.on) == "function" and night.on() == true
end

local RewindUI = Modal:extend{
    name = "book_rewind",
    covers_fullscreen = true,
    dismissable = true,
    swipe_dismiss = "off",
    year = nil,
    index = 1,
    payload = nil,
    ai_kw = nil,
}

---@param id string|nil
---@return table
local function paletteFor(id)
    if not Theme.colorful() then
        return desktopNight() and PLAIN_NIGHT or PLAIN_DAY
    end
    local entry = PALETTES[id or "overview"] or PALETTES.overview
    return entry.color
end

--- 卡片 / 徽标 / 热力图容器的表面：彩色填 card 实底；黑白无底色，只描一圈细边框。
---@param pal table
---@param radius number
---@return table
local function cardStyle(pal, radius)
    if pal.plain then
        return { border = 1, border_color = pal.line, radius = radius }
    end
    return { bg = pal.card, radius = radius }
end

---@param size number 物理像素
---@return table
local function moonLogo(size)
    return Image.widget{
        src = "logo.png",
        width = size,
        height = size,
        style = {},
        alpha = true,
    }
end

--- 顶部 Stories 分段进度条。
---@param current integer
---@param total integer
---@param width number
---@param pal table
---@return table
local function storyBar(current, total, width, pal)
    local n = math.max(1, total)
    local gap = Theme.px(5)
    local gaps = math.max(0, n - 1)
    local seg_w = math.max(4, math.floor((width - gap * gaps) / n))
    local slack = math.max(0, width - seg_w * n - gap * gaps)
    local h = math.max(3, Theme.px(3))
    local row = HorizontalGroup:new{ align = "center" }
    for i = 1, n do
        if i > 1 then
            row[#row + 1] = HorizontalSpan:new{ width = gap + spread(i - 1, gaps, slack) }
        end
        row[#row + 1] = Box:new{
            style = { bg = i <= current and pal.ink or pal.track, radius = 2 },
            width = seg_w,
            height = h,
        }
    end
    return row
end

--- 胶囊按钮。
---@param label string
---@param opts table { bg, color, border?, icon?, callback }
---@return table
local function pill(label, opts)
    local pad_x = Theme.px(opts.pad_x or 14)
    local pad_y = Theme.px(opts.pad_y or 7)
    local inner = HorizontalGroup:new{ align = "center" }
    if opts.icon then
        inner[#inner + 1] = Icon.widget{ name = opts.icon, size = 16, color = Theme.color(opts.color) }
        inner[#inner + 1] = HorizontalSpan:new{ width = Theme.px(6) }
    end
    inner[#inner + 1] = Text.line(opts.role or "caption", label, {
        color = opts.color, bold = opts.bold ~= false,
    })
    local sz = inner:getSize()
    local box = Box:new{
        style = {
            bg = opts.bg,
            border = opts.border and 1 or 0,
            border_color = opts.border or opts.bg,
            radius = math.floor((sz.h + pad_y * 2) / 2),
        },
        width = sz.w + pad_x * 2,
        height = sz.h + pad_y * 2,
        inner,
    }
    return Tap.wrap(box, opts.callback)
end

--- 故事画布原生竖条图（峰值高亮 accent）。
---@param points { label: string, value: number }[]
---@param width number
---@param height number
---@param pal table
---@return table
local function storyBars(points, width, height, pal)
    local n = #points
    if n == 0 then return VerticalSpan:new{ width = 1 } end
    local peak = 1
    for _i, p in ipairs(points) do
        if (p.value or 0) > peak then peak = p.value end
    end
    local label_h = Theme.px(18)
    local bar_h = math.max(Theme.px(32), height - label_h - Theme.px(4))
    local gap = Theme.px(n > 8 and 5 or 10)
    local gaps = math.max(0, n - 1)
    local col_w = math.max(4, math.floor((width - gap * gaps) / n))
    local slack = math.max(0, width - col_w * n - gap * gaps)
    local row = HorizontalGroup:new{ align = "bottom" }
    for i, p in ipairs(points) do
        if i > 1 then
            row[#row + 1] = HorizontalSpan:new{ width = gap + spread(i - 1, gaps, slack) }
        end
        local v = p.value or 0
        local is_peak = v > 0 and v >= peak
        local bh = v > 0 and math.max(Theme.px(4), math.floor(bar_h * v / peak + 0.5)) or Theme.px(3)
        local bar = Box:new{
            style = { bg = is_peak and pal.accent or (v > 0 and pal.sub or pal.track), radius = 3 },
            width = col_w,
            height = bh,
        }
        local lbl = Text.line("caption", p.label, {
            width = col_w,
            color = is_peak and pal.accent or pal.sub,
            bold = is_peak,
        })
        row[#row + 1] = VerticalGroup:new{
            align = "center",
            BottomContainer:new{ dimen = Geom:new{ w = col_w, h = bar_h }, bar },
            VerticalSpan:new{ width = Theme.px(4) },
            CenterContainer:new{ dimen = Geom:new{ w = col_w, h = label_h }, lbl },
        }
    end
    return row
end

--- 故事风等宽数字块行。
---@param items { value: string, label: string }[]
---@param width number
---@param pal table
---@return table
local function statStrip(items, width, pal)
    local n = #items
    local gap = Theme.px(10)
    local gaps = math.max(0, n - 1)
    local cw = math.max(1, math.floor((width - gap * gaps) / n))
    local slack = math.max(0, width - cw * n - gap * gaps)
    local pad = Theme.px(10)
    local inner_w = math.max(1, cw - pad * 2)
    local row = HorizontalGroup:new{ align = "center" }
    for i, item in ipairs(items) do
        if i > 1 then
            row[#row + 1] = HorizontalSpan:new{ width = gap + spread(i - 1, gaps, slack) }
        end
        row[#row + 1] = Box:new{
            style = cardStyle(pal, 10),
            width = cw,
            padding = pad,
            VerticalGroup:new{
                align = "center",
                Text.line("title", item.value, { width = inner_w, color = pal.ink, bold = true }),
                VerticalSpan:new{ width = Theme.px(3) },
                Text.line("caption", item.label, { width = inner_w, color = pal.sub }),
            },
        }
    end
    return row
end

---@param width number
---@param ratio number
---@param pal table
---@return table
local function hBar(width, ratio, pal)
    local h = math.max(4, Theme.px(6))
    local r = math.floor(h / 2)
    local fw = math.max(h, math.floor(width * math.max(0, math.min(1, ratio)) + 0.5))
    return OverlapGroup:new{
        dimen = Geom:new{ w = width, h = h },
        Box:new{ style = { bg = pal.track, radius = r }, width = width, height = h },
        Box:new{ style = { bg = pal.accent, radius = r }, width = fw, height = h },
    }
end

---@param bb table
---@param x number
---@param y number
---@param w number
---@param h number
---@param col any
---@param rad number|nil
local function fillRect(bb, x, y, w, h, col, rad)
    rad = rad or 0
    if Blitbuffer.isColor8(col) then
        if rad > 0 then bb:paintRoundedRect(x, y, w, h, col, rad)
        else bb:paintRect(x, y, w, h, col) end
    else
        if rad > 0 then bb:paintRoundedRectRGB32(x, y, w, h, col, rad)
        else bb:paintRectRGB32(x, y, w, h, col) end
    end
end

---@param bb table
---@param x number
---@param y number
---@param w number
---@param h number
---@param bw number
---@param col any
---@param rad number|nil
local function strokeRect(bb, x, y, w, h, bw, col, rad)
    rad = rad or 0
    if Blitbuffer.isColor8(col) then
        bb:paintBorder(x, y, w, h, bw, col, rad)
    else
        bb:paintBorderRGB32(x, y, w, h, bw, col, rad)
    end
end

--- 全年 53 周 × 7 天阅读热力图（自绘格子，零 365 控件开销）。
---@param daily table[]|nil
---@param year integer
---@param width number
---@return table widget
local function yearHeatmap(daily, year, width)
    local by_ymd, vals = {}, {}
    for _i, row in ipairs(daily or {}) do
        local s = tonumber(row.seconds) or 0
        if s > 0 and type(row.ymd) == "string" then
            by_ymd[row.ymd] = (by_ymd[row.ymd] or 0) + s
            vals[#vals + 1] = by_ymd[row.ymd]
        end
    end
    table.sort(vals)
    local function cut(q) return vals[math.max(1, math.ceil(#vals * q))] or 0 end
    local q1, q2, q3 = cut(0.25), cut(0.5), cut(0.75)

    local jan1 = os.time{ year = year, month = 1, day = 1, hour = 12 }
    local dec31 = os.time{ year = year, month = 12, day = 31, hour = 12 }
    local start_w = (tonumber(os.date("%w", jan1)) + 6) % 7 -- 0=周一 .. 6=周日
    local total_days = math.floor((dec31 - jan1) / 86400) + 1
    local cols = math.ceil((start_w + total_days) / 7)
    local gap = math.max(1, Theme.px(2))
    local cell = math.max(3, math.floor((width - gap * (cols - 1)) / cols))
    local grid_w = cols * cell + (cols - 1) * gap
    local grid_h = 7 * cell + 6 * gap

    -- 黑白屏白底：没读的日子留白描细框，读得越多越黑；夜间反过来。
    local plain = not Theme.colorful()
    local night = plain and desktopNight()
    local levels = not plain and { 0x1F2C35, 0x1B5E4B, 0x248A69, 0x32B683, 0x5CE6A9 }
        or night and { 0x00, 0x55, 0x88, 0xBB, 0xFF }
        or { 0xFF, 0xAA, 0x77, 0x44, 0x00 }
    local colors = {}
    for i = 1, 5 do colors[i] = Theme.color(levels[i]) end
    local empty_line = plain and Theme.color(night and 0x66 or 0x99) or nil

    local cells = {}
    for d = 0, total_days - 1 do
        local idx = start_w + d
        local c = math.floor(idx / 7)
        local r = idx % 7
        local ymd = os.date("%Y-%m-%d", jan1 + d * 86400)
        local s = by_ymd[ymd] or 0
        local lv = 1
        if s > 0 then
            lv = s <= q1 and 2 or (s <= q2 and 3 or (s <= q3 and 4 or 5))
        end
        cells[#cells + 1] = { c, r, lv }
    end

    local HM = Widget:extend{}
    function HM:getSize()
        return Geom:new{ w = grid_w, h = grid_h }
    end
    function HM:paintTo(bb, x, y)
        local rad = cell >= 6 and 2 or 0
        for _i, pt in ipairs(cells) do
            local cx, cy = x + pt[1] * (cell + gap), y + pt[2] * (cell + gap)
            fillRect(bb, cx, cy, cell, cell, colors[pt[3]], rad)
            if empty_line and pt[3] == 1 then
                strokeRect(bb, cx, cy, cell, cell, 1, empty_line, rad)
            end
        end
    end
    return HM:new{}
end


--- 全屏故事背景装饰层：纯底色 + 克制的几何光晕/圆环/画廊细框，打破纯色 PPT 感。
---@param w number
---@param h number
---@param card_id string|nil
---@param pal table
---@return table widget
local function storyBackdrop(w, h, card_id, pal)
    local bg = Theme.color(pal.bg)
    local soft = Theme.color(pal.card)
    local line = Theme.color(pal.track)
    local BG = Widget:extend{}
    function BG:getSize() return Geom:new{ w = w, h = h } end
    function BG:paintTo(bb, x, y)
        fillRect(bb, x, y, w, h, bg, 0)
        -- 黑白屏不画光晕圆 / 装饰圆环 / 画廊细框，保持干净留白。
        if pal.plain then
            return
        elseif card_id == "overview" then
            local r = math.floor(w * 0.42)
            fillRect(bb, x + w - r, y - math.floor(r * 0.35), r * 2, r * 2, soft, r)
            strokeRect(bb, x + w - r - Theme.px(18), y - math.floor(r * 0.35) - Theme.px(18),
                (r + Theme.px(18)) * 2, (r + Theme.px(18)) * 2, 1, line, r + Theme.px(18))
        elseif card_id == "books" then
            local r1 = math.floor(w * 0.36)
            local r2 = math.floor(w * 0.48)
            local cy = y + math.floor(h * 0.34)
            strokeRect(bb, x + math.floor(w / 2) - r1, cy - r1, r1 * 2, r1 * 2, 1, line, r1)
            strokeRect(bb, x + math.floor(w / 2) - r2, cy - r2, r2 * 2, r2 * 2, 1, line, r2)
        elseif card_id == "finished" then
            local m = Theme.px(12)
            strokeRect(bb, x + m, y + m, w - m * 2, h - m * 2, 1, line, 0)
        elseif card_id == "moments" or card_id == "rhythm" or card_id == "author" then
            local r = math.floor(w * 0.38)
            fillRect(bb, x - math.floor(r * 0.8), y + h - math.floor(r * 1.1), r * 2, r * 2, soft, r)
            strokeRect(bb, x + w - math.floor(r * 0.9), y - math.floor(r * 0.7), r * 2, r * 2, 1, line, r)
        elseif card_id == "heatmap" then
            local m = Theme.px(14)
            strokeRect(bb, x + m, y + m, w - m * 2, h - m * 2, 1, line, Theme.px(12))
        end
    end
    return BG:new{}
end

--- 典藏票根虚线撕裂线（带左右半圆缺口切入票根边缘）。
---@param ticket_w number 票根总宽
---@param bg_color any 外部背景色（用于画左右半圆缺口）
---@param dash_color any 虚线颜色
---@param notch_line any|nil 票根边框色；给了就沿半圆缺口内侧描一圈（黑白屏票根与底色同色，
---  缺口圆盖掉两侧边框后只剩两段断口，描边后缺口才连得上边框）
---@param notch_bw number|nil 缺口描边宽度（物理像素，与票根边框一致）
---@return table widget
local function ticketTearLine(ticket_w, bg_color, dash_color, notch_line, notch_bw)
    local r = Theme.px(9)
    local h = r * 2
    local bg = Theme.color(bg_color)
    local dc = Theme.color(dash_color)
    local nl = notch_line and Theme.color(notch_line) or nil
    local nbw = math.max(1, notch_bw or 1)
    local W = Widget:extend{}
    function W:getSize() return Geom:new{ w = ticket_w, h = h } end
    function W:paintTo(bb, x, y)
        local cy = y + r
        local dash, gap = Theme.px(7), Theme.px(5)
        local cur = x + r + Theme.px(6)
        local limit = x + ticket_w - r - Theme.px(6)
        while cur < limit do
            local dw = math.min(dash, limit - cur)
            fillRect(bb, cur, cy, dw, 1, dc, 0)
            cur = cur + dash + gap
        end
        fillRect(bb, x - r, y, r * 2, r * 2, bg, r)
        fillRect(bb, x + ticket_w - r, y, r * 2, r * 2, bg, r)
        if nl then
            -- 先整圆描边，再用底色抹掉票根外侧的半圈，只留下朝票根内部凹进去的半圆弧。
            strokeRect(bb, x - r, y, r * 2, r * 2, nbw, nl, r)
            fillRect(bb, x - r - nbw, y - nbw, r + nbw, r * 2 + nbw * 2, bg, 0)
            strokeRect(bb, x + ticket_w - r, y, r * 2, r * 2, nbw, nl, r)
            fillRect(bb, x + ticket_w, y - nbw, r + nbw, r * 2 + nbw * 2, bg, 0)
        end
    end
    return W:new{}
end

--- 票根底部极简装饰条形码（由年份与总时长确定性生成）。
---@param seed integer
---@param width number
---@param color any
---@return table widget
local function ticketBarcode(seed, width, color)
    local h = Theme.px(22)
    local col = Theme.color(color)
    local bars, x_off = {}, 0
    local v = math.abs(math.floor(seed or 2026)) + 17
    while x_off < width - 2 do
        v = (v * 1103515245 + 12345) % 2147483648
        local bw = (v % 3 == 0) and Theme.px(3) or Theme.px(1)
        local gap = ((math.floor(v / 7) % 3) + 1) * Theme.px(2)
        if x_off + bw > width then break end
        bars[#bars + 1] = { x_off, bw }
        x_off = x_off + bw + gap
    end
    local W = Widget:extend{}
    function W:getSize() return Geom:new{ w = width, h = h } end
    function W:paintTo(bb, x, y)
        for _i, b in ipairs(bars) do
            fillRect(bb, x + b[1], y, b[2], h, col, 0)
        end
    end
    return W:new{}
end

--- Story 1：开场总览（左对齐杂志封面风 + Logo + 具象换算 + 月度天际线）。
local function storyOverview(_self, d, cw, pal)
    local sec = d.total_seconds or 0
    local avg_min = (d.active_days or 0) > 0 and math.floor(sec / d.active_days / 60 + 0.5) or 0
    local movies = math.max(1, math.floor(sec / 7200 + 0.5))
    local sub_fact = avg_min > 0
        and T(_("相当于看完 %1 场电影 · 有读日均 %2 分钟"), movies, avg_min)
        or T(_("相当于看完 %1 场电影"), movies)

    local brand = HorizontalGroup:new{
        align = "center",
        moonLogo(Theme.px(28)),
        HorizontalSpan:new{ width = Theme.px(9) },
        Text.line("caption", T(_("月读 · %1 年度阅读报告"), d.year), {
            color = pal.accent, bold = true,
        }),
    }
    local rows = {
        align = "left",
        brand,
        VerticalSpan:new{ width = Theme.px(18) },
        Text.line("body", _("这一年，你在文字里度过了"), { width = cw, color = pal.sub }),
        VerticalSpan:new{ width = Theme.px(6) },
        Text.box("hero", d.total_text or "—", cw, {
            align = "left", color = pal.ink, transparent = true,
            face = Text.face("hero", 46),
        }),
        VerticalSpan:new{ width = Theme.px(8) },
        Text.line("caption", sub_fact, { width = cw, color = pal.sub }),
        VerticalSpan:new{ width = Theme.px(12) },
        Box:new{ style = { bg = pal.accent, radius = 2 }, width = Theme.px(52), height = math.max(2, Theme.px(3)) },
        VerticalSpan:new{ width = Theme.px(22) },
        statStrip({
            { value = T(_("%1 本"), d.book_count or 0), label = _("读过") },
            { value = T(_("%1 本"), #(d.finished or {})), label = _("读完") },
            { value = T(_("%1 天"), d.active_days or 0), label = _("阅读天数") },
        }, cw, pal),
    }

    if type(d.months) == "table" then
        local pts = {}
        for m = 1, 12 do pts[m] = { label = tostring(m), value = d.months[m] or 0 } end
        rows[#rows + 1] = VerticalSpan:new{ width = Theme.px(22) }
        rows[#rows + 1] = Text.line("caption",
            (d.best_month_seconds or 0) > 0
                and T(_("%1 月最沉浸 · 读了 %2"), d.best_month, d.best_month_text)
                or _("12 个月阅读足迹"),
            { width = cw, color = pal.sub })
        rows[#rows + 1] = VerticalSpan:new{ width = Theme.px(8) }
        rows[#rows + 1] = storyBars(pts, cw, Theme.px(98), pal)
    end

    if (d.total_pages or 0) > 0 then
        local pace = (d.pages_per_hour or 0) > 0
            and T(_("全年翻过约 %1 页 · 均速 %2 页/小时"), d.total_pages, d.pages_per_hour)
            or T(_("全年翻过约 %1 页"), d.total_pages)
        rows[#rows + 1] = VerticalSpan:new{ width = Theme.px(14) }
        rows[#rows + 1] = Text.line("caption", pace, { width = cw, color = pal.sub })
    end
    return VerticalGroup:new(rows)
end

--- 根据实际展示的瞬间数量生成标题，避免缺深夜等锚点时仍写死「三个瞬间」。
---@param count integer
---@return string
function RewindUI.momentsTitle(count)
    if count == 1 then return _("这一年的一个瞬间") end
    if count == 2 then return _("这一年的两个瞬间") end
    if count == 3 then return _("这一年的三个瞬间") end
    return _("这一年的瞬间")
end

--- Story 2：这一年的瞬间（序章第一本 / 最晚深夜 / 最忘我一天，标题随实际卡片数变化）。
local function storyMoments(self, d, cw, pal)
    local function momentCard(tag, headline, subline, book)
        local pad = Theme.px(14)
        local cov_w = Theme.px(48)
        local cov_h = math.floor(cov_w * 1.45)
        local text_w = math.max(1, cw - pad * 2 - (book and (cov_w + Theme.px(14)) or 0))
        local info = VerticalGroup:new{
            align = "left",
            Text.line("caption", tag, { width = text_w, color = pal.accent, bold = true }),
            VerticalSpan:new{ width = Theme.px(4) },
            Text.box("title", headline, text_w, {
                align = "left", color = pal.ink, transparent = true, max_lines = 2,
            }),
            VerticalSpan:new{ width = Theme.px(4) },
            Text.line("caption", subline, { width = text_w, color = pal.sub }),
        }
        local inner = info
        if book then
            inner = HorizontalGroup:new{
                align = "center",
                Book.cover(nil, nil, book, cov_w, cov_h, { badge = false, show_parent = self }),
                HorizontalSpan:new{ width = Theme.px(14) },
                info,
            }
        end
        return Box:new{ style = cardStyle(pal, 12), width = cw, padding = pad, inner }
    end

    local moments = {}
    if d.first_moment then
        moments[#moments + 1] = momentCard(
            T(_("序章 · %1"), d.first_moment.ymd),
            T(_("《%1》"), Stats.bookTitle(d.first_moment.book)),
            _("这一年翻开的第一本书"),
            d.first_moment.book
        )
    end
    if d.latest_night then
        moments[#moments + 1] = momentCard(
            T(_("深夜 · %1  %2"), d.latest_night.ymd, d.latest_night.time_text),
            T(_("《%1》"), Stats.bookTitle(d.latest_night.book)),
            _("这一年最晚还在翻书的时刻"),
            d.latest_night.book
        )
    end
    if d.best_day and (d.best_day_seconds or 0) > 0 then
        local btitle = d.best_day_book and T(_("《%1》"), Stats.bookTitle(d.best_day_book)) or (d.best_day_text or "—")
        local sub = d.best_day_book
            and T(_("这一天一共沉浸了 %1"), d.best_day_text or "—")
            or _("全年读得最忘我的一天")
        moments[#moments + 1] = momentCard(
            T(_("忘我 · %1"), d.best_day),
            btitle,
            sub,
            d.best_day_book
        )
    end

    local rows = {
        align = "left",
        Text.line("caption", _("记忆锚点"), { color = pal.accent, bold = true }),
        VerticalSpan:new{ width = Theme.px(6) },
        Text.box("hero", RewindUI.momentsTitle(#moments), cw, {
            align = "left", color = pal.ink, transparent = true,
            face = Text.face("hero", 32),
        }),
        VerticalSpan:new{ width = Theme.px(20) },
    }
    for i, card_widget in ipairs(moments) do
        if i > 1 then rows[#rows + 1] = VerticalSpan:new{ width = Theme.px(12) } end
        rows[#rows + 1] = card_widget
    end
    return VerticalGroup:new(rows)
end

--- Story 2：年度之书（深暖褐 + 巨幅主角封面 + 紧随其后书脊）。
local function storyBooks(self, d, cw, pal)
    local books = d.books or {}
    local top = books[1]
    local rows = {
        align = "center",
        Text.line("caption", _("今年陪你最久的一本书"), { color = pal.accent, bold = true }),
        VerticalSpan:new{ width = Theme.px(14) },
    }
    if top then
        local cov_w = Theme.px(116)
        local cov_h = math.floor(cov_w * 1.46)
        local share_pct = (d.total_seconds or 0) > 0
            and math.floor((top.seconds or 0) * 100 / d.total_seconds + 0.5) or 0
        local badge = share_pct >= 5
            and T(_("一共读了 %1 · 占全年 %2%"), Catalog.formatDuration(top.seconds or 0), share_pct)
            or T(_("一共读了 %1"), Catalog.formatDuration(top.seconds or 0))
        rows[#rows + 1] = Book.cover(nil, nil, top, cov_w, cov_h, { badge = false, show_parent = self })
        rows[#rows + 1] = VerticalSpan:new{ width = Theme.px(14) }
        rows[#rows + 1] = Text.box("hero", Stats.bookTitle(top), cw, {
            align = "center", color = pal.ink, transparent = true,
            face = Text.face("hero", 30), max_lines = 2,
        })
        if type(top.authors) == "string" and top.authors ~= "" then
            rows[#rows + 1] = VerticalSpan:new{ width = Theme.px(6) }
            rows[#rows + 1] = Text.line("body", top.authors, { width = cw, color = pal.sub })
        end
        rows[#rows + 1] = VerticalSpan:new{ width = Theme.px(12) }
        rows[#rows + 1] = Box:new{
            style = cardStyle(pal, 16),
            padding = Theme.px(8),
            HorizontalGroup:new{
                align = "center",
                HorizontalSpan:new{ width = Theme.px(8) },
                Text.line("body", badge, { color = pal.accent, bold = true }),
                HorizontalSpan:new{ width = Theme.px(8) },
            },
        }
    end

    if #books > 1 then
        rows[#rows + 1] = VerticalSpan:new{ width = Theme.px(18) }
        rows[#rows + 1] = Text.line("caption", _("紧随其后"), { color = pal.sub })
        rows[#rows + 1] = VerticalSpan:new{ width = Theme.px(8) }
        local n = math.min(4, #books - 1)
        local gap = Theme.px(10)
        local col_w = math.floor((cw - gap * (n - 1)) / n)
        local scw = math.min(col_w, Theme.px(60))
        local sch = math.floor(scw * 1.45)
        local shelf = HorizontalGroup:new{ align = "top" }
        for i = 2, n + 1 do
            local b = books[i]
            if i > 2 then shelf[#shelf + 1] = HorizontalSpan:new{ width = gap } end
            shelf[#shelf + 1] = VerticalGroup:new{
                align = "center",
                Book.cover(nil, nil, b, scw, sch, { badge = false, show_parent = self }),
                VerticalSpan:new{ width = Theme.px(4) },
                Text.line("caption", Stats.bookTitle(b), { width = col_w, color = pal.ink }),
                Text.line("caption", Catalog.formatDuration(b.seconds or 0), { width = col_w, color = pal.sub }),
            }
        end
        rows[#rows + 1] = shelf
    end
    return VerticalGroup:new(rows)
end

--- Story 3：完结画廊（美术馆暖纸 + 朱红主色 + 4×3 封面墙 + 首末里程碑）。
local function storyFinished(self, d, cw, pal)
    local finished = d.finished or {}
    local rows = {
        align = "center",
        Text.line("body", _("这一年，你合上了"), { color = pal.sub }),
        VerticalSpan:new{ width = Theme.px(6) },
        Text.box("hero", T(_("%1 本书的最后一页"), #finished), cw, {
            align = "center", color = pal.accent, transparent = true,
            face = Text.face("hero", 32),
        }),
        VerticalSpan:new{ width = Theme.px(20) },
    }
    local shown = math.min(#finished, 12)
    local cols = shown <= 3 and math.max(1, shown) or 4
    local gap = Theme.px(10)
    local cov_w = math.min(Theme.px(80), math.floor((cw - gap * (cols - 1)) / cols))
    local cov_h = math.floor(cov_w * 1.45)
    local wall = VerticalGroup:new{ align = "center" }
    for first = 1, shown, cols do
        local line = HorizontalGroup:new{ align = "top" }
        for i = first, math.min(first + cols - 1, shown) do
            if i > first then line[#line + 1] = HorizontalSpan:new{ width = gap } end
            line[#line + 1] = Book.cover(nil, nil, finished[i], cov_w, cov_h, {
                badge = false, show_parent = self,
            })
        end
        if first > 1 then wall[#wall + 1] = VerticalSpan:new{ width = gap } end
        wall[#wall + 1] = line
    end
    rows[#rows + 1] = wall

    if #finished > 0 then
        local f1, fn = finished[1], finished[#finished]
        local d1 = os.date("%m-%d", tonumber(f1.last_time) or 0)
        local dn = os.date("%m-%d", tonumber(fn.last_time) or 0)
        local note = #finished > 1
            and T(_("首本 %1《%2》 · 末本 %3《%4》"), d1, Stats.bookTitle(f1), dn, Stats.bookTitle(fn))
            or T(_("完成于 %1 ·《%2》"), d1, Stats.bookTitle(f1))
        rows[#rows + 1] = VerticalSpan:new{ width = Theme.px(16) }
        rows[#rows + 1] = Text.line("caption", note, { width = cw, color = pal.sub })
    end
    return VerticalGroup:new(rows)
end

--- Story 4：全年热力图足迹（翡翠暗炭 + 53 周贡献矩阵 + 3 项里程碑）。
local function storyHeatmap(_self, d, cw, pal)
    local active = d.active_days or 0
    local year_pct = math.min(100, math.floor(active * 100 / 365 + 0.5))
    local weekdays = type(d.weekdays) == "table" and d.weekdays or {}
    local weekend_sec = (weekdays[0] or 0) + (weekdays[6] or 0)
    local week_total = 0
    for w = 0, 6 do week_total = week_total + (weekdays[w] or 0) end
    local weekend_pct = week_total > 0 and math.floor(weekend_sec * 100 / week_total + 0.5) or 0

    local pad = Theme.px(14)
    local hm = yearHeatmap(d.daily, d.year, cw - pad * 2)
    local rows = {
        align = "center",
        Text.line("caption", _("这一年的每一天，都在留下印记"), { color = pal.accent, bold = true }),
        VerticalSpan:new{ width = Theme.px(10) },
        Text.box("hero", T(_("%1 天"), active), cw, {
            align = "center", color = pal.ink, transparent = true,
            face = Text.face("hero", 50),
        }),
        VerticalSpan:new{ width = Theme.px(6) },
        Text.line("body", T(_("占全年 %1% 的日子翻开过书"), year_pct), { width = cw, color = pal.sub }),
        VerticalSpan:new{ width = Theme.px(24) },
        Box:new{ style = cardStyle(pal, 12), width = cw, padding = pad, hm },
    }

    local kpis = {}
    if (d.streak or 0) >= 2 then
        kpis[#kpis + 1] = { value = T(_("%1 天"), d.streak), label = _("最长连续") }
    end
    if d.best_day and (d.best_day_seconds or 0) > 0 then
        kpis[#kpis + 1] = { value = d.best_day_text or "—", label = d.best_day }
    end
    if week_total > 0 then
        kpis[#kpis + 1] = { value = tostring(weekend_pct) .. "%", label = _("周末阅读") }
    end
    if #kpis > 0 then
        rows[#rows + 1] = VerticalSpan:new{ width = Theme.px(22) }
        rows[#rows + 1] = statStrip(kpis, cw, pal)
    end
    return VerticalGroup:new(rows)
end

--- Story 5：阅读节律（星夜靛蓝 + 6 时段柱状图，无逐小时数据时降级为 12 月柱状图 + 习惯指标）。
local function storyRhythm(_self, d, card, cw, pal)
    local pts, total = Stats.periodPoints(d.hours)
    local caption = _("你最偏爱的阅读时刻")
    local peak_val, pct = 0, 0
    if total > 0 then
        for _i, p in ipairs(pts) do
            if p.value > peak_val then peak_val = p.value end
        end
        pct = math.floor(peak_val * 100 / total + 0.5)
    else
        caption = _("你最投入的阅读月份")
        pts = {}
        local m_total = 0
        for m = 1, 12 do
            local sec = d.months and (d.months[m] or 0) or 0
            m_total = m_total + sec
            if sec > peak_val then peak_val = sec end
            pts[m] = { label = tostring(m), value = sec }
        end
        pct = m_total > 0 and math.floor(peak_val * 100 / m_total + 0.5) or 0
    end
    local rows = {
        align = "center",
        Text.line("caption", caption, { color = pal.accent, bold = true }),
        VerticalSpan:new{ width = Theme.px(12) },
        Text.box("hero", card.value or "—", cw, {
            align = "center", color = pal.ink, transparent = true,
            face = Text.face("hero", 52),
        }),
        VerticalSpan:new{ width = Theme.px(8) },
        Text.line("body",
            pct > 0 and T(_("累计 %1，占全年 %2%"), Catalog.formatDuration(peak_val), pct) or (card.body or ""),
            { width = cw, color = pal.sub }),
        VerticalSpan:new{ width = Theme.px(26) },
        storyBars(pts, cw, Theme.px(126), pal),
    }

    local kpis = {}
    if (d.longest_session_seconds or 0) >= 20 * 60 and d.longest_session_text then
        kpis[#kpis + 1] = { value = d.longest_session_text, label = _("最长单次") }
    end
    if d.best_weekday ~= nil and WEEKDAY_NAMES[d.best_weekday] then
        kpis[#kpis + 1] = { value = WEEKDAY_NAMES[d.best_weekday], label = _("最爱周几") }
    end
    if (d.pages_per_hour or 0) > 0 then
        kpis[#kpis + 1] = { value = T(_("%1 页/时"), d.pages_per_hour), label = _("阅读速度") }
    end
    if #kpis > 0 then
        rows[#rows + 1] = VerticalSpan:new{ width = Theme.px(24) }
        rows[#rows + 1] = statStrip(kpis, cw, pal)
    end
    return VerticalGroup:new(rows)
end

--- Story 6：偏爱的作者（深林墨绿 + 玉绿排行条）。
local function storyAuthor(_self, d, cw, pal)
    local authors = d.top_authors or {}
    local first = authors[1]
    local rows = {
        align = "center",
        Text.line("caption", _("文字里最常重逢的名字"), { color = pal.accent, bold = true }),
        VerticalSpan:new{ width = Theme.px(14) },
        Text.box("hero", first and first.name or "—", cw, {
            align = "center", color = pal.ink, transparent = true,
            face = Text.face("hero", 46),
        }),
    }
    if first then
        rows[#rows + 1] = VerticalSpan:new{ width = Theme.px(8) }
        rows[#rows + 1] = Text.line("body",
            T(_("读过 %1 本 · 共 %2"), first.count, Catalog.formatDuration(first.seconds)),
            { width = cw, color = pal.sub })
    end
    if #authors > 0 then
        local peak = math.max(1, first.seconds or 1)
        local val_w = Theme.px(110)
        local name_w = math.max(1, cw - val_w)
        rows[#rows + 1] = VerticalSpan:new{ width = Theme.px(28) }
        for i, a in ipairs(authors) do
            if i > 1 then rows[#rows + 1] = VerticalSpan:new{ width = Theme.px(14) } end
            rows[#rows + 1] = HorizontalGroup:new{
                align = "center",
                LeftContainer:new{
                    dimen = Geom:new{ w = name_w, h = Theme.px(22) },
                    Text.line("body", string.format("%02d  %s", i, a.name), {
                        width = name_w, color = i == 1 and pal.ink or pal.sub, bold = i == 1,
                    }),
                },
                RightContainer:new{
                    dimen = Geom:new{ w = val_w, h = Theme.px(22) },
                    Text.line("caption", Catalog.formatDuration(a.seconds or 0), {
                        width = val_w, color = i == 1 and pal.accent or pal.sub,
                    }),
                },
            }
            rows[#rows + 1] = VerticalSpan:new{ width = Theme.px(5) }
            rows[#rows + 1] = hBar(cw, (a.seconds or 0) / peak, pal)
        end
    end
    return VerticalGroup:new(rows)
end

--- Story 7：年度纪念票根（曜石暗底 + 暖纸典藏票根：Logo + 年度关键词 + 解释 + 封面条）。
---@param for_export boolean|nil 为真时隐藏底部操作按钮
local function storySummary(self, d, card, cw, pal, for_export)
    local ink, sub, acc, rule_c = pal.ticket.ink, pal.ticket.sub, pal.ticket.acc, pal.ticket.rule
    local pad = Theme.px(20)
    local pw = math.max(1, cw - pad * 2)
    local half = math.floor(pw * 0.65)
    local kw = self.ai_kw
        or (card.value and card.body and { word = card.value, note = card.body })
        or Cards.keyword(d)

    local brand = HorizontalGroup:new{
        align = "center",
        moonLogo(Theme.px(22)),
        HorizontalSpan:new{ width = Theme.px(7) },
        Text.line("caption", _("月读 · READING PASS"), { color = sub, bold = true }),
    }
    local brand_h = brand:getSize().h
    local top_part = VerticalGroup:new{
        align = "center",
        HorizontalGroup:new{
            align = "center",
            LeftContainer:new{ dimen = Geom:new{ w = half, h = brand_h }, brand },
            RightContainer:new{
                dimen = Geom:new{ w = pw - half, h = brand_h },
                Text.line("caption", "NO. " .. tostring(d.year), { color = acc, bold = true }),
            },
        },
        VerticalSpan:new{ width = Theme.px(10) },
        Box:new{ style = { bg = rule_c }, width = pw, height = 1 },
        VerticalSpan:new{ width = Theme.px(12) },
        Text.line("caption", self.ai_kw and _("✦ AI 年度关键词") or _("年度关键词"), {
            color = self.ai_kw and acc or sub, bold = self.ai_kw ~= nil,
        }),
        VerticalSpan:new{ width = Theme.px(4) },
        Text.box("hero", kw.word, pw, {
            align = "center", color = acc, transparent = true,
            face = Text.face("hero", 46),
        }),
        VerticalSpan:new{ width = Theme.px(8) },
        Text.box("body", kw.note, pw, {
            align = "center", color = ink, transparent = true,
        }),
    }

    local bottom_rows = {
        align = "center",
        Text.line("caption", table.concat({
            d.total_text or "—",
            T(_("%1 本读过"), d.book_count or 0),
            T(_("%1 本读完"), #(d.finished or {})),
            T(_("%1 天"), d.active_days or 0),
        }, " · "), { width = pw, color = sub, bold = true }),
    }
    local books = d.books or {}
    if #books > 0 then
        local n = math.min(5, #books)
        local gap = Theme.px(6)
        local cov_w = math.min(Theme.px(50), math.floor((pw - gap * (n - 1)) / n))
        local cov_h = math.floor(cov_w * 1.45)
        local strip = HorizontalGroup:new{ align = "center" }
        for i = 1, n do
            if i > 1 then strip[#strip + 1] = HorizontalSpan:new{ width = gap } end
            strip[#strip + 1] = Book.cover(nil, nil, books[i], cov_w, cov_h, {
                badge = false, show_parent = self,
            })
        end
        bottom_rows[#bottom_rows + 1] = VerticalSpan:new{ width = Theme.px(12) }
        bottom_rows[#bottom_rows + 1] = strip
    end
    bottom_rows[#bottom_rows + 1] = VerticalSpan:new{ width = Theme.px(12) }
    bottom_rows[#bottom_rows + 1] = ticketBarcode((d.year or 2026) * 131 + (d.total_seconds or 0), math.floor(pw * 0.68), rule_c)

    local card_box = Box:new{
        style = cardStyle(pal, 16),
        width = cw,
        padding = 0,
        VerticalGroup:new{
            align = "center",
            VerticalSpan:new{ width = pad },
            top_part,
            VerticalSpan:new{ width = Theme.px(6) },
            ticketTearLine(cw, pal.bg, pal.plain and pal.line or rule_c,
                pal.plain and pal.line or nil, Theme.px(1)),
            VerticalSpan:new{ width = Theme.px(6) },
            VerticalGroup:new(bottom_rows),
            VerticalSpan:new{ width = Theme.px(16) },
        },
    }
    if for_export then return card_box end

    local actions = HorizontalGroup:new{
        align = "center",
        pill(_("生成分享图"), {
            bg = pal.card, border = pal.plain and pal.line or nil, color = ink, icon = "share", role = "body",
            pad_x = 18, pad_y = 10,
            callback = Guard.wrap("rewind share", function() self:share() end),
        }),
        HorizontalSpan:new{ width = Theme.px(12) },
        pill(self.ai_kw and _("换一个") or _("AI 提炼"), {
            bg = pal.bg, color = pal.ink, border = pal.sub, icon = "auto_awesome", role = "body",
            pad_x = 18, pad_y = 10,
            callback = Guard.wrap("rewind keyword", function() self:requestKeyword() end),
        }),
    }

    return VerticalGroup:new{
        align = "center",
        card_box,
        VerticalSpan:new{ width = Theme.px(22) },
        actions,
    }
end

local function storyFallback(card, cw, pal)
    local rows = { align = "center" }
    if card.eyebrow then
        rows[#rows + 1] = Text.line("caption", card.eyebrow, { width = cw, color = pal.accent, bold = true })
        rows[#rows + 1] = VerticalSpan:new{ width = Theme.px(10) }
    end
    rows[#rows + 1] = Text.box("title", card.title or "", cw, { align = "center", color = pal.ink, transparent = true })
    if card.value then
        rows[#rows + 1] = VerticalSpan:new{ width = Theme.px(14) }
        rows[#rows + 1] = Text.box("hero", card.value, cw, { align = "center", color = pal.ink, transparent = true })
    end
    if card.body then
        rows[#rows + 1] = VerticalSpan:new{ width = Theme.px(12) }
        rows[#rows + 1] = Text.box("body", card.body, cw, { align = "center", color = pal.sub, transparent = true })
    end
    return VerticalGroup:new(rows)
end

---@param self table
---@param card table|nil
---@param d table|nil
---@param cw number
---@param pal table
---@param for_export boolean|nil
---@return table
local function renderStory(self, card, d, cw, pal, for_export)
    if not card then
        local need = math.ceil(((self.payload and self.payload.need_seconds) or 0) / 60)
        return VerticalGroup:new{
            align = "center",
            moonLogo(Theme.px(44)),
            VerticalSpan:new{ width = Theme.px(14) },
            Text.box("title", _("还没有年度回顾"), cw, { align = "center", color = pal.ink, transparent = true }),
            VerticalSpan:new{ width = Theme.px(10) },
            Text.box("body", T(_("再读大约 %1 分钟就会生成这一年的卡片"), math.max(1, need)), cw, {
                align = "center", color = pal.sub, transparent = true,
            }),
        }
    end
    if d and card.id == "overview" then return storyOverview(self, d, cw, pal) end
    if d and card.id == "moments" then return storyMoments(self, d, cw, pal) end
    if d and card.id == "books" then return storyBooks(self, d, cw, pal) end
    if d and card.id == "finished" then return storyFinished(self, d, cw, pal) end
    if d and card.id == "heatmap" then return storyHeatmap(self, d, cw, pal) end
    if d and card.id == "rhythm" then return storyRhythm(self, d, card, cw, pal) end
    if d and card.id == "author" then return storyAuthor(self, d, cw, pal) end
    if d and card.id == "summary" then return storySummary(self, d, card, cw, pal, for_export) end
    return storyFallback(card, cw, pal)
end

function RewindUI:init()
    Modal.init(self)
    if type(self.payload) ~= "table" then
        self.payload = Cards.load(self.year)
    end
    self.year = self.payload.year
    self.index = 1
    self.ges_events.SwipeCard = {
        GestureRange:new{ ges = "swipe", range = self.dimen },
    }
    self:updateView()
    self:prefetchKeyword()
end

function RewindUI:cancelPrefetch()
    if self._ai_req and type(self._ai_req.cancel) == "function" then
        self._ai_req.cancel()
    end
    self._ai_req = nil
end

--- 已配置 AI 且联网时静默预取年度关键词：用户翻到收官页时直接看到 AI 提炼结果，零阻塞。
function RewindUI:prefetchKeyword()
    self:cancelPrefetch()
    local d = self.payload and self.payload.year_data
    if not d then return end
    if not require("ai").isConfigured() then return end
    if not require("ui/network/manager"):isConnected() then return end
    local year = d.year
    self._ai_req = require("features.rewind").fetchKeyword(d, function(kw)
        self._ai_req = nil
        if not kw or self.closed or self.year ~= year or self.ai_kw then return end
        self.ai_kw = kw
        local cards = self.payload and self.payload.cards
        if cards and cards[self.index] and cards[self.index].id == "summary" then
            self:updateView()
            UIManager:setDirty(self, "ui")
        end
    end)
end

function RewindUI:onCloseWidget()
    self:cancelPrefetch()
    Modal.onCloseWidget(self)
end

--- 点击画布空白处：左 1/3 上一页，右 2/3 下一页（子控件 Tap.wrap 优先处理按钮）。
function RewindUI:onTapModal(_arg, ges)
    local cards = self.payload and self.payload.cards
    if not cards or #cards <= 1 or not ges or not ges.pos then
        return true
    end
    if ges.pos.x < math.floor(self.dimen.w / 3) then
        self:turn(-1)
    elseif self.index < #cards then
        self:turn(1)
    end
    return true
end

function RewindUI:updateView()
    local w, h = self.dimen.w, self.dimen.h
    local pad_x = Theme.px(24)
    local cw = math.min(w - pad_x * 2, Theme.px(460))
    local payload = self.payload or { cards = {}, years = {} }
    local cards = payload.cards or {}
    local years = payload.years or {}

    local card = #cards > 0 and cards[math.max(1, math.min(self.index, #cards))] or nil
    local pal = paletteFor(card and card.id or "overview")

    local top_pad = Theme.px(14)
    local top_rows = { align = "center" }
    if #cards > 0 then
        self.index = math.max(1, math.min(self.index, #cards))
        top_rows[#top_rows + 1] = VerticalSpan:new{ width = top_pad }
        top_rows[#top_rows + 1] = storyBar(self.index, #cards, w - pad_x * 2, pal)
        top_rows[#top_rows + 1] = VerticalSpan:new{ width = Theme.px(12) }
    else
        top_rows[#top_rows + 1] = VerticalSpan:new{ width = top_pad }
    end

    local icon_box = Theme.px(36)
    local close_btn = Tap.wrap(
        CenterContainer:new{
            dimen = Geom:new{ w = icon_box, h = icon_box },
            Icon.widget{ name = "close", size = 22, color = Theme.color(pal.ink) },
        },
        function() self:dismiss() end
    )
    local right_ctrl = close_btn
    if card then
        local share_btn = Tap.wrap(
            CenterContainer:new{
                dimen = Geom:new{ w = icon_box, h = icon_box },
                Icon.widget{ name = "share", size = 20, color = Theme.color(pal.ink) },
            },
            Guard.wrap("rewind share", function() self:share() end)
        )
        right_ctrl = HorizontalGroup:new{
            align = "center",
            share_btn,
            HorizontalSpan:new{ width = Theme.px(4) },
            close_btn,
        }
    end

    local left_ctrl
    if #years > 1 and self.year then
        left_ctrl = pill(T(_("%1 ▾"), self.year), {
            bg = pal.plain and pal.bg or pal.track, border = pal.plain and pal.line or nil,
            color = pal.ink, pad_x = 12, pad_y = 6,
            callback = Guard.wrap("rewind year", function() self:pickYear() end),
        })
    elseif self.year then
        left_ctrl = Text.line("caption", tostring(self.year), { color = pal.sub, bold = true })
    else
        left_ctrl = HorizontalSpan:new{ width = 1 }
    end
    local bar_w = w - pad_x * 2
    local ctrl_h = math.max(right_ctrl:getSize().h, left_ctrl:getSize().h)
    local half_w = math.floor(bar_w / 2)
    top_rows[#top_rows + 1] = HorizontalGroup:new{
        align = "center",
        LeftContainer:new{ dimen = Geom:new{ w = half_w, h = ctrl_h }, left_ctrl },
        RightContainer:new{ dimen = Geom:new{ w = bar_w - half_w, h = ctrl_h }, right_ctrl },
    }
    local header = VerticalGroup:new(top_rows)

    local content = renderStory(self, card, payload.year_data, cw, pal, false)

    local foot_h = Theme.px(36)
    local hint_text = ""
    if #cards > 1 then
        if self.index == 1 then
            hint_text = _("轻触屏幕或滑动翻页 ›")
        elseif self.index < #cards then
            hint_text = string.format("%d / %d", self.index, #cards)
        else
            hint_text = T(_("← 滑动回顾 · %1"), self.year or "")
        end
    end
    local footer = CenterContainer:new{
        dimen = Geom:new{ w = w, h = foot_h },
        Text.line("caption", hint_text, { color = pal.sub }),
    }

    local head_h = header:getSize().h
    local stage_h = math.max(1, h - head_h - foot_h)
    local page = VerticalGroup:new{
        align = "center",
        header,
        CenterContainer:new{ dimen = Geom:new{ w = w, h = stage_h }, content },
        footer,
    }
    self:setPanel(OverlapGroup:new{
        dimen = Geom:new{ w = w, h = h },
        storyBackdrop(w, h, card and card.id, pal),
        page,
    })
end

--- 渲染当前故事卡为无界面噪点的分享海报 PNG，返回保存路径。
---@param out_path string|nil 可选输出路径；缺省存到 screenshots/moon-rewind-<year>-<id>.png
---@return string|nil path
---@return string|nil err
function RewindUI:exportShareImage(out_path)
    local payload = self.payload or { cards = {} }
    local cards = payload.cards or {}
    local card = cards[self.index]
    if not card then return nil, _("暂无年度数据") end

    local path = out_path
    if not path then
        local dir = require("datastorage"):getDataDir() .. "/screenshots"
        local ok_dir, err_dir = Paths.ensureDir(dir)
        if not ok_dir then return nil, tostring(err_dir) end
        path = string.format("%s/moon-rewind-%s-%s.png", dir, tostring(self.year or "year"), tostring(card.id))
    end

    local w, h = self.dimen.w, self.dimen.h
    local pad_x = Theme.px(24)
    local cw = math.min(w - pad_x * 2, Theme.px(460))
    local pal = paletteFor(card.id)
    local content = renderStory(self, card, payload.year_data, cw, pal, true)

    local brand_h = Theme.px(52)
    local brand = CenterContainer:new{
        dimen = Geom:new{ w = w, h = brand_h },
        HorizontalGroup:new{
            align = "center",
            moonLogo(Theme.px(20)),
            HorizontalSpan:new{ width = Theme.px(7) },
            Text.line("caption", T(_("月读 · %1 年度阅读报告"), self.year or ""), { color = pal.sub }),
        },
    }
    local poster = OverlapGroup:new{
        dimen = Geom:new{ w = w, h = h },
        storyBackdrop(w, h, card.id, pal),
        VerticalGroup:new{
            align = "center",
            CenterContainer:new{ dimen = Geom:new{ w = w, h = math.max(1, h - brand_h) }, content },
            brand,
        },
    }

    -- 整屏 RGB32 约 11MB：和壁纸 / 封面解码同一策略，先预检内存，别等 OOM 抛穿崩溃框。
    local afford, mem_err = require("utils.mem").canAfford(w * h * 4)
    if not afford then
        require("utils.log").warn("book rewind export out of memory", mem_err)
        return nil, _("内存不足，无法生成分享图")
    end
    ---@type BlitBuffer
    ---@diagnostic disable-next-line: assign-type-mismatch
    local bb = Blitbuffer.new(w, h, Theme.colorful() and Blitbuffer.TYPE_BBRGB32 or Blitbuffer.TYPE_BB8)
    poster:paintTo(bb, 0, 0)
    local ok, err = pcall(bb.writePNG, bb, path)
    bb:free()
    if not ok then return nil, tostring(err) end
    return path, nil
end

---@param delta integer
function RewindUI:turn(delta)
    local cards = self.payload and self.payload.cards
    if not cards or #cards == 0 then return end
    local next_idx = math.max(1, math.min(self.index + delta, #cards))
    if next_idx == self.index then return end
    self.index = next_idx
    self:updateView()
    UIManager:setDirty(self, "ui")
end

function RewindUI:onSwipeCard(_arg, ges)
    if not ges then return false end
    if ges.direction == "west" then
        self:turn(1)
        return true
    end
    if ges.direction == "east" then
        self:turn(-1)
        return true
    end
    return false
end

function RewindUI:requestKeyword()
    if not self.payload or not self.payload.year_data then return end
    require("features.rewind").aiKeyword(self.payload.year_data, function(kw)
        if not kw or self.closed then return end
        self.ai_kw = kw
        self:updateView()
        UIManager:setDirty(self, "ui")
    end)
end

function RewindUI:pickYear()
    local years = self.payload and self.payload.years or {}
    if #years == 0 then return end
    local items = {}
    for _idx, y in ipairs(years) do
        items[#items + 1] = {
            text = T(_("%1 年"), y),
            checked = y == self.year,
            callback = function()
                self.payload = Cards.load(y)
                self.year = self.payload.year
                self.index = 1
                self.ai_kw = nil
                self:updateView()
                self:prefetchKeyword()
                UIManager:setDirty(self, "ui")
            end,
        }
    end
    require("ui.themes.widgets.list"):new{
        title = _("选择年份"),
        centered = true,
        items = items,
    }:show()
end

function RewindUI:share()
    local path, err = self:exportShareImage()
    if not path then
        require("ui.themes.widgets.toast"):new{
            text = T(_("分享图生成失败：%1"), tostring(err)),
            timeout = 3,
        }:show()
        return
    end
    require("ui.themes.widgets.toast"):new{
        text = T(_("已保存分享图：%1"), path),
        timeout = 3,
    }:show()
    if require("ui/network/manager"):isConnected() then
        local ok, rs = pcall(require, "features.remote.screenshot")
        if ok and rs and type(rs.share) == "function" then
            rs.share(path, nil, true)
        end
    end
end

--- 打开回顾。可传 Cards.load 的 payload，或年份数字。
---@param payload_or_year table|number|nil
function RewindUI.open(payload_or_year)
    if type(payload_or_year) == "table" then
        RewindUI:new{ payload = payload_or_year, year = payload_or_year.year }:show()
    else
        RewindUI:new{ year = payload_or_year }:show()
    end
end

return RewindUI
