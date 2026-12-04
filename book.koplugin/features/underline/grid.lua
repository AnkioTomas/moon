--[[--
正文横线：在可见文字行下画横线（实线 / 虚线 / 点线 / 波浪 / 双线）。

移植自 fulltextunderline.koplugin（AGPL-3.0），几何与绘制逻辑保持原样，只换了模块名与视图模块登记名。
`plugin` 参数是 features.underline 的单例：需要 `ui`（ReaderUI）与 `settings`（enabled 之外的各项，缺省按原插件取值）。
缓存键含全部影响布局的设置与 rendering_hash，设置或排版一变自然失效。

@module koplugin.book.features.underline.grid
--]]

local Blitbuffer = require("ffi/blitbuffer")
local Screen = require("device").screen
local MarkStyle = require("reader.mark_style")
local logger = require("logger")

local PageGrid = {}

PageGrid.VIEW_MODULE_NAME = "book_underline"

local BOTTOM_DEDUPE_TOLERANCE = 2

local HEADING_TAGS = {
    h1 = true,
    h2 = true,
    h3 = true,
    h4 = true,
    h5 = true,
    h6 = true,
    title = true,
    chapter = true,
    chaptertitle = true,
    ["chapter-title"] = true,
}

-- UI position 0 preserves V1.2's verified -2px drawing position.
-- Positive UI values move the line up: draw_y = line_bottom - resolved_offset.
local BASE_POSITION_OFFSET = 2

-- Physical-pixel parameters keep the handwritten wave small and crisp on
-- e-ink. Unlike the other line dimensions, these are intentionally not
-- density-scaled: PW3 testing showed that scaling made the wave decorative.
local WAVE_AMPLITUDE = 1.5
local WAVE_PERIOD = 14

local SPECIAL_TAGS = {
    figure = true,
    figcaption = true,
    aside = true,
    blockquote = true,
    details = true,
    summary = true,
    dialog = true,
    img = true,
    image = true,
    svg = true,
    canvas = true,
    video = true,
    table = true,
    pre = true,
    code = true,
    math = true,
}

local SPECIAL_KEYWORDS = {
    "figure", "figcaption", "aside", "blockquote", "block-quote",
    "notice", "note", "warning", "tip", "caution", "alert",
    "callout", "panel", "box", "boxed", "message", "special",
    "dark", "black", "inverse", "shaded", "highlight", "admonition",
    "quote-box", "info", "important", "card", "banner", "caption-box",
    "sidebar", "side-bar", "infobox", "info-box", "hint", "danger",
    "error", "success", "question", "example", "remark", "attention",
    "advice", "announcement", "dialog", "alertdialog", "alert-dialog",
    "status", "complementary", "tooltip", "pullquote",
    "pull-quote", "epigraph", "marginalia", "annotation",
}

local function clamp(value, minimum, maximum)
    if value < minimum then return minimum end
    if value > maximum then return maximum end
    return value
end

local function safeNumber(value, fallback)
    return type(value) == "number" and value or fallback
end

-- 彩色线要走 RGB32 绘制，普通 paintRect 会把颜色压成灰度。
local function paintRect(bb, x, y, w, h, color)
    if Blitbuffer.isColor8(color) then
        bb:paintRect(x, y, w, h, color)
    else
        bb:paintRectRGB32(x, y, w, h, color)
    end
end

local function resolveLineColor(line_darkness, rgb)
    if rgb then
        return Blitbuffer.ColorRGB32(math.floor(rgb / 0x10000) % 256, math.floor(rgb / 0x100) % 256, rgb % 256, 0xFF)
    end
    line_darkness = math.floor(clamp(safeNumber(line_darkness, 0), -10, 0))
    if line_darkness == 0 then
        -- Level 0 remains the exact legacy pure black object.
        return Blitbuffer.COLOR_BLACK
    end
    local grayscale = {
        [1] = 0x22,
        [2] = 0x44,
        [3] = 0x66,
        [4] = 0x88,
        [5] = 0xAA,
        [6] = 0xB1,
        [7] = 0xB8,
        [8] = 0xBE,
        [9] = 0xC5,
        [10] = 0xCC,
    }
    -- Levels 1-5 use two e-ink palette steps each. Levels 6-10 compress
    -- toward KOReader's still-visible COLOR_LIGHT_GRAY (0xCC). Color8 is
    -- opaque; this does not use alpha blending or stroke expansion.
    return Blitbuffer.Color8(grayscale[-line_darkness])
