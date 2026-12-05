--[[--
仿生阅读标记：把正文文本节点里每个词的词首包进粗体标签。纯字符串处理，子进程里跑。

英文按词长加粗词首（1–2 字母 1 个，3–5 个 2 个，6 个以上 4 个，常见虚词只加粗 1 个）；
中文没有词界，每段连续汉字只加粗首字。脚本、样式、预格式化文本、元数据不碰。

@module koplugin.book.features.bionic.markup
--]]

local Markup = {}

local SKIP = {
    script = true, style = true, pre = true, head = true, title = true,
    code = true, description = true, binary = true, svg = true,
}

local FUNCTION_WORDS = {}
for word in ([[the and in on at by with about against between into through during before after above below
to from up down over under again further then once here there when where why how all any both each few
more most other some of a an or but for is are was were be as it its this that]]):gmatch("%a+") do
    FUNCTION_WORDS[word] = true
end

---@param word string
---@return integer
local function boldLength(word)
    local len = #word
    if len <= 2 or FUNCTION_WORDS[word:lower()] then return 1 end
    if len <= 5 then return 2 end
    return 4
end

---@param byte integer|nil
---@return boolean
local function isHan(byte)
    return byte ~= nil and byte >= 228 and byte <= 233
end

--- 一段不含标签和实体的文字。
---@param seg string
---@param tag string
---@return string
local function boldSegment(seg, tag)
    local open, close = "<" .. tag .. ">", "</" .. tag .. ">"
    local out, i, n = {}, 1, #seg
    while i <= n do
        local word = seg:match("^%a+", i)
        if word then
            local k = boldLength(word)
            out[#out + 1] = open .. word:sub(1, k) .. close .. word:sub(k + 1)
            i = i + #word
        elseif isHan(seg:byte(i)) and i + 2 <= n then
            local j = i
            while isHan(seg:byte(j)) and j + 2 <= n do j = j + 3 end
            out[#out + 1] = open .. seg:sub(i, i + 2) .. close .. seg:sub(i + 3, j - 1)
            i = j
        else
            out[#out + 1] = seg:sub(i, i)
            i = i + 1
        end
    end
    return table.concat(out)
end

--- 一个文本节点：实体（&amp; &#x4e00;）原样保留，其余按段处理。
---@param text string
---@param tag string
---@return string
local function boldText(text, tag)
    if not text:find("%S") then return text end
    local out, i = {}, 1
    while true do
        local s, e = text:find("&#?%w+;", i)
        if not s then break end
        out[#out + 1] = boldSegment(text:sub(i, s - 1), tag)
        out[#out + 1] = text:sub(s, e)
        i = e + 1
    end
    out[#out + 1] = boldSegment(text:sub(i), tag)
    return table.concat(out)
end

--- 给一份 XHTML / HTML / FB2 的所有正文文字加粗词首。
---@param html string
---@param tag string|nil 粗体标签，缺省 b（FB2 用 strong）
---@return string
function Markup.apply(html, tag)
    tag = tag or "b"
    local out, pos, skip = {}, 1, 0
    while pos <= #html do
        local lt = html:find("<", pos, true)
        if not lt then
            out[#out + 1] = skip == 0 and boldText(html:sub(pos), tag) or html:sub(pos)
            break
        end
        local text = html:sub(pos, lt - 1)
        out[#out + 1] = skip == 0 and boldText(text, tag) or text
        local close
        if html:sub(lt, lt + 3) == "<!--" then
            local _s, e = html:find("-->", lt + 4, true)
            close = e or #html
        elseif html:sub(lt, lt + 8) == "<![CDATA[" then
            local _s, e = html:find("]]>", lt + 9, true)
            close = e or #html
        else
            close = html:find(">", lt, true) or #html
            local slash, name = html:sub(lt, close):match("^<(/?)([%w:]+)")
            if name and SKIP[name:lower()] and html:sub(close - 1, close - 1) ~= "/" then
                skip = math.max(0, skip + (slash == "/" and -1 or 1))
            end
        end
        out[#out + 1] = html:sub(lt, close)
        pos = close + 1
    end
    return table.concat(out)
end

return Markup
