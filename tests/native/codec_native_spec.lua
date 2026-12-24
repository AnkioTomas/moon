--[[--
libmoon_codec 原生加速模块全量校验：
  1. 流式 inflate（raw / zlib / gzip / auto、多 MB 流式、截断、坏流、重入、Tier 3 路由）
  2. JPEG MCU 无损条带切分（原生 C vs 纯 Lua 逐字节一致 + 畸形/渐进拒收）
  3. 大 TXT 热路径（UTF-8 / GBK / 换行 / XML 转义 / 整章 HTML / Text2Epub 原生 vs 纯 Lua 一致）
  4. 图像像素算子（blurBuffer RGB32 & BB8、nightPixels RGB32 原生 vs 纯 Lua 逐像素一致 + stride 对齐）
  5. AES-GCM（4-bit Shoup GHASH 128/192/256 + 篡改拒绝）与 HKDF-SHA256（RFC 5869）

@module tests.native.codec_native_spec
--]]

local Assert = require("support.assert")
local ffi = require("ffi")
local bit = require("bit")

local Codec = require("native.codec")
Assert.is_true(Codec.active(), "宿主平台应已编好 libmoon_codec")

local function unhex(h)
    return (h:gsub("%x%x", function(x) return string.char(tonumber(x, 16)) end))
end

local function hx(s)
    return (s:gsub(".", function(c) return string.format("%02x", c:byte()) end))
end

local z = ffi.load(ffi.os == "OSX" and "z" or "libz.so.1")
pcall(ffi.cdef, [[
    unsigned long compressBound(unsigned long sourceLen);
    int compress2(unsigned char *dest, unsigned long *destLen, const unsigned char *source, unsigned long sourceLen, int level);
    unsigned long crc32(unsigned long crc, const unsigned char *buf, unsigned int len);
]])

