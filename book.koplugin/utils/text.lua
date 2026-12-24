--[[--
文字处理工具：trim / 斜杠修剪 / 路径包含判定 / BOM 与换行规范化 / XML 转义与实体解码 / HTML 转纯文本 / URL 与 form 编码 / 纯文本段落化。

纯 Lua，零 KOReader 依赖（离线测试直接 require）。

@module koplugin.book.utils.text
--]]

local ok_codec, Codec = pcall(require, "native.codec")
if not ok_codec then Codec = nil end

local Text = {}

--- 去首尾空白；nil 视为空字符串。
---@return string
function Text.trim(s)
    return (tostring(s or ""):match("^%s*(.-)%s*$"))
end

--- 只去尾部空白（保留行首缩进的场景用）。
---@return string
function Text.rtrim(s)
    return (tostring(s or ""):match("^(.-)%s*$"))
end

--- 去除全部空白（URL / 令牌等配置值里的粘贴残渣）。
---@return string
function Text.stripWhitespace(s)
    return (tostring(s or ""):gsub("%s+", ""))
end

--- 去首尾斜杠。
---@return string
function Text.trimSlashes(s)
    return (tostring(s or ""):gsub("^/+", ""):gsub("/+$", ""))
end

--- 只去尾部斜杠。
---@return string
function Text.rtrimSlashes(s)
    return (tostring(s or ""):gsub("/+$", ""))
end

--- 路径末段（/ 与 \ 都算分隔符）；没有分隔符时原样返回。
---@param path string
---@return string
function Text.basename(path)
    return path:match("([^/\\]+)$") or path
end

