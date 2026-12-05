--[[--
竖排阅读：CREngine 只会横排，这里按 H×W 排版，绘制时把整页缓冲区旋转 -90°，再配合预先旋转 90° 的字体，
字形转回正向、行从右往左。思路来自 poire-z（koreader/koreader#11469）与 plateaukao 的用户补丁，改成只覆盖
当前文档与阅读视图的实例方法：没开竖排的书不受影响，重载文档即恢复。

坐标换算：屏幕 (x, y) ↔ 引擎 (y, W - x)，W 是屏幕宽。图片、脚注和 CSS 的上下左右边距不会跟着旋转。

@module koplugin.book.features.vertical.rotate
--]]

local Blitbuffer = require("ffi/blitbuffer")
local Screen = require("device").screen
local Size = require("ui/size")

local Rotate = {}

--- 屏幕宽。首次绘制前还没有 orig_rect_w，取屏幕宽。
---@param document table
---@return integer
local function screenWidth(document)
    return document.orig_rect_w or Screen:getWidth()
end

--- 引擎坐标的框转回屏幕坐标（原地改）。
---@param width integer
---@param box table
local function boxToScreen(width, box)
    box.x, box.y = width - box.y - box.h, box.x
    box.w, box.h = box.h, box.w
end

--- 缓存里的结果可能被多次取到，已经转过的不再转。
---@param width integer
---@param box table
local function boxToScreenOnce(width, box)
    if not box._moon_vertical then
        box._moon_vertical = true
        boxToScreen(width, box)
    end
end

--- 文档：排版尺寸互换，绘制旋转，坐标双向换算。
---@param document table CreDocument
local function patchDocument(document)
    function document:setViewDimen(dimen)
        self._document:setViewDimen(dimen.h, dimen.w)
    end
    document:setViewDimen(Screen:getSize())

    -- 整页只有一张图（封面、插图页）时不旋转，直接按屏幕比例居中画原图。
    function document:drawCurrentView(target, x, y, rect, _pos)
        self.orig_rect_w, self.orig_rect_h = rect.w, rect.h
        local swapped_w, swapped_h = rect.h, rect.w
        if self.buffer and (self.buffer.w ~= swapped_w or self.buffer.h ~= swapped_h) then
            self.buffer:free()
            self.buffer = nil
        end
        if not self.buffer then
            self.buffer = Blitbuffer.new(swapped_w, swapped_h, self.render_color and Blitbuffer.TYPE_BBRGB32 or nil)
        end
        self._drawn_images_count, self._drawn_images_surface_ratio = self._document:drawCurrentPage(
            self.buffer, self.render_color, Screen.night_mode and self._nightmode_images,
            self._smooth_scaling, Screen.sw_dithering)
        if require("features.vertical.image_page").draw(self, target, x, y, rect.w, rect.h) then return end
        local buffer = self.buffer
        -- 软件夜间屏幕 inverse=1 而页缓冲是 0，blitFrom 对不上会整页退回 Lua 逐像素（约 3 秒）。
        -- 引擎每次整页重画，缓冲可以就地反色（走 C）再对齐标志；Android 整屏送显时才反色，不能预反。
        local match = target:getInverse() == 1 and not os.getenv("IS_ANDROID") and Blitbuffer:getUseCBB()
        buffer:setInverse(0)
        buffer:rotate(-90)
        if match then
            buffer:invertRect(0, 0, buffer:getWidth(), buffer:getHeight())
            buffer:setInverse(1)
        end
        target:blitFrom(buffer, x, y, 0, 0, rect.w, rect.h)
        buffer:setInverse(0)
        buffer:rotate(90)
    end

    local getWord = document.getWordFromPosition
    function document:getWordFromPosition(pos)
        local width = screenWidth(self)
        pos = pos:copy()
        pos.x, pos.y = pos.y, width - pos.x
        local word = getWord(self, pos)
        if word and word.sbox then boxToScreen(width, word.sbox) end
        return word
    end

    local getText = document.getTextFromPositions
    function document:getTextFromPositions(pos0, pos1, do_not_draw_selection)
        if not pos0.copy then return getText(self, pos0, pos1, do_not_draw_selection) end
        local width = screenWidth(self)
        pos0, pos1 = pos0:copy(), pos1:copy()
        pos0.x, pos0.y = pos0.y, width - pos0.x
        pos1.x, pos1.y = pos1.y, width - pos1.x
        return getText(self, pos0, pos1, do_not_draw_selection)
    end

    local getBoxes = document.getScreenBoxesFromPositions
    function document:getScreenBoxesFromPositions(pos0, pos1, get_segments)
        local boxes = getBoxes(self, pos0, pos1, get_segments)
        local width = screenWidth(self)
        for _idx, box in ipairs(boxes or {}) do boxToScreenOnce(width, box) end
        return boxes
    end

    local getImage = document.getImageFromPosition
    function document:getImageFromPosition(pos, want_frames, accept_cre_scalable_image)
        pos = pos:copy()
        pos.x, pos.y = pos.y, screenWidth(self) - pos.x
        return getImage(self, pos, want_frames, accept_cre_scalable_image)
    end

    local getLink = document.getLinkFromPosition
    function document:getLinkFromPosition(pos)
        -- 不一定是 Geom，不能 :copy()
        return getLink(self, { x = pos.y, y = screenWidth(self) - pos.x })
    end

    local getScreenPosition = document.getScreenPositionFromXPointer
    function document:getScreenPositionFromXPointer(xp)
        local y, x = getScreenPosition(self, xp)
        return screenWidth(self) - y, x
    end

    local getPageLinks = document.getPageLinks
    function document:getPageLinks(internal_links_only)
        local links = getPageLinks(self, internal_links_only)
        local width = screenWidth(self)
        for _idx, link in ipairs(links or {}) do
            if not link._moon_vertical then
                link._moon_vertical = true
                for _jdx, segment in ipairs(link.segments or {}) do
                    segment.x0, segment.y0 = width - segment.y0, segment.x0
                    segment.x1, segment.y1 = width - segment.y1, segment.x1
                end
                link.start_x, link.start_y = width - link.start_y, link.start_x
                link.end_x, link.end_y = width - link.end_y, link.end_x
            end
        end
        return links
    end
