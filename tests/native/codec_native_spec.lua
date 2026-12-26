--[[--
libmoon_codec 原生加速模块全量校验：
  1. 流式 inflate（raw / zlib / gzip / auto、多 MB 流式、截断、坏流、重入、Tier 3 路由）
  2. JPEG MCU 无损条带切分（原生 C vs 纯 Lua 逐字节一致 + 畸形/渐进拒收）
  3. 大 TXT 热路径（UTF-8 / GBK / 换行 / XML 转义 / 整章 HTML / Text2Epub 原生 vs 纯 Lua 一致）
  4. 图像像素算子（blurBuffer RGB32 & BB8、nightPixels RGB32 原生 vs 纯 Lua 逐像素一致 + stride 对齐）
  5. AES-GCM（4-bit Shoup GHASH 128/192/256 + 篡改拒绝）与 HKDF-SHA256（RFC 5869）
  6. MOBI 记录解压（PalmDOC / HUFF·CDIC，含损坏与随机输入）
  7. 半透明叠色与透明背景合成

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

-- ============================================================================
-- 6. MOBI 记录解压（PalmDOC / HUFF·CDIC 原生 vs 纯 Lua：正常、损坏、随机输入结果与报错一致）
-- ============================================================================
do
    local function upvalue(fn, name)
        for i = 1, 255 do
            local n, v = debug.getupvalue(fn, i)
            if not n then break end
            if n == name then return v end
        end
        error("upvalue not found: " .. name)
    end
    -- 临时屏蔽 Codec 的某个入口，跑同一段代码的纯 Lua 路径
    local function withoutNative(key, off, fn)
        local orig = Codec[key]
        Codec[key] = off
        local r = { pcall(fn) }
        Codec[key] = orig
        return unpack(r)
    end
    -- 去掉 "file:line: " 前缀后比较，C 失败后由 Lua 重跑报错，文案应当一样
    local function outcome(ok, v)
        return tostring(ok) .. "|" .. tostring(v):gsub("^[^%s]+:%d+: ", "")
    end
    math.randomseed(20261226)
    local function randomBytes(n)
        local t = {}
        for i = 1, n do t[i] = string.char(math.random(0, 255)) end
        return table.concat(t)
    end

    local Kf8 = require("features.azw3.kf8")
    local palmdoc = upvalue(upvalue(upvalue(Kf8.extract, "extractFile"), "readText"), "palmdoc")
    local function run(data)
        local dst = ffi.new("uint8_t[?]", #data * 5 + 1)
        return ffi.string(dst, palmdoc(data, #data, dst))
    end
    local cases = {
        "", "\0", "plain", "\8ab", "\3\230\156\136", "\200\225", "\128", "ab\128\0", "ab\128\24", "abc\128\24", "abc\128\31",
        "x\128\8\128\15\128\15", string.rep("\200", 500),
    }
    for _i = 1, 400 do cases[#cases + 1] = "seed text 0123456789" .. randomBytes(math.random(1, 80)) end
    local failed_cases = 0
    for i, data in ipairs(cases) do
        local native = outcome(pcall(run, data))
        local lua = outcome(withoutNative("palmdoc", function() return nil end, function() return run(data) end))
        if native:sub(1, 5) == "false" then failed_cases = failed_cases + 1 end
        Assert.eq(native, lua, "palmdoc case " .. i)
    end
    Assert.is_true(failed_cases > 0 and failed_cases < #cases, "正常与损坏输入都要覆盖到")

    local Huff = require("features.azw3.huff")
    local function fixture(name)
        local f = assert(io.open("tests/fixtures/azw3_huff/" .. name, "rb"))
        local d = f:read("*a")
        f:close()
        return d
    end
    local recs = { fixture("huff.bin"), fixture("cdic1.bin"), fixture("cdic2.bin") }
    local rec, plain = fixture("record1.bin"), fixture("record1.out")
    local tables, blob, slots, count
    local orig_unpack = Codec.huffUnpack
    Codec.huffUnpack = function(...)
        tables, blob, slots, count = ...
        return orig_unpack(...)
    end
    Huff.reader(recs)(rec)
    Codec.huffUnpack = orig_unpack
    Assert.eq(Codec.huffUnpack(tables, blob, slots, count, rec), plain, "原生自身解出，不靠 Lua 兜底")
    Assert.is_nil(Codec.huffUnpack(tables, blob, slots, 1, rec), "词典下标越界")
    Assert.eq(Codec.huffUnpack(tables, blob, slots, count, ""), "")

    local inputs = { "", "\0", rec, rec:sub(1, 1), rec:sub(1, 401), rec .. "\255\255\255" }
    for _i = 1, 150 do
        inputs[#inputs + 1] = randomBytes(math.random(1, 60))
        local at = math.random(1, #rec - 4)
        inputs[#inputs + 1] = rec:sub(1, at) .. randomBytes(3) .. rec:sub(at + 4)
    end
    local native_ok = 0
    for i, data in ipairs(inputs) do
        -- 每例新建解压器：Lua 版展开词典会改写自身状态
        local native = outcome(pcall(function() return Huff.reader(recs)(data) end))
        local lua = outcome(withoutNative("active", function() return false end, function() return Huff.reader(recs)(data) end))
        Assert.eq(native, lua, "huff case " .. i)
        if Codec.huffUnpack(tables, blob, slots, count, data) then native_ok = native_ok + 1 end
    end
    Assert.is_true(native_ok > 100, "多数输入应由原生完成")

    -- 自引用词典：每个条目都标成未展开并指向整段记录，必须有限时间内失败而不是爆栈
    local loop = ffi.new("uint32_t[?]", count * 2)
    for i = 0, count - 1 do loop[i * 2], loop[i * 2 + 1] = 0, #rec end
    Assert.is_nil(Codec.huffUnpack(tables, rec, loop, count, rec))
end

-- ============================================================================
-- 7. 半透明叠色与透明背景合成（原生 vs 原 Lua 公式逐字节一致）
-- ============================================================================
do
    -- 256 个取值 × 全部颜色/透明度组合；行尾填充字节不得改动
    for _i, alpha in ipairs({ 0.001, 0.1, 0.25, 1 / 3, 0.4, 0.5, 0.62, 0.66, 0.9, 0.999 }) do
        for _j, bpp in ipairs({ 1, 4 }) do
            local w, h, color = 128, 2, { 0, 137, 255 }
            local stride = w * bpp + 5
            local buf, ref = ffi.new("uint8_t[?]", stride * h), ffi.new("uint8_t[?]", stride * h)
            for i = 0, stride * h - 1 do buf[i] = i % 256; ref[i] = i % 256 end
            Assert.is_true(Codec.blendRect(buf, stride, w, h, bpp, color[1], color[2], color[3], alpha))
            local inv, bad = 1 - alpha, 0
            for y = 0, h - 1 do
                for x = 0, stride - 1 do
                    local i, want = y * stride + x, nil
                    local c = bpp == 4 and x % 4 or 0
                    if x >= w * bpp or c == 3 then
                        want = ref[i]
                    else
                        want = math.max(0, math.min(255, math.floor(ref[i] * inv + color[c + 1] * alpha + 0.5)))
                    end
                    if buf[i] ~= want then bad = bad + 1 end
                end
            end
            Assert.eq(bad, 0, string.format("blend bpp=%d alpha=%.3f", bpp, alpha))
        end
    end

    -- 全部 (分量, alpha) 组合，两遍；隔行模拟主体画过的像素
    local w, h, stride = 256, 256, 256 * 4 + 8
    local bg = ffi.new("uint8_t[?]", stride * h)
    for a = 0, 255 do
        for v = 0, 255 do
            local o = a * stride + v * 4
            bg[o], bg[o + 1], bg[o + 2], bg[o + 3] = v, 255 - v, (v * 7) % 256, a
        end
    end
    local function lua(bb, first)
        for y = 0, h - 1 do
            for x = 0, w - 1 do
                local i = y * stride + x * 4
                local a = bg[i + 3]
                if a < 255 then
                    local r, g, b = bg[i] + 255 - a, bg[i + 1] + 255 - a, bg[i + 2] + 255 - a
                    if first then
                        bb[i], bb[i + 1], bb[i + 2], bb[i + 3] = bit.band(r, 255), bit.band(g, 255), bit.band(b, 255), 255
                    elseif bb[i] == r and bb[i + 1] == g and bb[i + 2] == b then
                        local k = a > 0 and 255 / a or 0
                        for c = 0, 2 do bb[i + c] = math.min(255, math.floor(bg[i + c] * k + 0.5)) end
                        bb[i + 3] = a
                    end
                end
            end
        end
    end
    local n = stride * h
    local got, want = ffi.new("uint8_t[?]", n), ffi.new("uint8_t[?]", n)
    ffi.copy(got, bg, n)
    ffi.copy(want, bg, n)
    for _i, first in ipairs({ true, false }) do
        Assert.is_true(Codec.alphaPass(got, bg, w, h, stride, first))
        lua(want, first)
        Assert.eq(ffi.string(got, n), ffi.string(want, n), "alphaPass first=" .. tostring(first))
        for y = 0, h - 1, 2 do got[y * stride + 40] = 1; want[y * stride + 40] = 1 end
    end
end
