--[[--
网页 / 订阅正文转 UTF-8。声明编码取 BOM > HTTP 头 > XML 声明 / meta。

设备 libc 的 iconv 缺编码就报错。UTF-16 与缺 GBK 模块时走纯 Lua，不把乱码当正文。

@module koplugin.book.utils.charset
--]]

local ffi = require("ffi")

local Charset = {}

ffi.cdef [[
typedef void *iconv_t;
iconv_t iconv_open(const char *tocode, const char *fromcode);
size_t iconv(iconv_t cd, char **inbuf, size_t *inleft, char **outbuf, size_t *outleft);
int iconv_close(iconv_t cd);
]]

local lib

local function utf8Char(cp)
    if cp < 0x800 then return string.char(0xC0 + math.floor(cp / 64), 0x80 + cp % 64) end
    return string.char(0xE0 + math.floor(cp / 4096), 0x80 + math.floor(cp / 64) % 64, 0x80 + cp % 64)
end

--- 码位 → UTF-8。含 ASCII 与增补平面（emoji 等 4 字节）。
local function utf8FromCp(cp)
    if cp < 0x80 then return string.char(cp) end
    if cp < 0x10000 then return utf8Char(cp) end
    return string.char(
        0xF0 + math.floor(cp / 262144),
        0x80 + math.floor(cp / 4096) % 64,
        0x80 + math.floor(cp / 64) % 64,
        0x80 + cp % 64)
end
--- glibc / bionic 在 libc 里；macOS 的在 libiconv。
local function iconvLib()
    if lib == nil then
        lib = false
        if pcall(function() return ffi.C.iconv_open end) then
            lib = ffi.C
        else
            local ok, loaded = pcall(ffi.load, "iconv")
            if ok then lib = loaded end
        end
    end
    return lib
end

--- GB2312 / GBK 都按超集 GB18030 解。
local ALIAS = { gb2312 = "GB18030", gbk = "GB18030", ["gb-2312"] = "GB18030", x_gbk = "GB18030", gb18030 = "GB18030" }

--- 声明的编码名；没声明返回 nil。
---@param body string
---@param content_type string|nil
---@return string|nil
function Charset.detect(body, content_type)
    local head = body:sub(1, 4)
    if head:sub(1, 3) == "\239\187\191" then return "utf-8" end
    if head:sub(1, 2) == "\255\254" or head:sub(1, 2) == "\254\255" then return "utf-16" end
    local name = tostring(content_type or ""):match("[Cc][Hh][Aa][Rr][Ss][Ee][Tt]%s*=%s*[\"']?([%w_%-:]+)")
    if not name then
        local top = body:sub(1, 2048)
        name = top:match("^%s*<%?xml[^>]-encoding%s*=%s*[\"']([%w_%-]+)")
            or top:match("<[Mm][Ee][Tt][Aa][^>]-[Cc][Hh][Aa][Rr][Ss][Ee][Tt]%s*=%s*[\"']?([%w_%-]+)")
    end
    return name and name:lower() or nil
end

--- 整段转 UTF-8，坏字节跳过。
---@param body string
---@param from string iconv 编码名
---@return string|nil
local function convert(body, from)
    local iconv = iconvLib()
    if not iconv then return nil end
    local cd = iconv.iconv_open("UTF-8", from)
    if tonumber(ffi.cast("intptr_t", cd)) == -1 then return nil end
    cd = ffi.gc(cd, iconv.iconv_close)
    local n = #body
    -- 任何常见编码转 UTF-8 最多 3 倍。
    local cap = n * 3 + 16
    local inbuf, outbuf = ffi.new("char[?]", n + 1), ffi.new("char[?]", cap)
    ffi.copy(inbuf, body, n)
    local inp, inleft = ffi.new("char*[1]", inbuf), ffi.new("size_t[1]", n)
    local outp, outleft = ffi.new("char*[1]", outbuf), ffi.new("size_t[1]", cap)
    local failed = ffi.cast("size_t", -1)
    while inleft[0] > 0 do
        if iconv.iconv(cd, inp, inleft, outp, outleft) ~= failed then break end
        inp[0], inleft[0] = inp[0] + 1, inleft[0] - 1
    end
    iconv.iconv(cd, nil, nil, outp, outleft)
    ffi.gc(cd, nil)
    iconv.iconv_close(cd)
    return ffi.string(outbuf, cap - tonumber(outleft[0]))
end

local GBK_PATH = debug.getinfo(1, "S").source:match("^@(.*)/[^/]+$") .. "/gbk.bin"
local gbk_table