--- path 是否等于 root 或位于 root 之内（纯字符串前缀判定，不做 realpath；root="/" 恒真）。
---@param root string
---@param path string
---@return boolean
function Text.pathContains(root, path)
    if root == "/" then
        return path:sub(1, 1) == "/"
    end
    return path == root or path:sub(1, #root + 1) == root .. "/"
end

--- 去 UTF-8 BOM。
---@return string
function Text.stripBom(s)
    return (tostring(s or ""):gsub("^\239\187\191", ""))
end

--- 是否为有效 UTF-8 字节序列。
---@param s string|nil
---@return boolean
function Text.isValidUtf8(s)
    s = tostring(s or "")
    if Codec then
        local r = Codec.isValidUtf8(s)
        if r ~= nil then return r end
    end
    local i, n = 1, #s
    --- 指定位置是否为 UTF-8 续字节（0x80..0xBF）。
    ---@param pos integer 字节下标，越界算 false
    ---@return boolean
    local function continuation(pos)
        local b = string.byte(s, pos)
        return b and b >= 0x80 and b <= 0xBF
    end
    while i <= n do
        local b = string.byte(s, i)
        if b < 0x80 then
            i = i + 1
        elseif b >= 0xC2 and b <= 0xDF and continuation(i + 1) then
            i = i + 2
        elseif b == 0xE0 and continuation(i + 1) and string.byte(s, i + 1) >= 0xA0
            and continuation(i + 2) then
            i = i + 3
        elseif b >= 0xE1 and b <= 0xEC and continuation(i + 1) and continuation(i + 2) then
            i = i + 3
        elseif b == 0xED and continuation(i + 1) and string.byte(s, i + 1) <= 0x9F
            and continuation(i + 2) then
            i = i + 3
        elseif b >= 0xEE and b <= 0xEF and continuation(i + 1) and continuation(i + 2) then
            i = i + 3
        elseif b == 0xF0 and continuation(i + 1) and string.byte(s, i + 1) >= 0x90
            and continuation(i + 2) and continuation(i + 3) then
            i = i + 4
        elseif b >= 0xF1 and b <= 0xF3 and continuation(i + 1) and continuation(i + 2) and continuation(i + 3) then
            i = i + 4
        elseif b == 0xF4 and continuation(i + 1) and string.byte(s, i + 1) <= 0x8F
            and continuation(i + 2) and continuation(i + 3) then
            i = i + 4
        else
            return false
        end
    end
    return true
end

--- 按字节上限截取 UTF-8 字符串，不切断多字节字符。
---@param max_bytes number
---@return string
function Text.truncateUtf8(s, max_bytes)
    s = tostring(s or "")
    max_bytes = math.max(0, math.floor(tonumber(max_bytes) or 0))
    if #s <= max_bytes then
        return s
    end
    local last = max_bytes
    while last > 0 do
        local b = string.byte(s, last)
        if not b or b < 0x80 or b >= 0xC0 then
            break
        end
        last = last - 1
    end
    if last == 0 then
        return ""
    end
    local lead = string.byte(s, last)
    local width = lead < 0x80 and 1
        or (lead >= 0xC2 and lead <= 0xDF and 2)
        or (lead >= 0xE0 and lead <= 0xEF and 3)
        or (lead >= 0xF0 and lead <= 0xF4 and 4)
        or 1
    if last + width - 1 > max_bytes then
        last = last - 1
    else
        last = max_bytes
    end
    return s:sub(1, last)
end

--- 换行符规范化：\r\n / \r → \n。
---@return string
function Text.normalizeNewlines(s)
    s = tostring(s or "")
    if Codec then
        local r = Codec.normalizeNewlines(s)
        if r ~= nil then return r end
    end
    return (s:gsub("\r\n", "\n"):gsub("\r", "\n"))
end

--- XML/HTML 特殊字符转义（& < > "）。
---@return string
function Text.xmlEscape(s)
    s = tostring(s or "")
    if Codec then
        local r = Codec.xmlEscape(s)
        if r ~= nil then return r end
    end
    return (s
        :gsub("&", "&amp;")
        :gsub("<", "&lt;")
        :gsub(">", "&gt;")
        :gsub('"', "&quot;"))
end

--- Unicode 码点 → UTF-8 字符串；超范围返回空串。
---@param cp number
---@return string
local function utf8char(cp)
    -- NUL 会截断字符串，代理区不是合法字符：都丢掉。
    if cp == 0 or (cp >= 0xD800 and cp < 0xE000) then
        return ""
    elseif cp < 0x80 then
        return string.char(cp)
    elseif cp < 0x800 then
        return string.char(0xC0 + math.floor(cp / 0x40), 0x80 + cp % 0x40)
    elseif cp < 0x10000 then
        return string.char(
            0xE0 + math.floor(cp / 0x1000),
            0x80 + math.floor(cp / 0x40) % 0x40,
            0x80 + cp % 0x40)
    elseif cp < 0x110000 then
        return string.char(
            0xF0 + math.floor(cp / 0x40000),
            0x80 + math.floor(cp / 0x1000) % 0x40,
            0x80 + math.floor(cp / 0x40) % 0x40,
            0x80 + cp % 0x40)
    end
    return ""
end
Text.utf8char = utf8char

--- 匹配一个 UTF-8 字符的 Lua pattern（`gmatch` 逐字、`"^" .. UTF8_CHAR` 取首字、`:rep(n)` 取前 n 字）。
Text.UTF8_CHAR = "[%z\1-\127\194-\244][\128-\191]*"

--- UTF-8 字符数（数非续字节；孤立的续字节不计）。
---@param s string
---@return integer
function Text.len(s)
    local _stripped, count = s:gsub("[^\128-\191]", "")
    return count
end

local MONTHS = { jan = 1, feb = 2, mar = 3, apr = 4, may = 5, jun = 6,
    jul = 7, aug = 8, sep = 9, oct = 10, nov = 11, dec = 12 }

--- HTTP 日期（RFC 1123 / 850 的日月年时分秒顺序；asctime 月在日前，不认）→ UTC epoch，纯算术不碰本地时区。
--- "Wed, 21 Oct 2015 07:28:00 GMT" → 1445412480。认不出返回 nil。
---@param text string
---@return number|nil
function Text.parseHttpDate(text)
    local day, mon, year, h, m, s = text:match("(%d+)[%s%-]+(%a+)[%s%-]+(%d+)%s+(%d+):(%d+):(%d+)")
    mon = mon and MONTHS[mon:sub(1, 3):lower()]
    if not mon then return nil end
    year = tonumber(year)
    if year < 70 then year = year + 2000 elseif year < 100 then year = year + 1900 end
    -- days-from-civil
    local y = mon <= 2 and year - 1 or year
    local era = math.floor(y / 400)
    local yoe = y - era * 400
    local doy = math.floor((153 * (mon + (mon > 2 and -3 or 9)) + 2) / 5) + tonumber(day) - 1
    local doe = yoe * 365 + math.floor(yoe / 4) - math.floor(yoe / 100) + doy
    local days = era * 146097 + doe - 719468
    return days * 86400 + tonumber(h) * 3600 + tonumber(m) * 60 + tonumber(s)
end

--- 按 UTF-8 字符切成数组。
---@param s string
---@return string[]
function Text.chars(s)
    local out = {}
    for ch in s:gmatch(Text.UTF8_CHAR) do out[#out + 1] = ch end
    return out
end

--- 去掉 KOReader 字体画不出的 emoji（只会成空白方块）：U+1F000–1FFFF 图形（含肤色、区旗字母）、
--- 标签字符 U+E0020–E007F、变体选择符 FE0E/FE0F、零宽连接 200D、键帽 20E3。
--- ★ ✓ ♥ 这类 U+2000–2BFF 符号字体里有，保留。不改空白，HTML 片段也能直接用；别用于按原文匹配的字符串。
---@param s string|nil
---@return string|nil
function Text.stripEmoji(s)
    if type(s) ~= "string" or s == "" then return s end
    return (s:gsub("\240\159[\128-\191][\128-\191]", "")
        :gsub("\243\160[\128-\129][\128-\191]", "")
        :gsub("\239\184[\142\143]", "")
        :gsub("\226\128\141", "")
        :gsub("\226\131\163", ""))
end

-- 常见 HTML 命名实体（RSS 正文里常见；XML 只有前五个）。
local NAMED_ENTITIES = {
    lt = "<", gt = ">", quot = '"', apos = "'", amp = "&",
    nbsp = "\194\160", ensp = "\226\128\130", emsp = "\226\128\131", thinsp = "\226\128\137",
    ndash = "\226\128\147", mdash = "\226\128\148", hellip = "\226\128\166", middot = "\194\183",
    lsquo = "\226\128\152", rsquo = "\226\128\153", ldquo = "\226\128\156", rdquo = "\226\128\157",
    laquo = "\194\171", raquo = "\194\187", bull = "\226\128\162", copy = "\194\169",
    reg = "\194\174", trade = "\226\132\162", deg = "\194\176", times = "\195\151",
    divide = "\195\183", yen = "\194\165", euro = "\226\130\172", pound = "\194\163",
    cent = "\194\162", sect = "\194\167", para = "\194\182", plusmn = "\194\177",
    larr = "\226\134\144", rarr = "\226\134\146", uarr = "\226\134\145", darr = "\226\134\147",
    zwj = "\226\128\141", zwnj = "\226\128\140",
}

--- XML/HTML 实体解码：命名实体（NAMED_ENTITIES）+ 十/十六进制数字实体，一趟扫描（&amp;lt; 只解一层），未知实体原样保留。
---@return string
function Text.xmlDecode(s)
    return (tostring(s or ""):gsub("&(#?[%w]+);", function(name)
        local named = NAMED_ENTITIES[name]
        if named then return named end
        local hex = name:match("^#[xX](%x+)$")
        if hex then return utf8char(tonumber(hex, 16) or 0) end
        local dec = name:match("^#(%d+)$")
        if dec then return utf8char(tonumber(dec) or 0) end
        return nil
    end))
end

local BLOCK_TAGS = {
    br = true, p = true, div = true, li = true, tr = true, blockquote = true,
    h1 = true, h2 = true, h3 = true, h4 = true, h5 = true, h6 = true,
}

--- 去 CDATA 外壳、注释、script/style 整块；块级标签换成换行，其余标签换成空格。
---@param s string
---@return string
local function dropTags(s)
    return (s:gsub("<!%[CDATA%[(.-)%]%]>", "%1")
        :gsub("<!%-%-.-%-%->", " ")
        :gsub("<[sS][cC][rR][iI][pP][tT].-</[sS][cC][rR][iI][pP][tT]%s*>", " ")
        :gsub("<[sS][tT][yY][lL][eE].-</[sS][tT][yY][lL][eE]%s*>", " ")
        :gsub("<%s*/?%s*(%w*)[^>]*>", function(name)
            return BLOCK_TAGS[name:lower()] and "\n" or " "
        end))
end

--- HTML → 纯文本：剥标签（块级标签与原有换行保留为分段）、解码实体（含 &nbsp;），实体里转义过的 HTML 再剥一层；
--- 每行折叠空白并去首尾空白，丢弃空行。
---@param s string|nil
---@return string
function Text.stripHtml(s)
    s = Text.xmlDecode(dropTags(Text.normalizeNewlines(s))):gsub("\194\160", " ")
    local lines = {}
    for line in dropTags(s):gmatch("[^\n]+") do
        line = Text.trim((line:gsub("%s+", " ")))
        if line ~= "" then
            lines[#lines + 1] = line
        end
    end
    return table.concat(lines, "\n")
end

--- URL 编码（RFC 3986 unreserved 保留，其余 %XX 大写）。
---@return string
function Text.urlEncode(value)
    return (tostring(value):gsub("([^%w%-_%.~])", function(c)
        return string.format("%%%02X", string.byte(c))
    end))
end

--- 只转义 URL 里不合法的字节（非 ASCII、空格、控制字符），已有的 %XX 与分隔符原样保留。
--- 正文里的图片地址常带未编码的中文文件名，HTTP 客户端会拒绝。
---@param url string
---@return string
function Text.escapeUrl(url)
    return (url:gsub("[^\33-\126]", function(c)
        return string.format("%%%02X", string.byte(c))
    end))
end

--- 相对引用按 base 解析为绝对 URL（RFC 3986：//、/、?、#、相对路径及 ./ ../）。
---@param base string|nil 当前文档 URL
---@param ref string|nil
---@return string|nil
function Text.absoluteUrl(base, ref)
    if type(ref) ~= "string" or ref == "" then return nil end
    if ref:match("^%a[%w+.-]*:") then return ref end
    local scheme, authority, path = tostring(base or ""):match("^(%a[%w+.-]*)://([^/?#]*)([^?#]*)")
    if not scheme then return nil end
    if ref:sub(1, 2) == "//" then return scheme .. ":" .. ref end
    local origin = scheme .. "://" .. authority
    local lead = ref:sub(1, 1)
    if lead == "#" then return base:match("^[^#]*") .. ref end
    if lead == "?" then return origin .. path .. ref end
    local merged = lead == "/" and ref or ((path:match("^(.*/)") or "/") .. ref)
    local rel, tail = merged:match("^([^?#]*)(.*)$")
    -- 没有 . / .. 段就原样拼：路径里的 `//` 有意义（镜像代理 `/https://host/...`）。
    if not rel:find("/%.%.?/") and not rel:match("/%.%.?$") then return origin .. rel .. tail end
    local segs = {}
    for seg in rel:gmatch("[^/]+") do
        if seg == ".." then
            segs[#segs] = nil
        elseif seg ~= "." then
            segs[#segs + 1] = seg
        end
    end
    local out = "/" .. table.concat(segs, "/")
    if #segs > 0 and (rel:sub(-1) == "/" or rel:match("/%.%.?$")) then out = out .. "/" end
    return origin .. out .. tail
end

--- URL 解码（%XX 解码，+ → 空格，form 语义）。
---@param s string|nil
---@return string|nil
function Text.urlDecode(s)
    if type(s) ~= "string" then
        return s
    end
    s = s:gsub("%+", " ")
    return (s:gsub("%%(%x%x)", function(h)
        return string.char(tonumber(h, 16))
    end))
end

--- 表 → application/x-www-form-urlencoded（键排序、跳过 nil 值、键值均 urlEncode）。
---@param tbl table|nil
---@return string
function Text.formEncode(tbl)
    local form = tbl or {}
    local keys = {}
    for k in pairs(form) do
        keys[#keys + 1] = k
    end
    table.sort(keys, function(a, b)
        return tostring(a) < tostring(b)
    end)
    local parts = {}
    for _idx, k in ipairs(keys) do
        local v = form[k]
        if v ~= nil then
            parts[#parts + 1] = Text.urlEncode(k) .. "=" .. Text.urlEncode(v)
        end
    end
    return table.concat(parts, "&")
end

--- 粗判是否已是 HTML 片段/文档。
---@param s string|nil
---@return boolean
function Text.looksLikeHtml(s)
    if type(s) ~= "string" then
        return false
    end
    local head = s:sub(1, 256):lower()
    return head:find("<html", 1, true) ~= nil
        or head:find("<!doctype", 1, true) ~= nil
        or head:find("<p", 1, true) ~= nil
        or head:find("<div", 1, true) ~= nil
        or head:find("<img", 1, true) ~= nil
        or head:find("<h%d") ~= nil
end

--- HTML 是否仍含未内联的远程 http(s) 图片 src。
---@param s string|nil
---@return boolean
function Text.hasRemoteImageSrc(s)
    if type(s) ~= "string" then
        return false
    end
    local lower = s:lower()
    return lower:find([[src%s*=%s*["']%s*https?://]]) ~= nil
        or lower:find([[src%s*=%s*["']%s*//]]) ~= nil
end

--- 流式检查文件是否含远程图片；空文件或打不开返回 nil。
---@param path string
---@return boolean|nil
function Text.hasRemoteImageSrcInFile(path)
    local file = io.open(path, "rb")
    if not file then return nil end
    local carry = ""
    local saw_data = false
    while true do
        local chunk = file:read(64 * 1024)
        if not chunk then break end
        saw_data = true
        local scan = carry .. chunk
        if Text.hasRemoteImageSrc(scan) then
            file:close()
            return true
        end
        carry = scan:sub(-256)
    end
    file:close()
    if not saw_data then return nil end
    return false
end

--- 抽取多个拼接 HTML 文档里的全部 <body> 内容。
-- 微信读书章节可能解码成多个连续 XHTML，首个 body 常是标题壳，正文在后续 body。
---@param s string|nil
---@return string
function Text.htmlBodyFragment(s)
    s = tostring(s or "")
    local bodies = {}
    local remaining = s
    while remaining ~= "" do
        local body_start = remaining:find("<body", 1, true)
        if not body_start then
            break
        end
        local body_open_end = remaining:find(">", body_start, true)
        if not body_open_end then
            break
        end
        local body_close = remaining:find("</body>", body_open_end, true)
        if not body_close then
            bodies[#bodies + 1] = remaining:sub(body_open_end + 1)
            break
        end
        bodies[#bodies + 1] = remaining:sub(body_open_end + 1, body_close - 1)
        remaining = remaining:sub(body_close + 7)
    end
    if #bodies > 0 then
        return table.concat(bodies, "\n")
    end
    s = s:gsub("<%?xml[^>]*>", "")
    s = s:gsub("<!DOCTYPE[^>]*>", "")
    return s
end

--- Base64 编码（标准字母表，输入按字节处理）。
---@param data string|nil
---@return string
local crypto_native_mod
local function cryptoNative()
    if crypto_native_mod == nil then
        local ok, m = pcall(require, "crypto.native")
        crypto_native_mod = (ok and m) or false
    end
    return crypto_native_mod or nil
end

function Text.base64Encode(data)
    data = tostring(data or "")
    if data == "" then
        return ""
    end
    local cn = cryptoNative()
    if cn then
        local r = cn.base64Encode(data)
        if r ~= nil then return r end
    end
    local alpha = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
    local out = {}
    for i = 1, #data, 3 do
        local a, b, c = data:byte(i, i + 2)
        b, c = b or 0, c or 0
        local n = a * 65536 + b * 256 + c
        out[#out + 1] = alpha:sub(math.floor(n / 262144) % 64 + 1, math.floor(n / 262144) % 64 + 1)
        out[#out + 1] = alpha:sub(math.floor(n / 4096) % 64 + 1, math.floor(n / 4096) % 64 + 1)
        if i + 1 > #data then
            out[#out + 1] = "="
            out[#out + 1] = "="
        elseif i + 2 > #data then
            out[#out + 1] = alpha:sub(math.floor(n / 64) % 64 + 1, math.floor(n / 64) % 64 + 1)
            out[#out + 1] = "="
        else
            out[#out + 1] = alpha:sub(math.floor(n / 64) % 64 + 1, math.floor(n / 64) % 64 + 1)
            out[#out + 1] = alpha:sub(n % 64 + 1, n % 64 + 1)
        end
    end
    return table.concat(out)
end

local B64_VAL = {}
do
    local alpha = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
    for i = 1, #alpha do B64_VAL[alpha:byte(i)] = i - 1 end
    B64_VAL[("-"):byte()], B64_VAL[("_"):byte()] = 62, 63
end

--- Base64 解码（容忍 URL-safe 字符、缺失填充、换行与其它非字母表字符）。
---@param data string|nil
---@return string
function Text.base64Decode(data)
    data = tostring(data or "")
    if data == "" then return "" end
    local cn = cryptoNative()
    if cn then
        local r = cn.base64Decode(data)
        if r ~= nil then return r end
    end
    local out, acc, bits = {}, 0, 0
    for i = 1, #data do
        local v = B64_VAL[data:byte(i)]
        if v then
            acc, bits = acc * 64 + v, bits + 6
            if bits >= 8 then
                bits = bits - 8
                out[#out + 1] = string.char(math.floor(acc / 2 ^ bits) % 256)
                acc = acc % 2 ^ bits
            end
        end
    end
    return table.concat(out)
end

--- 剥掉每行行首的排版缩进（ASCII 空白、全角空格 U+3000、不换行空格 U+00A0），并规范化换行。
--- 章节模板已用 CSS text-indent 统一首行缩进，正文自带的缩进会叠加成双倍。
---@param text string|nil
---@return string
local function stripLineIndent(text)
    return (Text.normalizeNewlines(text):gsub("[^\n]+", function(line)
        local i = 1
        while true do
            local b = line:byte(i)
            if b == 32 or b == 9 then
                i = i + 1
            elseif line:sub(i, i + 2) == "\227\128\128" then
                i = i + 3
            elseif line:sub(i, i + 1) == "\194\160" then
                i = i + 2
            else
                return line:sub(i)
            end
        end
    end))
end

--- 纯文本按行包成 <p> 段落（规范化换行；行尾空白剥除；空行跳过；内容转义）。
---@param text string|nil
---@return string
function Text.textToBody(text)
    text = stripLineIndent(text)
    local parts = {}
    for line in (text .. "\n"):gmatch("(.-)\n") do
        line = Text.rtrim(line)
        if line ~= "" then
            parts[#parts + 1] = "<p>" .. Text.xmlEscape(line) .. "</p>"
        end
    end
    return table.concat(parts, "\n")
end

--- 纯文本章节 → 带章名的 HTML。
---@param title string
---@param text string
---@return string
function Text.chapterHtml(title, text)
    return "<h1>" .. Text.xmlEscape(title) .. "</h1>\n" .. Text.textToBody(text)
end


--- 是否为 sha256 十六进制串（64 位）。下载清单来自网络，用它校验哈希字段。
---@param value any
---@return boolean
function Text.isSha256(value)
    return type(value) == "string" and #value == 64 and value:match("^%x+$") ~= nil
end

--- 字节数显示为 MB，保留一位小数（如 "1.5 MB"）。
---@param bytes number|nil
---@return string
function Text.megabytes(bytes)
    return string.format("%.1f MB", (tonumber(bytes) or 0) / 1048576)
end

return Text