end

function PageGrid.register(plugin)
    local view = plugin.ui and plugin.ui.view
    if not view or not view.registerViewModule then return false end
    local existing = view.view_modules and view.view_modules[PageGrid.VIEW_MODULE_NAME]
    if existing and existing ~= plugin then return false end
    view:registerViewModule(PageGrid.VIEW_MODULE_NAME, plugin)
    return view.view_modules[PageGrid.VIEW_MODULE_NAME] == plugin
end

function PageGrid.unregister(plugin)
    local view = plugin.ui and plugin.ui.view
    if view and view.view_modules
        and view.view_modules[PageGrid.VIEW_MODULE_NAME] == plugin then
        view.view_modules[PageGrid.VIEW_MODULE_NAME] = nil
    end
end

function PageGrid.invalidate(plugin)
    plugin._page_grid_cache_key = nil
    plugin._page_grid_cache = nil
end

local function getContentAreas(plugin)
    local view = plugin.ui.view
    local document = plugin.ui.document
    local visible = view.visible_area
    local offset = view.state and view.state.offset or { x = 0, y = 0 }
    local margins = document:getPageMargins() or {}
    local left_margin = safeNumber(margins.left, 0)
    local right_margin = safeNumber(margins.right, 0)
    local top_margin = safeNumber(margins.top, 0)
    local bottom_margin = safeNumber(margins.bottom, 0)
    local header_height = view.view_mode == "page"
        and safeNumber(document:getHeaderHeight(), 0) or 0

    local content_top = offset.y
    local content_bottom = offset.y + visible.h
    if view.view_mode == "page" then
        content_top = content_top + top_margin + header_height
        content_bottom = content_bottom - bottom_margin
    end
    if view.footer_visible and view.footer then
        content_bottom = math.min(content_bottom,
            view.dimen.h - view.footer:getHeight())
    end

    local areas = {}
    local visible_pages = document:getVisiblePageCount()
    if view.view_mode == "page" and visible_pages > 1 then
        local current_page = document:getCurrentPage(true)
        local page2_x = document:getPageOffsetX(current_page + 1)
        if type(page2_x) ~= "number" or page2_x <= 0 or page2_x >= visible.w then
            page2_x = math.floor(visible.w / 2)
        end
        if page2_x > 0 and page2_x < visible.w then
            areas[#areas + 1] = {
                left = offset.x + left_margin,
                right = offset.x + page2_x - right_margin,
                top = content_top,
                bottom = content_bottom,
            }
            areas[#areas + 1] = {
                left = offset.x + page2_x + left_margin,
                right = offset.x + visible.w - right_margin,
                top = content_top,
                bottom = content_bottom,
            }
        end
    end
    if #areas == 0 then
        areas[1] = {
            left = offset.x + left_margin,
            right = offset.x + visible.w - right_margin,
            top = content_top,
            bottom = content_bottom,
        }
    end

    for index = #areas, 1, -1 do
        local area = areas[index]
        area.left = math.floor(clamp(area.left, 0, view.dimen.w))
        area.right = math.ceil(clamp(area.right, 0, view.dimen.w))
        area.top = math.floor(clamp(area.top, 0, view.dimen.h))
        area.bottom = math.ceil(clamp(area.bottom, 0, view.dimen.h))
        if area.right <= area.left or area.bottom <= area.top then
            table.remove(areas, index)
        end
    end
    return areas, margins, header_height
