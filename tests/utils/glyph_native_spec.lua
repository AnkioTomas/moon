--[[--
原生点积 / 采样与 Lua 路径字节级一致；宿主有对应库时 Glyph 应加载成功。

@module tests.utils.glyph_native_spec
--]]
---@diagnostic disable: undefined-field

local Assert = require("support.assert")
local ffi = require("ffi")

local ROOT = assert(_G.BOOK_TEST_ROOT, "BOOK_TEST_ROOT")
local Native = require("native.load")
local SRC = ROOT .. "/book.koplugin/native/glyph/glyph.c"
local HOST = ROOT .. "/book.koplugin/native/glyph/libmoon_glyph_"
    .. Native.tag() .. "_v1." .. Native.ext()

ffi.cdef[[
    int32_t moon_glyph_dot(const int8_t *a, const int8_t *b, int32_t n);
    void moon_glyph_coarse(const int8_t *query, const int8_t *sigs,
        const int32_t *cands, int32_t count, int32_t stride, int32_t coarse_off, int32_t len,
        int32_t *scores);
    void moon_glyph_samples(const uint8_t *pixels, int32_t stride,
        int32_t x0, int32_t y0, int32_t cw, int32_t ch, int32_t n,
        int32_t *sums, int32_t *counts);
]]

local function buildHost()
    local only = "linux"
    if ffi.os == "OSX" then
        only = "osx"
    elseif ffi.os == "Windows" then
        only = "windows"
    end
    local cmd = string.format("%q --only=%s glyph", ROOT .. "/tools/build_native.sh", only)
    Assert.is_true(os.execute(cmd) == true or os.execute(cmd) == 0, "编译原生字形库")
end

local lfs = require("libs/libkoreader-lfs")
if lfs.attributes(HOST, "mode") ~= "file" then
    buildHost()
end

local ok, lib = pcall(ffi.load, HOST)
Assert.is_true(ok, "加载宿主字形库 " .. HOST .. ": " .. tostring(lib))

local function luaDot(a, a_off, b, b_off, n)
    local s = 0
    for k = 0, n - 1 do s = s + a[a_off + k] * b[b_off + k] end
    return s
end

do
    local a = ffi.new("int8_t[8]", -128, 127, -1, 1, 0, -40, 40, 13)
    local b = ffi.new("int8_t[8]", 127, -1, -128, -128, 7, 9, -9, 3)
    for n = 1, 8 do
        Assert.eq(tonumber(lib.moon_glyph_dot(a, b, n)), luaDot(a, 0, b, 0, n), "dot n=" .. n)
    end
end

do
    local STRIDE, OFF, LEN, N = 320, 256, 64, 64
    local sigs = ffi.new("int8_t[?]", N * STRIDE)
    local query = ffi.new("int8_t[?]", LEN)
    local cands = ffi.new("int32_t[?]", N)
    local scores = ffi.new("int32_t[?]", N)
    for i = 0, N * STRIDE - 1 do sigs[i] = (i * 17) % 255 - 128 end
    for i = 0, LEN - 1 do query[i] = (i * 13) % 255 - 128 end
    for i = 0, N - 1 do cands[i] = i + 1 end
    lib.moon_glyph_coarse(query, sigs, cands, N, STRIDE, OFF, LEN, scores)
    for i = 0, N - 1 do
        Assert.eq(
            tonumber(scores[i]),
            luaDot(query, 0, sigs, i * STRIDE + OFF, LEN),
            "coarse i=" .. i
        )
    end
end

local function cellSums(buf, stride, x0, y0, cw, ch, n, sums, counts)
    for j = 0, n - 1 do
        local ya, yb = y0 + j * ch / n, y0 + (j + 1) * ch / n
        for i = 0, n - 1 do
            local xa, xb = x0 + i * cw / n, x0 + (i + 1) * cw / n
            local acc, cnt = 0, 0
            for y = math.floor(ya), math.max(math.ceil(yb) - 1, math.floor(ya)) do
                for x = math.floor(xa), math.max(math.ceil(xb) - 1, math.floor(xa)) do
                    acc = acc + buf[y * stride + x]
                    cnt = cnt + 1
                end
            end
            local o = j * n + i
            sums[o] = acc
            counts[o] = cnt
        end
    end
end

do
    local stride = 64
    local pixels = ffi.new("uint8_t[?]", stride * stride)
    for i = 0, stride * stride - 1 do pixels[i] = (i * 19 + 5) % 251 end
    local sums_c = ffi.new("int32_t[256]")
    local counts_c = ffi.new("int32_t[256]")
    local sums_l = ffi.new("int32_t[256]")
    local counts_l = ffi.new("int32_t[256]")
    local cases = {
        { 0, 0, 56, 56, 8 }, { 0, 0, 56, 56, 16 },
        { 0, 0, 1, 3, 8 }, { 2, 4, 17, 9, 16 }, { 5, 1, 15, 13, 8 },
    }
    for _i, c in ipairs(cases) do
        lib.moon_glyph_samples(pixels, stride, c[1], c[2], c[3], c[4], c[5], sums_c, counts_c)
        cellSums(pixels, stride, c[1], c[2], c[3], c[4], c[5], sums_l, counts_l)
        for k = 0, c[5] * c[5] - 1 do
            Assert.eq(tonumber(sums_c[k]), tonumber(sums_l[k]), "sum " .. table.concat(c, ","))
            Assert.eq(tonumber(counts_c[k]), tonumber(counts_l[k]), "cnt " .. table.concat(c, ","))
        end
    end
end

package.loaded["utils.glyph"] = nil
package.loaded["native.load"] = nil
local Glyph = require("utils.glyph")
Assert.is_true(Glyph.nativeActive(), "宿主有对应库时应启用原生后端 tag=" .. Native.tag())