--- GBK 双字节 → UCS-2 表（lead 0x81-0xFE × trail 0x40-0xFE，小端，0 = 无映射），按需读入。
local function gbkTable()
    if gbk_table == nil then
        local f = io.open(GBK_PATH, "rb")
        gbk_table = f and f:read("*a") or false
        if f then f:close() end
    end
    return gbk_table
end

--- 设备 libc 没有 GBK 的 iconv 模块时的纯 Lua 兜底；4 字节 GB18030 与无映射字节跳过。
---@param body string
---@return string|nil
local ok_codec_cs, Codec_cs = pcall(require, "native.codec")
if not ok_codec_cs then Codec_cs = nil end

function Charset.gbkToUtf8(body)
    local map = gbkTable()
    if not map then return nil end
    if Codec_cs then
        local r = Codec_cs.gbkToUtf8(body, map)
        if r ~= nil then return r end
    end
    local out, n, i, len = {}, 0, 1, #body
    while i <= len do
        local b = body:byte(i)
        if b < 0x80 then
            local j = i
            while j < len and body:byte(j + 1) < 0x80 do j = j + 1 end
            n = n + 1
            out[n] = body:sub(i, j)
            i = j + 1
        else
            local t = body:byte(i + 1)
            if b >= 0x81 and b <= 0xFE and t and t >= 0x40 and t <= 0xFE and t ~= 0x7F then
                local pos = ((b - 0x81) * 191 + (t - 0x40)) * 2 + 1
                local cp = map:byte(pos) + map:byte(pos + 1) * 256
                if cp > 0 then
                    n = n + 1
                    out[n] = utf8Char(cp)
                end
                i = i + 2
            else
                i = i + 1
            end
        end
    end
    return table.concat(out)
end

--- UTF-16 → UTF-8。有 BOM 以 BOM 定端序；没有 BOM 时只接受显式的 utf-16le / utf-16be。
--- 不走 iconv：设备 libc 经常没有这个模块，而 convert 遇错跳 1 字节会把双字节流错位。
--- NUL、孤立代理、半个码元丢掉。
---@param body string
---@param name string|nil detect 得到的编码名
---@return string|nil
function Charset.utf16ToUtf8(body, name)
    local b1, b2 = body:byte(1, 2)
    local le, i
    if b1 == 0xFF and b2 == 0xFE then
        le, i = true, 3
    elseif b1 == 0xFE and b2 == 0xFF then
        le, i = false, 3
    elseif name == "utf-16le" then
        le, i = true, 1
    elseif name == "utf-16be" then
        le, i = false, 1
    else
        return nil
    end
    local out, n, chunks, cn, len = {}, 0, {}, 0, #body
    local function emit(s)
        n = n + 1
        out[n] = s
        if n < 4096 then return end
        cn = cn + 1
        chunks[cn] = table.concat(out)
        out, n = {}, 0
    end
    local function unit(pos)
        local x, y = body:byte(pos, pos + 1)
        if not y then return nil end
        if le then return x + y * 256 end
        return y + x * 256
    end
    while i + 1 <= len do
        local u = unit(i)
        i = i + 2
        local cp
        if u < 0xD800 or u > 0xDFFF then
            cp = u
        elseif u <= 0xDBFF then
            local low = unit(i)
            if low and low >= 0xDC00 and low <= 0xDFFF then
                cp = 0x10000 + (u - 0xD800) * 0x400 + (low - 0xDC00)
                i = i + 2
            end
        end
        if cp and cp > 0 and cp <= 0x10FFFF then emit(utf8FromCp(cp)) end
    end
    if n > 0 then
        cn = cn + 1
        chunks[cn] = table.concat(out)
    end
    return table.concat(chunks)
end

--- 转成 UTF-8（去 BOM）。UTF-8 / ASCII / 没声明的原样返回；转不了返回 nil 与编码名。
---@param body string
---@param content_type string|nil HTTP Content-Type
---@return string|nil text
---@return string|nil charset 转不了的编码名
function Charset.toUtf8(body, content_type)
    local name = Charset.detect(body, content_type)
    if not name or name == "utf-8" or name == "utf8" or name == "us-ascii" or name == "ascii" then
        return (body:gsub("^\239\187\191", ""))
    end
    if name == "utf-16" or name == "utf-16le" or name == "utf-16be" then
        local text = Charset.utf16ToUtf8(body, name)
        if text and text ~= "" then return text end
        return nil, name
    end
    local iconv_name = ALIAS[name] or name
    local text = convert(body, iconv_name)
    if not text and iconv_name == "GB18030" then text = Charset.gbkToUtf8(body) end
    if not text then return nil, name end
    return text
end

return Charset