local function zcompress(src)
    local n = tonumber(z.compressBound(#src))
    local buf = ffi.new("uint8_t[?]", n)
    local outlen = ffi.new("unsigned long[1]", n)
    assert(z.compress2(buf, outlen, ffi.cast("const uint8_t *", src), #src, 6) == 0)
    return ffi.string(buf, outlen[0])
end

local function le32(n)
    return string.char(n % 256, math.floor(n / 256) % 256, math.floor(n / 65536) % 256, math.floor(n / 16777216) % 256)
end

-- ============================================================================
-- 1. 流式 Inflate（直接测 Codec.inflateStream + Tier 3 路由）
-- ============================================================================
do
    local function inflateAll(data, wbits, partial)
        local parts = {}
        local total, err = Codec.inflateStream(data, 0, #data, wbits, function(c)
            parts[#parts + 1] = c
        end, partial)
        if not total then return nil, err end
        return table.concat(parts), nil, total
    end

    local TEXT = string.rep("月读 moon codec inflate 校验 0123456789 ", 60)
    local ZLIB = zcompress(TEXT)
    local RAW = ZLIB:sub(3, -5)
    local crc = tonumber(z.crc32(0, ffi.cast("const uint8_t *", TEXT), #TEXT))
    local GZIP = "\31\139\8\8\0\0\0\0\0\255test.txt\0" .. RAW .. le32(crc) .. le32(#TEXT)

    Assert.eq(inflateAll(RAW, -15), TEXT, "raw deflate")
    Assert.eq(inflateAll(ZLIB, 15), TEXT, "zlib")
    Assert.eq(inflateAll(GZIP, 15 + 16), TEXT, "gzip")
    Assert.eq(inflateAll(ZLIB, 15 + 32), TEXT, "auto zlib")
    Assert.eq(inflateAll(GZIP, 15 + 32), TEXT, "auto gzip")

    -- offset / len 子切片
    local wrapped = "PREFIX" .. ZLIB .. "SUFFIX"
    local p2 = {}
    local tot = Codec.inflateStream(wrapped, 6, #ZLIB, 15, function(c) p2[#p2 + 1] = c end)
    Assert.eq(tot, #TEXT)
    Assert.eq(table.concat(p2), TEXT)

    -- stored 块（跨 64KB 输出缓冲）
    local function stored(payload, final)
        local n = #payload
        local nlen = bit.bxor(n, 0xFFFF)
        return string.char(final and 1 or 0, n % 256, math.floor(n / 256), nlen % 256, math.floor(nlen / 256)) .. payload
    end
    local big_stored = stored(string.rep("X", 50000), false) .. stored(string.rep("Y", 50000), true)
    local chunks, parts = 0, {}
    local stot = Codec.inflateStream(big_stored, 0, #big_stored, -15, function(c)
        chunks = chunks + 1
        Assert.is_true(#c <= 65536)
        parts[#parts + 1] = c
    end)
    Assert.eq(stot, 100000)
    Assert.is_true(chunks >= 2)
    Assert.eq(table.concat(parts), string.rep("X", 50000) .. string.rep("Y", 50000))

    -- 3 MB 多块流式解压（验证低内存固定 64KB 滑窗输出）
    local big3m = {}
    for i = 1, 30000 do big3m[i] = string.format("行%05d: 月读原生流式解压性能测试 ABCDEFG\n", i) end
    big3m = table.concat(big3m)
    local big3m_z = zcompress(big3m)
    local out3m, err3m = inflateAll(big3m_z, 15)
    Assert.is_nil(err3m)
    Assert.eq(#out3m, #big3m)
    Assert.eq(out3m, big3m)

    -- 错误、截断、坏校验和
    Assert.is_nil(inflateAll("", -15, true))
    Assert.is_nil(inflateAll("", -15))
    Assert.is_nil(inflateAll("not deflate", -15))
    local cut = ZLIB:sub(1, #ZLIB - 8)
    Assert.is_nil(inflateAll(cut, 15, false))
    local head = inflateAll(cut, 15, true)
    Assert.is_true(type(head) == "string" and #head > 0 and TEXT:sub(1, #head) == head)
    local bad_adler = ZLIB:sub(1, -2) .. string.char(bit.bxor(ZLIB:byte(-1), 0xff))
    Assert.is_nil(inflateAll(bad_adler, 15, false))
    Assert.is_nil(inflateAll(bad_adler, 15, true))
    local bad_crc = GZIP:sub(1, -6) .. string.char(bit.bxor(GZIP:byte(-5), 0xff)) .. GZIP:sub(-4)
    Assert.is_nil(inflateAll(bad_crc, 15 + 16, false))

    -- 重入安全：在 sink 回调里嵌套调用 inflateStream
    local inner_ok = false
    local outer = inflateAll(ZLIB, 15)
    Codec.inflateStream(ZLIB, 0, #ZLIB, 15, function()
        if not inner_ok then
            local inner = inflateAll(RAW, -15)
            Assert.eq(inner, TEXT, "重入 inflateStream")
            inner_ok = true
        end
    end)
    Assert.is_true(inner_ok)
    Assert.eq(outer, TEXT)

    -- Tier 3 路由验证：当系统 libz 与 KOReader loadlib 都无 inflateInit2_ 时自动命中 libmoon_codec
    local orig_load, orig_loadlib = ffi.load, ffi.loadlib
    local ok_t3, err_t3 = pcall(function()
        ffi.load = function(name)
            if name == "z" or name == "libz.so.1" then return orig_load("c") end
            return orig_load(name)
        end
        ffi.loadlib = function() return orig_load("c") end
        package.loaded["utils.inflate"] = nil
        local Inf = require("utils.inflate")
        Assert.eq(Inf.all(ZLIB, 15), TEXT, "Tier 3 zlib")
        Assert.eq(Inf.all(GZIP, 15 + 32), TEXT, "Tier 3 gzip auto")
        Assert.is_nil(Inf.all(bad_adler, 15))
    end)
    ffi.load, ffi.loadlib = orig_load, orig_loadlib
    package.loaded["utils.inflate"] = nil
    if not ok_t3 then error(err_t3, 0) end
end

-- ============================================================================
-- 2. JPEG MCU 无损条带切分（原生 C vs 纯 Lua 逐字节一致）
-- ============================================================================
do
    local Band = require("source.cbz_jpeg_band")
    -- 构造一份纯 Lua 兜底对照函数：临时屏蔽 Codec.jpegExtractBand
    local orig_jb = Codec.jpegExtractBand
    local function extractLua(data, y, h)
        Codec.jpegExtractBand = function() return nil, nil, nil, false end
        local ok, a, b, c = pcall(Band.extract, data, y, h)
        Codec.jpegExtractBand = orig_jb
        if not ok then error(a, 0) end
        return a, b, c
    end

    for _i, name in ipairs({ "color420.jpg", "gray.jpg", "odd.jpg" }) do
        local f = assert(io.open("tests/fixtures/cbz_fit/" .. name, "rb"))
        local jpg = f:read("*a")
        f:close()
        local info = assert(Band.info(jpg))
        for _j, slice in ipairs({
            { 0, 16 },
            { 5, 20 },
            { math.floor(info.height / 2), 30 },
            { info.height - 10, 50 },
            { 0, info.height },
        }) do
            local nj, nay, nah = Band.extract(jpg, slice[1], slice[2])
            local lj, lay, lah = extractLua(jpg, slice[1], slice[2])
            Assert.eq(nay, lay, name .. " aligned_y")
            Assert.eq(nah, lah, name .. " aligned_h")
            Assert.eq(nj, lj, name .. " bytes match pure Lua")
        end
        Assert.is_nil(Band.extract(jpg, info.height, 10))
        Assert.is_nil(Band.extract(jpg, -1, 10))
        Assert.is_nil(Band.extract(jpg, 0, 0))
    end
    local fp = assert(io.open("tests/fixtures/cbz_fit/progressive.jpg", "rb"))
    local prog = fp:read("*a")
    fp:close()
    Assert.is_nil(Band.extract(prog, 0, 16), "progressive rejected")
    Assert.is_nil(Band.extract("not a jpeg", 0, 16))
end

-- ============================================================================
-- 3. 大 TXT 热路径（UTF-8 / GBK / 换行 / XML 转义 / Text2Epub 原生 vs 纯 Lua）
-- ============================================================================
do
    -- UTF-8 边界测试
    Assert.is_true(Codec.isValidUtf8(""))
    Assert.is_true(Codec.isValidUtf8("Hello, 月读 1234567890!"))
    Assert.is_true(Codec.isValidUtf8("\240\159\152\128")) -- U+1F600
    Assert.is_false(Codec.isValidUtf8("\192\175")) -- overlong
    Assert.is_false(Codec.isValidUtf8("\237\160\128")) -- surrogate U+D800
    Assert.is_false(Codec.isValidUtf8("\244\144\128\128")) -- > U+10FFFF
    Assert.is_false(Codec.isValidUtf8("abcdefgh\228\184")) -- truncated after 8 ASCII bytes

    -- 换行规范化（无 \r 零拷贝 + 混合 \r\n / \r）
    local no_cr = "line1\nline2\n"
    Assert.eq(Codec.normalizeNewlines(no_cr), no_cr)
    Assert.eq(Codec.normalizeNewlines("a\r\nb\rc\nd"), "a\nb\nc\nd")

    -- XML 转义
    Assert.eq(Codec.xmlEscape("纯中文和ASCII"), "纯中文和ASCII")
    Assert.eq(Codec.xmlEscape('<a & "b">'), "&lt;a &amp; &quot;b&quot;&gt;")
    local quotes = string.rep('"', 100)
    Assert.eq(Codec.xmlEscape(quotes), string.rep("&quot;", 100))

    -- Text2Epub 原生 vs 纯 Lua 完全一致
    local Text2Epub = require("convert.text2epub")
    local sample = table.concat({
        "书名：测试长篇",
        "作者：月读",
        "本书由某某网站整理制作",
        "第一章 序幕",
        '　　这是第一段，含 <标签> & "引号"。',
        "　　第二段普通正文。",
        "第二章 终章",
        "　　结尾段落。",
    }, "\r\n")
    local native_book = Text2Epub.parse(sample)
    local orig_active = Codec.active
    Codec.active = function() return false end
    local lua_book = Text2Epub.parse(sample)
    Codec.active = orig_active
    Assert.eq(native_book.title, lua_book.title)
    Assert.eq(native_book.author, lua_book.author)
    Assert.eq(#native_book.chapters, #lua_book.chapters)
    for i = 1, #native_book.chapters do
        Assert.eq(native_book.chapters[i].title, lua_book.chapters[i].title)
        Assert.eq(native_book.chapters[i].html, lua_book.chapters[i].html)
    end
end

-- ============================================================================
-- 4. 图像像素算子（boxBlur RGB32 & BB8、rgb32Darken 原生 vs 纯 Lua 逐像素一致）
-- ============================================================================
do
    local function luaBoxBlur(src, src_stride, w, h, bpp, radius)
        local tmp = ffi.new("uint8_t[?]", h * src_stride)
        local dst = ffi.new("uint8_t[?]", h * src_stride)
        local function pass(from, to, horiz)
            for y = 0, h - 1 do
                for x = 0, w - 1 do
                    local r, g, b, n = 0, 0, 0, 0
                    for k = -radius, radius do
                        local sx, sy = horiz and (x + k) or x, horiz and y or (y + k)
                        if sx >= 0 and sx < w and sy >= 0 and sy < h then
                            local o = sy * src_stride + sx * bpp
                            if bpp == 4 then
                                r, g, b = r + from[o], g + from[o + 1], b + from[o + 2]
                            else
                                r = r + from[o]
                            end
                            n = n + 1
                        end
                    end
                    local o = y * src_stride + x * bpp
                    if bpp == 4 then
                        to[o] = math.floor(r / n + 0.5)
                        to[o + 1] = math.floor(g / n + 0.5)
                        to[o + 2] = math.floor(b / n + 0.5)
                        to[o + 3] = 0xFF
                    else
                        to[o] = math.floor(r / n + 0.5)
                    end
                end
            end
        end
        pass(src, tmp, true)
        pass(tmp, dst, false)
        return dst
    end

    for _i, case in ipairs({
        { w = 1, h = 1, bpp = 4, pad = 0, r = 2 },
        { w = 17, h = 13, bpp = 4, pad = 12, r = 1 },
        { w = 31, h = 23, bpp = 4, pad = 8, r = 3 },
        { w = 29, h = 19, bpp = 1, pad = 7, r = 2 },
        { w = 3, h = 2, bpp = 1, pad = 3, r = 5 },
    }) do
        local stride = case.w * case.bpp + case.pad
        local src = ffi.new("uint8_t[?]", case.h * stride)
        local tmp = ffi.new("uint8_t[?]", case.h * stride)
        local dst = ffi.new("uint8_t[?]", case.h * stride)
        for i = 0, case.h * stride - 1 do src[i] = (i * 73 + 19) % 256 end

        Assert.is_true(Codec.boxBlur(src, stride, tmp, stride, dst, stride, case.w, case.h, case.bpp, case.r))
        local ref = luaBoxBlur(src, stride, case.w, case.h, case.bpp, case.r)
        for y = 0, case.h - 1 do
            for x = 0, case.w - 1 do
                local o = y * stride + x * case.bpp
                for c = 0, case.bpp - 1 do
                    Assert.eq(dst[o + c], ref[o + c], string.format("blur bpp=%d %dx%d r=%d (%d,%d,%d)", case.bpp, case.w, case.h, case.r, x, y, c))
                end
            end
        end
    end

    -- nightPixels / rgb32Darken：256 全字节值 + alpha 不变 + stride 填充
    local w, h = 16, 16
    local stride = w * 4 + 12
    local buf = ffi.new("uint8_t[?]", h * stride)
    local ref = ffi.new("uint8_t[?]", h * stride)
    for y = 0, h - 1 do
        for x = 0, w - 1 do
            local idx = y * w + x
            local o = y * stride + x * 4
            buf[o], buf[o + 1], buf[o + 2], buf[o + 3] = idx, 255 - idx, (idx * 3) % 256, (idx * 7) % 256
            ref[o], ref[o + 1], ref[o + 2], ref[o + 3] = buf[o], buf[o + 1], buf[o + 2], buf[o + 3]
        end
    end
    local factor = 0.62
    Assert.is_true(Codec.rgb32Darken(buf, w, h, stride, factor))
    for y = 0, h - 1 do
        for x = 0, w - 1 do
            local o = y * stride + x * 4
            for c = 0, 2 do
                Assert.eq(buf[o + c], math.floor(ref[o + c] * factor))
            end
            Assert.eq(buf[o + 3], ref[o + 3], "alpha untouched")
        end
    end
end

-- ============================================================================
-- 5. AES-GCM (Shoup 4-bit GHASH: NIST 向量 + 篡改拒绝) & HKDF-SHA256 (RFC 5869)
-- ============================================================================
do
    local CN = require("crypto.native")
    Assert.is_true(CN.active())
    -- NIST SP 800-38D Test Case 15 (AES-256-GCM, 12B IV, empty AAD)
    local k256 = unhex("0000000000000000000000000000000000000000000000000000000000000000")
    local iv12 = unhex("000000000000000000000000")
    local pt16 = unhex("00000000000000000000000000000000")
    local ct, tag = CN.gcmEncrypt(k256, iv12, "", pt16)
    Assert.eq(hx(ct), "cea7403d4d606b6e074ec5d3baf39d18")
    Assert.eq(hx(tag), "d0d1c8a799996bf0265b98b5d48ab919")
    local dec, checked = CN.gcmDecrypt(k256, iv12, "", ct, tag)
    Assert.is_true(checked)
    Assert.eq(dec, pt16)

    -- 篡改密文或标签必须失败
    local bad_ct = string.char(bit.bxor(ct:byte(1), 1)) .. ct:sub(2)
    local d1, c1 = CN.gcmDecrypt(k256, iv12, "", bad_ct, tag)
    Assert.is_nil(d1)
    Assert.is_true(c1)
    local bad_tag = string.char(bit.bxor(tag:byte(1), 1)) .. tag:sub(2)
    local d2, c2 = CN.gcmDecrypt(k256, iv12, "", ct, bad_tag)
    Assert.is_nil(d2)
    Assert.is_true(c2)

    -- AES-192-GCM + AAD + 非 12 字节 IV (16B)
    local k192 = unhex("feffe9928665731c6d6a8f9467308308feffe9928665731c")
    local iv16 = unhex("000102030405060708090a0b0c0d0e0f")
    local aad = "moon-aad-header"
    local msg = string.rep("月读 Shoup GHASH 192 ", 100)
    local c192, t192 = CN.gcmEncrypt(k192, iv16, aad, msg)
    local p192, ok192 = CN.gcmDecrypt(k192, iv16, aad, c192, t192)
    Assert.is_true(ok192)
    Assert.eq(p192, msg)

    -- RFC 5869 Case 1
    local okm = CN.hkdfSha256(
        unhex("0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b"),
        unhex("000102030405060708090a0b0c"),
        unhex("f0f1f2f3f4f5f6f7f8f9"),
        42
    )
    Assert.eq(hx(okm), "3cb25f25faacd57a90434f64d0362f2a2d2d0a90cf1a5a4c5db02d56ecc4c5bf34007208d5b887185865")
end