end

local function getTextBoxes(plugin, area)
    local result = plugin.ui.document:getTextFromPositions(
        { x = area.left, y = area.top },
        { x = area.right - 1, y = area.bottom - 1 },
        true)
    local boxes = {}
    for _i1, box in ipairs(result and result.sboxes or {}) do
        local x = safeNumber(box.x)
        local y = safeNumber(box.y)
        local w = safeNumber(box.w, 0)
        local h = safeNumber(box.h, 0)
        if x and y and w > 0 and h > 0
            and y < area.bottom and y + h > area.top then
            boxes[#boxes + 1] = {
                x = x,
                y = y,
                w = w,
                h = h,
                bottom = y + h,
                center = y + h / 2,
            }
        end
    end
    table.sort(boxes, function(first, second)
        if first.center == second.center then return first.x < second.x end
        return first.center < second.center
    end)
    return boxes
end


local function belongsToVisualLine(line, box, merge_tolerance)
    if math.abs(box.bottom - line.bottom) <= merge_tolerance
        or math.abs(box.y - line.top) <= merge_tolerance then
        return true
    end

    local overlap = math.min(line.bottom, box.bottom) - math.max(line.top, box.y)
    if overlap <= 0 then return false end
    local line_height = line.bottom - line.top
    local minimum_height = math.min(line_height, box.h)
    local center = (line.top + line.bottom) / 2
    return overlap >= minimum_height * 0.45
        and math.abs(box.center - center) <= math.max(line_height, box.h) * 0.55
end