end

--- 划线：下划线、删除线改画成字列右侧的竖线，其余样式照旧。
---@param view table ReaderView
local function patchHighlight(view)
    local draw = view.drawHighlightRect
    function view:drawHighlightRect(bb, x, y, rect, drawer, color, draw_note_mark)
        if drawer ~= "underscore" and drawer ~= "strikeout" and drawer ~= "squiggly" then
            return draw(self, bb, x, y, rect, drawer, color, draw_note_mark)
        end
        color = color or (drawer == "strikeout" and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_GRAY_4)
        local line_x = drawer == "strikeout" and rect.x + math.floor(rect.w / 2) + 1 or rect.x + rect.w - 12
        if Blitbuffer.isColor8(color) then
            bb:paintRect(line_x, rect.y, Size.line.thick, rect.h, color)
        else
            bb:paintRectRGB32(line_x, rect.y, Size.line.thick, rect.h, color)
        end
    end
end

--- 长按拖选到页角会滚动页面：滚动后选区起点的屏幕 x 变了（横排时是 y），补回 hold_pos.x。
---@param highlight table ReaderHighlight
local function patchHoldPan(highlight)
    local holdPan = highlight.onHoldPan
    function highlight:onHoldPan(arg, ges)
        local document = self.ui.document
        local start = self.selected_text_start_xpointer
        local saved_x = self.hold_pos and self.hold_pos.x
        local x_before
        if self.hold_pos and start then
            local _y, x = document:getScreenPositionFromXPointer(start)
            x_before = x
        end
        local pos_before = document:getCurrentPos()
        local result = holdPan(self, arg, ges)
        if self.hold_pos and x_before and pos_before ~= document:getCurrentPos() then
            local _y, x_after = document:getScreenPositionFromXPointer(start)
            self.hold_pos.x = saved_x - x_before + x_after
        end
        return result
    end
end

--- 只在文档渲染前调用一次。
---@param ui table ReaderUI
function Rotate.install(ui)
    ui.document._moon_vertical = true
    patchDocument(ui.document)
    patchHighlight(ui.view)
    patchHoldPan(ui.highlight)
end

--- 页边距：调用方给的是屏幕方向（含顶栏预留），旋转后屏幕上 / 右 / 下 / 左 = 引擎的 左 / 上 / 右 / 下。
--- 补丁打在类上（顶栏的页边距钩子在 DocSettingsLoad 就捕获了类方法，打实例拦不到它下面），只对带标记的文档生效。
function Rotate.patchMargins()
    local CreDocument = require("document/credocument")
    if CreDocument._moon_vertical_margins then return end
    CreDocument._moon_vertical_margins = true
    local setMargins = CreDocument.setPageMargins
    function CreDocument:setPageMargins(left, top, right, bottom)
        if self._moon_vertical then
            return setMargins(self, top, right, bottom, left)
        end
        return setMargins(self, left, top, right, bottom)
    end
end

return Rotate
