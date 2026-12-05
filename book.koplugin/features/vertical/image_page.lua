--[[--
竖排下的整页图片：整页只有一张图（封面、插图页）时旋转缓冲区会让图片躺倒，改成直接画原图。
引擎里取不到页内图片的位置，只能解析本页 HTML 的 img 地址再从书里读文件；封面走 manifest。

@module koplugin.book.features.vertical.image_page
--]]

local Blitbuffer = require("ffi/blitbuffer")
local RenderImage = require("ui/renderimage")
local Screen = require("device").screen

local ImagePage = {}

--- 超过这个比例的页面面积是图片才算图片页。
local IMAGE_RATIO = 0.3

--- 本页是否有文字（按页首 xpointer 缓存）。
local has_text = {}

---@param document table
---@return boolean
local function pageHasText(document)
    local from = document:getXPointer()
    if not from then return true end
    if has_text[from] == nil then
        local page = document:getCurrentPage()
        local to = document:getPageXPointer(page + 1) or document:getPageXPointer(page)
        local text = to and document:getTextFromXPointers(from, to, false)
        has_text[from] = to == nil or (text ~= nil and text:match("%S") ~= nil)
    end
    return has_text[from]
end

---@param document table
---@param path string
---@return table|nil
local function loadImage(document, path)
    local candidates = { path, path:sub(1, 1) == "/" and path:sub(2) or "/" .. path }
    local stripped = path:gsub("%.%./", "")
    if stripped ~= path then candidates[#candidates + 1] = stripped end
    for _idx, candidate in ipairs(candidates) do
        local ok, data = pcall(document.getDocumentFileContent, document, candidate)
        if ok and data and #data > 100 then
            local image = RenderImage:renderImageData(data, #data, false)
            if image then return image end
        end
    end
end

--- 本页最大的一张图。
---@param document table
---@return table|nil
local function pageImage(document)
    if document:getCurrentPage() == 1 then
        local ok, cover = pcall(document.getCoverPageImage, document)
        if ok and cover then return cover end
    end
    local from = document:getXPointer()
    local page = document:getCurrentPage()
    local to = document:getPageXPointer(page + 1) or document:getPageXPointer(page)
    if not (from and to) then return nil end
    local ok, html = pcall(document.getHTMLFromXPointers, document, from, to, 0, false)
    html = ok and html and html:match("<DocFragment.-</DocFragment>") or ""
    local best, best_size = nil, 0
    local function consider(path)
        local image = loadImage(document, path)
        if not image then return end
        local size = image:getWidth() * image:getHeight()
        if size > best_size then
            if best then best:free() end
            best, best_size = image, size
        else
            image:free()
        end
    end
    for src in html:gmatch("<img[^>]-src%s*=%s*[\"']([^\"']+)[\"']") do consider(src) end
    for href in html:gmatch("<image[^>]-href%s*=%s*[\"']([^\"']+)[\"']") do consider(href) end
    return best
end

--- 当前页是整页图片时直接画上并返回 true。
---@param document table CreDocument（已按竖排改写）
---@param target table 目标缓冲区
---@param x integer
---@param y integer
---@param width integer 屏幕宽
---@param height integer 屏幕高
---@return boolean
function ImagePage.draw(document, target, x, y, width, height)
    if not ((document._drawn_images_count or 0) > 0 and (document._drawn_images_surface_ratio or 0) > IMAGE_RATIO)
        or pageHasText(document) then
        return false
    end
    local image = pageImage(document)
    if not image then return false end
    local iw, ih = image:getWidth(), image:getHeight()
    local scale = math.min(width / iw, height / ih)
    local draw_w, draw_h = math.max(1, math.floor(iw * scale)), math.max(1, math.floor(ih * scale))
    local scaled = (iw ~= draw_w or ih ~= draw_h) and image:scale(draw_w, draw_h) or image
    target:paintRect(x, y, width, height, Blitbuffer.COLOR_WHITE)
    -- 先合成到不透明白底上，带透明度的图直接贴会整块消失
    local composed = Blitbuffer.new(draw_w, draw_h, Screen.bb:getType())
    composed:fill(Blitbuffer.COLOR_WHITE)
    composed:pmulalphablitFrom(scaled, 0, 0, 0, 0, draw_w, draw_h)
    target:blitFrom(composed, x + math.floor((width - draw_w) / 2), y + math.floor((height - draw_h) / 2),
        0, 0, draw_w, draw_h)
    composed:free()
    if scaled ~= image then scaled:free() end
    image:free()
    return true
end

return ImagePage