local function mergeVisualLines(boxes)
    local merge_tolerance = math.max(2, Screen:scaleBySize(2))
    local lines = {}

    for _i2, box in ipairs(boxes) do
        local line = lines[#lines]
        if not line or not belongsToVisualLine(line, box, merge_tolerance) then
            line = {
                top = box.y,
                bottom = box.bottom,
                left = box.x,
                right = box.x + box.w,
            }
            lines[#lines + 1] = line
        else
            line.top = math.min(line.top, box.y)
            line.bottom = math.max(line.bottom, box.bottom)
            line.left = math.min(line.left, box.x)
            line.right = math.max(line.right, box.x + box.w)
        end
    end

    table.sort(lines, function(first, second)
        return first.bottom < second.bottom
    end)

    local merged = {}
    for _i3, line in ipairs(lines) do
        local previous = merged[#merged]
        if previous
            and math.abs(line.bottom - previous.bottom) <= BOTTOM_DEDUPE_TOLERANCE then
            previous.top = math.min(previous.top, line.top)
            previous.bottom = math.max(previous.bottom, line.bottom)
            previous.left = math.min(previous.left, line.left)
            previous.right = math.max(previous.right, line.right)
        else
            merged[#merged + 1] = line
        end
    end
    return merged
end

-- CRengine may include leading TXT whitespace (or the paragraph's indented
-- line box) in a segmented sbox. Resolve the first actual character through
-- XPointer APIs instead of guessing an indent from font size or pixels.
local INVISIBLE_CHARACTER_TEXT = {
    "\194\160",     -- U+00A0 NO-BREAK SPACE
    "\225\154\128", -- U+1680 OGHAM SPACE MARK
    "\226\128\128", "\226\128\129", "\226\128\130", -- U+2000..U+2002
    "\226\128\131", "\226\128\132", "\226\128\133", -- U+2003..U+2005
    "\226\128\134", "\226\128\135", "\226\128\136", -- U+2006..U+2008
    "\226\128\137", "\226\128\138", "\226\128\139", -- U+2009..U+200B
    "\226\128\168", "\226\128\169", "\226\128\175", -- U+2028/U+2029/U+202F
    "\226\129\159", "\226\129\160", -- U+205F/U+2060
    "\227\128\128", -- U+3000 IDEOGRAPHIC SPACE
    "\239\187\191", -- U+FEFF ZERO WIDTH NO-BREAK SPACE
}

local function isInvisibleCharacterText(text)
    if type(text) ~= "string" then return nil end
    text = text:gsub("%s", "")
    for _i4, character in ipairs(INVISIBLE_CHARACTER_TEXT) do
        text = text:gsub(character, "")
    end
    return text == ""
end

local function getFirstVisibleCharacterLeft(plugin, line)
    local document = plugin.ui.document
    if not document.getTextFromPositions
        or not document.getNextVisibleChar
        or not document.getTextFromXPointers
        or not document.getScreenBoxesFromPositions then
        return nil
    end

    local center_y = math.floor((line.top + line.bottom) / 2)
    local ok_range, text_range = pcall(document.getTextFromPositions,
        document,
        { x = math.floor(line.left + 1), y = center_y },
        { x = math.max(math.floor(line.left + 1),
            math.ceil(line.right - 1)), y = center_y },
        true)
    if not ok_range or not text_range
        or not text_range.pos0 or not text_range.pos1 then
        return nil
    end

    local current = text_range.pos0
    -- A UTF-8 byte count is always >= its character count, so this provides
    -- a data-derived safety bound without imposing any indent-length guess.
    local maximum_steps = type(text_range.text) == "string"
        and math.max(1, #text_range.text + 1) or 1
    for _step = 1, maximum_steps do
        if not current or current == text_range.pos1 then break end
        local ok_next, next_position = pcall(document.getNextVisibleChar,
            document, current)
        if not ok_next or not next_position or next_position == current then
            return nil
        end

        local ok_text, character_text = pcall(document.getTextFromXPointers,
            document, current, next_position, false)
        local invisible = ok_text and isInvisibleCharacterText(character_text)
        if invisible == nil then return nil end
        if not invisible then
            local ok_boxes, character_boxes = pcall(
                document.getScreenBoxesFromPositions,
                document, current, next_position, true)
            if not ok_boxes or type(character_boxes) ~= "table" then
                return nil
            end

            local character_left
            for _i5, box in ipairs(character_boxes) do
                local x = safeNumber(box.x)
                local y = safeNumber(box.y)
                local w = safeNumber(box.w, 0)
                local h = safeNumber(box.h, 0)
                if x and y and w > 0 and h > 0
                    and math.min(line.bottom, y + h)
                        > math.max(line.top, y) then
                    character_left = math.min(character_left or x, x)
                end
            end
            return character_left
        end
        current = next_position
    end
    return nil
end

local function getOpeningElement(html)
    if type(html) ~= "string" then return nil, nil end
    local opening = html:match("^%s*(<[^>]+>)")
    if not opening then return nil, nil end
    local tag = opening:lower():match("^<%s*([%w_:%-]+)")
    if tag then tag = tag:match("([^:]+)$") end
    return opening, tag
end

local function getAttribute(opening, attribute)
    if not opening then return nil end
    opening = opening:lower()
    attribute = attribute:lower()
    local escaped = attribute:gsub("([^%w])", "%%%1")
    return opening:match(escaped .. "%s*=%s*['\"]([^'\"]*)['\"]")
        or opening:match(escaped .. "%s*=%s*([^%s>]+)")
end

local function hasKeyword(value)
    if not value then return false end
    local normalized = value:lower():gsub("[^%w_-]+", " ")
    for _i6, keyword in ipairs(SPECIAL_KEYWORDS) do
        local escaped = keyword:gsub("([^%w])", "%%%1")
        if normalized:match("^" .. escaped .. "$")
            or normalized:match("^" .. escaped .. "[%s_-]")
            or normalized:match("[%s_-]" .. escaped .. "$")
            or normalized:match("[%s_-]" .. escaped .. "[%s_-]") then
            return true
        end
    end
    return false
end

local function isOrdinaryBackground(value)
    local compact = value:lower():gsub("%s+", ""):gsub("!important", "")
    return compact == "" or compact == "none" or compact == "transparent"
        or compact == "inherit" or compact == "initial" or compact == "unset"
        or compact == "white" or compact == "#fff" or compact == "#ffffff"
        or compact == "rgb(255,255,255)" or compact == "rgba(255,255,255,1)"
        or compact == "rgba(255,255,255,0)" or compact:match(",0%)$") ~= nil
end

local function hasSpecialInlineStyle(style)
    if not style then return false end
    for declaration in style:gmatch("[^;]+") do
        local property, value = declaration:match(
            "^%s*([%w%-]+)%s*:%s*(.-)%s*$")
        if property and value then
            property = property:lower()
            if property == "background" or property == "background-color"
                or property == "background-image" then
                if not isOrdinaryBackground(value) then return true end
            elseif property:match("^border") then
                local compact = value:lower():gsub("%s+", "")
                    :gsub("!important", "")
                if compact ~= "" and compact ~= "0" and compact ~= "0px"
                    and compact ~= "none" and compact ~= "transparent"
                    and compact ~= "inherit" and compact ~= "initial"
                    and compact ~= "unset"
                    and not compact:find("transparent", 1, true) then
                    return true
                end
            elseif property == "box-shadow" then
                local compact = value:lower():gsub("%s+", "")
                    :gsub("!important", "")
                if compact ~= "" and compact ~= "none" and compact ~= "0"
                    and compact ~= "inherit" and compact ~= "initial"
                    and compact ~= "unset" then
                    return true
                end
            end
        end
    end
    return false
end

local function xpointerHasSpecialTag(xpointer)
    if type(xpointer) ~= "string" then return false end
    local lower = xpointer:lower()
    for tag in pairs(SPECIAL_TAGS) do
        if lower:find("/" .. tag .. "[", 1, true)
            or lower:find("/" .. tag .. "/", 1, true) then
            return true
        end
    end
    return false
end

local function classifyDomFragment(html, xpointer)
    local opening, tag = getOpeningElement(html)
    local is_heading = HEADING_TAGS[tag] == true
    local is_special = SPECIAL_TAGS[tag] == true
        or xpointerHasSpecialTag(xpointer)

    if not is_special and opening then
        is_special = hasSpecialInlineStyle(getAttribute(opening, "style"))
        if not is_special then
            for _i7, attribute in ipairs({
                "class", "id", "role", "epub:type", "type",
            }) do
                if hasKeyword(getAttribute(opening, attribute)) then
                    is_special = true
                    break
                end
            end
        end
    end
    return {
        is_heading = is_heading,
        is_special_region = is_special,
    }
end

local function getLineDomInfo(plugin, line, fragment_cache)
    local document = plugin.ui.document
    local position = {
        x = math.floor(line.left + 1),
        y = math.floor((line.top + line.bottom) / 2),
    }
    local ok_word, word = pcall(document.getWordFromPosition,
        document, position, true)
    if not ok_word or not word or not word.pos0 then return {} end

    local ok_html, html = pcall(document.getHTMLFromXPointer,
        document, word.pos0, 0x1001, true)
    if not ok_html or type(html) ~= "string" then
        return { representative_xpointer = word.pos0 }
    end

    -- Cache only DOM classification for this page. The XPointer and HTML are
    -- read-only metadata and never participate in V1 line detection/layout.
    local opening = html:match("^%s*(<[^>]+>)") or ""
    local cache_key = opening:lower()
    local classification = fragment_cache[cache_key]
    if not classification then
        local _, tag = getOpeningElement(html)
        classification = { is_heading = HEADING_TAGS[tag] == true }
        fragment_cache[cache_key] = classification
    end
    return {
        representative_xpointer = word.pos0,
        is_heading = classification.is_heading,
    }
end

local function makeCacheKey(plugin, areas, margins, header_height)
    local view = plugin.ui.view
    local document = plugin.ui.document
    local values = {}
    local function add(value)
        values[#values + 1] = tostring(value == nil and "-" or value)
    end

    add(view.dimen.w); add(view.dimen.h); add(view.view_mode)
    add(view.visible_area.x); add(view.visible_area.y)
    add(view.visible_area.w); add(view.visible_area.h)
    add(view.state and view.state.page); add(view.state and view.state.pos)
    add(view.state and view.state.offset and view.state.offset.x)
    add(view.state and view.state.offset and view.state.offset.y)
    add(document:getCurrentPage()); add(document:getVisiblePageCount())
    add(margins.left); add(margins.right); add(margins.top); add(margins.bottom)
    add(header_height); add(plugin.settings.style)
    add(plugin.settings.line_mode)
    add(plugin.settings.include_headings)
    add(plugin.ui.rolling and plugin.ui.rolling.rendering_hash)
    for _i8, area in ipairs(areas) do
        add(area.left); add(area.right); add(area.top); add(area.bottom)
    end
    return table.concat(values, "|")
end

local function getLineGeometry(plugin)
    local areas, margins, header_height = getContentAreas(plugin)
    local key = makeCacheKey(plugin, areas, margins, header_height)
    if key == plugin._page_grid_cache_key and plugin._page_grid_cache then
        return plugin._page_grid_cache
    end

    local fragment_cache = {}
    local needs_dom = not plugin.settings.include_headings
    -- Keep EPUB and other already-verified formats on their existing path.
    -- This correction is deliberately scoped to CRengine TXT documents.
    local document_file = plugin.ui.document.file
    local is_txt_document = type(document_file) == "string"
        and document_file:lower():match("%.txt$") ~= nil
    local needs_character_left = plugin.settings.line_mode == "text"
        and is_txt_document
    for _i9, area in ipairs(areas) do
        area.lines = mergeVisualLines(getTextBoxes(plugin, area))
        if needs_dom or needs_character_left then
            for _i10, line in ipairs(area.lines) do
                if needs_dom then
                    local dom_info = getLineDomInfo(plugin, line, fragment_cache)
                    line.representative_xpointer = dom_info.representative_xpointer
                    line.is_heading = dom_info.is_heading == true
                end
                if needs_character_left then
                    line.text_left = getFirstVisibleCharacterLeft(plugin, line)
                        or line.left
                end
            end
        end
    end
    plugin._page_grid_cache_key = key
    plugin._page_grid_cache = areas
    return areas
end

local function drawSolidLine(bb, left, right, line_y, line_width, line_color)
    paintRect(bb, left, line_y, right - left, line_width, line_color)
end

local function drawDashedLine(bb, left, right, line_y, line_width,
        dash_length, gap_length, line_color)
    local segment_x = left
    local segment_count = 0
    while segment_x < right do
        local width = math.min(dash_length, right - segment_x)
        paintRect(bb, segment_x, line_y, width, line_width, line_color)
        segment_count = segment_count + 1
        segment_x = segment_x + dash_length + gap_length
    end
    return segment_count
end

local function drawDottedLine(bb, left, right, line_y, line_width,
        line_width_level, line_color)
    -- A tiny isolated pixel is easily lost during e-ink refresh. Give every
    -- dot one extra scaled unit horizontally, and give level 1 a minimum
    -- 2-unit square footprint. Higher levels still grow with line_width.
    local visibility_boost = math.max(1, Screen:scaleBySize(1))
    local dot_height = line_width
    local dot_width = line_width + visibility_boost
    if line_width_level == 1 then
        local minimum_dot_size = math.max(2, Screen:scaleBySize(2))
        dot_width = math.max(dot_width, minimum_dot_size)
        dot_height = math.max(dot_height, minimum_dot_size)
    end
    local dot_gap = math.max(Screen:scaleBySize(2),
        math.ceil(dot_width * 0.75))
    local available_width = right - left
    if available_width < dot_width then return 0 end

    local point_count = math.floor(
        (available_width + dot_gap) / (dot_width + dot_gap))
    local pattern_width = point_count * dot_width
        + (point_count - 1) * dot_gap
    local point_x = left + math.floor((available_width - pattern_width) / 2)
    local radius = math.floor(math.min(dot_width, dot_height) / 2)
    for _point = 1, point_count do
        local paint = Blitbuffer.isColor8(line_color) and bb.paintRoundedRect or bb.paintRoundedRectRGB32
        paint(bb, point_x, line_y, dot_width, dot_height, line_color, radius)
        point_x = point_x + dot_width + dot_gap
    end
    return point_count
end

local function roundedInteger(value)
    if value < 0 then return math.ceil(value - 0.5) end
    return math.floor(value + 0.5)
end

local function drawWavyLine(bb, left, right, line_y, line_width,
        amplitude, wavelength, line_color)
    if right <= left then return 0 end

    -- Rasterize a low-frequency sine wave into horizontal runs. Grouping
    -- adjacent columns at the same y keeps paint calls low and produces a
    -- continuous black stroke without introducing a second drawing layer.
    local run_start = left
    local run_offset
    local segment_count = 0
    -- Keep the upper wave envelope aligned with the straight-line y instead
    -- of letting the crest move closer to the text.
    local vertical_origin = line_y + math.ceil(amplitude)
    for x = left, right - 1 do
        -- A half-pixel phase shift lets a 1.5px amplitude reach a clean
        -- integer crest/trough while every painted coordinate stays integral.
        local phase = (x - left + 0.5) * 2 * math.pi / wavelength
        local offset = roundedInteger(amplitude * math.sin(phase))
        if run_offset == nil then
            run_offset = offset
        elseif offset ~= run_offset then
            paintRect(bb, run_start, vertical_origin + run_offset,
                x - run_start, line_width, line_color)
            segment_count = segment_count + 1
            if line_width == 1 then
                -- Join adjacent integer-aligned runs with one black column.
                -- This keeps the 1px path continuous without antialiasing.
                local connector_top = math.min(run_offset, offset)
                local connector_height = math.abs(offset - run_offset) + 1
                paintRect(bb, x, vertical_origin + connector_top, 1,
                    connector_height, line_color)
                segment_count = segment_count + 1
            end
            run_start = x
            run_offset = offset
        end
    end
    paintRect(bb, run_start, vertical_origin + run_offset,
        right - run_start, line_width, line_color)
    return segment_count + 1
end

local function drawDoubleSolidLine(bb, left, right, line_y, line_width,
        line_gap, line_color)
    drawSolidLine(bb, left, right, line_y, line_width, line_color)
    drawSolidLine(bb, left, right, line_y + line_width + line_gap,
        line_width, line_color)
    return 2
end

local function drawDoubleDashedLine(bb, left, right, line_y, line_width,
        dash_length, gap_length, line_gap, line_color)
    local segment_count = drawDashedLine(bb, left, right, line_y,
        line_width, dash_length, gap_length, line_color)
    segment_count = segment_count + drawDashedLine(bb, left, right,
        line_y + line_width + line_gap, line_width, dash_length, gap_length,
        line_color)
    return segment_count
end

local function drawLines(plugin, bb, paint_x, paint_y)
    local areas = getLineGeometry(plugin)
    local resolved_offset = BASE_POSITION_OFFSET
        + safeNumber(plugin.settings.line_position, 0)
    local line_width_level = safeNumber(
        plugin.settings.line_width_level, 2)
    local line_width = math.max(1, Screen:scaleBySize(
        line_width_level))
    local wave_line_width = line_width
    if line_width_level <= 2 then
        -- Preserve a genuinely crisp 1px/2px wave on e-ink. Levels 3-6 keep
        -- the established device-scaled thickness behavior.
        wave_line_width = math.max(1, math.floor(line_width_level))
    end
    local user_length_adjust = safeNumber(
        plugin.settings.line_length_adjust, 0)
    local effective_length_adjust = user_length_adjust * 3
    local dash_length = math.max(1, Screen:scaleBySize(
        safeNumber(plugin.settings.dash_length, 8)))
    local gap_length = math.max(1, Screen:scaleBySize(
        safeNumber(plugin.settings.gap_length, 4)))
    local wave_amplitude = WAVE_AMPLITUDE
    local wave_period = WAVE_PERIOD
    local double_line_gap = math.max(1, Screen:scaleBySize(1))
    local line_color = resolveLineColor(plugin.settings.line_darkness,
        MarkStyle.color(plugin.settings, { color = "line_color" }))
    local line_count, segment_count = 0, 0

    for _i11, area in ipairs(areas) do
        local drawn_y = {}
        for _i12, line in ipairs(area.lines) do
            local draw_heading = plugin.settings.include_headings
                or not line.is_heading
            if draw_heading then
                local line_y = math.floor(line.bottom + 0.5)
                    - resolved_offset
                local duplicate_y = drawn_y[line_y - 1]
                    or drawn_y[line_y] or drawn_y[line_y + 1]
                local draw_top = line_y
                local draw_bottom = line_y + line_width
                if plugin.settings.style == "wavy" then
                    local wave_extent = math.ceil(wave_amplitude)
                    draw_bottom = line_y + wave_line_width + 2 * wave_extent
                elseif plugin.settings.style == "double_solid"
                    or plugin.settings.style == "double_dashed" then
                    draw_bottom = draw_bottom + line_width + double_line_gap
                end
                if draw_top >= area.top and draw_bottom <= area.bottom
                    and not duplicate_y then
                    local line_left, line_right = area.left, area.right
                    if plugin.settings.line_mode == "text" then
                        line_left = math.max(area.left,
                            math.floor(safeNumber(line.text_left,
                                line.left) - 3))
                        line_right = math.min(area.right,
                            math.ceil(safeNumber(line.right, area.right) + 3))
                    end
                    line_left = line_left - effective_length_adjust
                    line_right = line_right + effective_length_adjust
                    if line_right > line_left then
                        local left = paint_x + line_left
                        local right = paint_x + line_right
                        local y = paint_y + line_y
                        if plugin.settings.style == "solid" then
                            drawSolidLine(bb, left, right, y, line_width,
                                line_color)
                            segment_count = segment_count + 1
                        elseif plugin.settings.style == "dashed" then
                            segment_count = segment_count + drawDashedLine(
                                bb, left, right, y, line_width,
                                dash_length, gap_length, line_color)
                        elseif plugin.settings.style == "dotted" then
                            segment_count = segment_count + drawDottedLine(
                                bb, left, right, y, line_width,
                                line_width_level, line_color)
                        elseif plugin.settings.style == "wavy" then
                            segment_count = segment_count + drawWavyLine(
                                bb, left, right, y, wave_line_width,
                                wave_amplitude, wave_period, line_color)
                        elseif plugin.settings.style == "double_solid" then
                            segment_count = segment_count
                                + drawDoubleSolidLine(bb, left, right, y,
                                    line_width, double_line_gap, line_color)
                        elseif plugin.settings.style == "double_dashed" then
                            segment_count = segment_count
                                + drawDoubleDashedLine(bb, left, right, y,
                                    line_width, dash_length, gap_length,
                                    double_line_gap, line_color)
                        end
                        drawn_y[line_y] = true
                        line_count = line_count + 1
                    end
                end
            end
        end
    end

    plugin.last_grid_stats = {
        lines = line_count,
        segments = segment_count,
        areas = #areas,
        extra_refresh_requests = 0,
    }
end

function PageGrid.paint(plugin, bb, x, y)
    local ok, error_message = pcall(drawLines, plugin, bb, x, y)
    if not ok then
        logger.warn("underline draw failed:", error_message)
    end
end

return PageGrid
