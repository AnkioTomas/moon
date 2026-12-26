--[[--
libmoon_codec 原生库薄封装（位于 features/ 之外的公共层）。

模块初始化时一次性加载共享库、做自检并预绑定全部 C 函数指针；
热路径零 pcall、零闭包、复用模块级 scratch 缓冲（小/中块零临时分配）。
任一平台无原生库或自检不通过时所有接口返回 nil，由调用方无感回退纯 Lua 实现。

@module koplugin.book.native.codec
--]]

local ffi = require("ffi")

local Codec = {}

local CDEF = [[
    int32_t moon_codec_inflate_state_size(void);
    int32_t moon_codec_inflate_init(void *state, int32_t window_bits);
    int32_t moon_codec_inflate_step(void *state, const uint8_t *in, int32_t in_len, int32_t *in_used,
                                    uint8_t *out, int32_t out_cap, int32_t *out_written);

    int32_t moon_codec_jpeg_extract_band(const uint8_t *src, int32_t src_len,
                                         int32_t y, int32_t h,
                                         uint8_t *out, int32_t out_cap,
                                         int32_t *aligned_y, int32_t *aligned_h);

    int32_t moon_codec_utf8_valid(const uint8_t *s, int32_t len);
    int32_t moon_codec_gbk_to_utf8(const uint8_t *in, int32_t in_len,
                                   const uint8_t *gbk_map, int32_t map_len,
                                   uint8_t *out, int32_t out_cap);
    int32_t moon_codec_normalize_newlines(const uint8_t *in, int32_t len, uint8_t *out);
    int32_t moon_codec_xml_escape(const uint8_t *in, int32_t len, uint8_t *out, int32_t out_cap);
    int32_t moon_codec_format_chapter_html(const uint8_t *title, int32_t title_len, int32_t include_h1,
                                           const uint8_t *body, int32_t body_len,
                                           uint8_t *out, int32_t out_cap);
    int32_t moon_codec_is_special_line(const uint8_t *s, int32_t len);

    int32_t moon_codec_box_blur(const uint8_t *src, int32_t src_stride,
                                uint8_t *tmp, int32_t tmp_stride,
                                uint8_t *dst, int32_t dst_stride,
                                int32_t w, int32_t h, int32_t bpp, int32_t radius);
    int32_t moon_codec_rgb32_darken(uint8_t *data, int32_t w, int32_t h, int32_t stride, double factor);
    int32_t moon_codec_blend_rect(uint8_t *data, int32_t stride, int32_t w, int32_t h, int32_t bpp,
                                  int32_t r, int32_t g, int32_t b, double alpha);
    int32_t moon_codec_alpha_pass(uint8_t *bb, const uint8_t *bg, int32_t w, int32_t h,
                                  int32_t stride, int32_t first);

    int32_t moon_codec_palmdoc(const uint8_t *src, int32_t size, uint8_t *dst);
    int32_t moon_codec_huff_unpack(const uint32_t *tables, const uint8_t *blob,
                                   const uint32_t *slots, int32_t slot_count,
                                   const uint8_t *data, int32_t len, uint8_t *out, int32_t cap);
]]

local SCRATCH_CAP = 65536
local SCRATCH = ffi.new("uint8_t[?]", SCRATCH_CAP)
local INF_CHUNK = 65536
local INF_OUT = ffi.new("uint8_t[?]", INF_CHUNK)
local IN_USED = ffi.new("int32_t[1]")
local OUT_WRITTEN = ffi.new("int32_t[1]")
local ALIGNED_Y = ffi.new("int32_t[1]")
local ALIGNED_H = ffi.new("int32_t[1]")

local function scratchBuf(need)
    if need <= SCRATCH_CAP then return SCRATCH, SCRATCH_CAP end
    return ffi.new("uint8_t[?]", need), need
end

local function selfTest(lib)
    -- 1. UTF-8
    if lib.moon_codec_utf8_valid("月读", 6) ~= 1 then return false end
    if lib.moon_codec_utf8_valid("\255", 1) ~= 0 then return false end
    -- 2. XML escape
    local n = lib.moon_codec_xml_escape('a&<b>"c', 7, SCRATCH, SCRATCH_CAP)
    if n ~= 22 or ffi.string(SCRATCH, n) ~= "a&amp;&lt;b&gt;&quot;c" then return false end
    if lib.moon_codec_xml_escape("plain", 5, SCRATCH, SCRATCH_CAP) ~= -1 then return false end
    -- 3. Inflate ("hello" raw deflate: cb48cdc9c90700)
    local st_size = lib.moon_codec_inflate_state_size()
    if st_size <= 0 or st_size > 262144 then return false end
    local st = ffi.new("uint8_t[?]", st_size)
    if lib.moon_codec_inflate_init(st, -15) ~= 0 then return false end
    local raw = "\203\72\205\201\201\7\0"
    local rc = lib.moon_codec_inflate_step(st, raw, #raw, IN_USED, SCRATCH, 64, OUT_WRITTEN)
    if rc ~= 1 or OUT_WRITTEN[0] ~= 5 or ffi.string(SCRATCH, 5) ~= "hello" then return false end
    -- 4. Pixel darken
    local px = ffi.new("uint8_t[4]", 100, 200, 50, 128)
    if lib.moon_codec_rgb32_darken(px, 1, 1, 4, 0.5) ~= 0 then return false end
    if px[0] ~= 50 or px[1] ~= 100 or px[2] ~= 25 or px[3] ~= 128 then return false end
    if lib.moon_codec_blend_rect(px, 4, 1, 1, 4, 255, 0, 25, 0.5) ~= 0 then return false end
    if px[0] ~= 153 or px[1] ~= 50 or px[2] ~= 25 or px[3] ~= 128 then return false end
    -- 5. PalmDOC：字面量 "abc" + 距离 3 长度 3 的反向引用
    if lib.moon_codec_palmdoc("abc\128\24", 5, SCRATCH) ~= 6 or ffi.string(SCRATCH, 6) ~= "abcabc" then return false end
    return true
end

local cached_lib -- nil = 未加载；false = 不可用；cdata = 已加载
local FN_INF_INIT
local FN_INF_STEP
local FN_JPEG_BAND
local FN_UTF8_VALID
local FN_GBK_UTF8
local FN_NORM_NL
local FN_XML_ESC
local FN_FMT_CH
local FN_IS_SPECIAL
local FN_BOX_BLUR
local FN_RGB32_DARKEN
local FN_BLEND_RECT
local FN_ALPHA_PASS
local FN_PALMDOC
local FN_HUFF

local inf_state_size = 0
local inf_state_scratch = nil
local inf_in_use = false

local function initLib()
    if cached_lib ~= nil then return cached_lib or nil end
    local lib = require("native.load").open("codec", CDEF, selfTest) --[[@as any]]
    if not lib then
        cached_lib = false
        return nil
    end
    FN_INF_INIT = lib.moon_codec_inflate_init
    FN_INF_STEP = lib.moon_codec_inflate_step
    FN_JPEG_BAND = lib.moon_codec_jpeg_extract_band
    FN_UTF8_VALID = lib.moon_codec_utf8_valid
    FN_GBK_UTF8 = lib.moon_codec_gbk_to_utf8
    FN_NORM_NL = lib.moon_codec_normalize_newlines
    FN_XML_ESC = lib.moon_codec_xml_escape
    FN_FMT_CH = lib.moon_codec_format_chapter_html
    FN_IS_SPECIAL = lib.moon_codec_is_special_line
    FN_BOX_BLUR = lib.moon_codec_box_blur
    FN_RGB32_DARKEN = lib.moon_codec_rgb32_darken
    FN_BLEND_RECT = lib.moon_codec_blend_rect
    FN_ALPHA_PASS = lib.moon_codec_alpha_pass
    FN_PALMDOC = lib.moon_codec_palmdoc
    FN_HUFF = lib.moon_codec_huff_unpack
    inf_state_size = lib.moon_codec_inflate_state_size()
    inf_state_scratch = ffi.new("uint8_t[?]", inf_state_size)
    cached_lib = lib
    return lib
end

---@return boolean
function Codec.active()
    return initLib() ~= nil
end

local function inflate_loop(st, out_buf, in_used, out_written, data, offset, len, window_bits, sink, partial)
    if FN_INF_INIT(st, window_bits) ~= 0 then
        return nil, "inflateInit failed"
    end
    local base = ffi.cast("const uint8_t *", data) + offset
    local pos, total = 0, 0
    while true do
        local rc = FN_INF_STEP(st, base + pos, len - pos, in_used, out_buf, INF_CHUNK, out_written)
        pos = pos + in_used[0]
        local n = out_written[0]
        if n > 0 then
            total = total + n
            sink(ffi.string(out_buf, n))
        end
        if rc == 1 then
            return total, nil
        elseif rc == 0 then
            -- 输出缓冲满或需继续推进
        elseif rc == 2 then
            if partial then return total, nil end
            return nil, "inflate failed: need"
        else
            return nil, "inflate failed: data"
        end
    end
end

--- 流式解压 data[offset, offset+len)，每块交给 sink。
--- 原生不可用时返回 nil, nil（调用方走纯 Lua）；流错误返回 nil, err。
---@param data string
---@param offset integer
---@param len integer
---@param window_bits integer
---@param sink fun(chunk: string)
---@param partial boolean|nil
---@return integer|nil total
---@return string|nil err
function Codec.inflateStream(data, offset, len, window_bits, sink, partial)
    if not initLib() then return nil, nil end
    if len == 0 then return nil, "inflate failed: need" end

    local st, out_buf, in_used, out_written
    local owned_scratch = false
    if not inf_in_use then
        inf_in_use = true
        owned_scratch = true
        st = inf_state_scratch
        out_buf = INF_OUT
        in_used = IN_USED
        out_written = OUT_WRITTEN
    else
        st = ffi.new("uint8_t[?]", inf_state_size)
        out_buf = ffi.new("uint8_t[?]", INF_CHUNK)
        in_used = ffi.new("int32_t[1]")
        out_written = ffi.new("int32_t[1]")
    end

    if owned_scratch then
        local ok, a, b = pcall(inflate_loop, st, out_buf, in_used, out_written, data, offset, len, window_bits, sink, partial)
        inf_in_use = false
        if not ok then error(a, 0) end
        return a, b
    end
    return inflate_loop(st, out_buf, in_used, out_written, data, offset, len, window_bits, sink, partial)
end

--- SOF0 基线 JPEG 无损 MCU 条带抽取。
--- 原生不可用时返回 nil, nil, nil, false；原生已处理时第 4 返回值为 true（失败则前 3 项 nil）。
---@param data string
---@param y integer
---@param h integer
---@return string|nil jpeg
---@return integer|nil aligned_y
---@return integer|nil aligned_h
---@return boolean handled
function Codec.jpegExtractBand(data, y, h)
    if not initLib() then return nil, nil, nil, false end
    local slen = #data
    local cap = slen + 4096
    local out, actual_cap = scratchBuf(cap)
    local n = FN_JPEG_BAND(data, slen, y, h, out, actual_cap, ALIGNED_Y, ALIGNED_H)
    if n == -2 then
        -- 极少数首行 DC 差值变长导致条带略大于原图，扩容 2x 重试一次
        actual_cap = slen * 2 + 8192
        out = ffi.new("uint8_t[?]", actual_cap)
        n = FN_JPEG_BAND(data, slen, y, h, out, actual_cap, ALIGNED_Y, ALIGNED_H)
    end
    if n <= 0 then return nil, nil, nil, true end
    return ffi.string(out, n), ALIGNED_Y[0], ALIGNED_H[0], true
end

--- RFC 3629 UTF-8 合法性校验。原生不可用返回 nil。
---@param s string
---@return boolean|nil
function Codec.isValidUtf8(s)
    if not initLib() then return nil end
    return FN_UTF8_VALID(s, #s) == 1
end

--- GBK -> UTF-8（复用 gbk.bin 映射表）。原生不可用返回 nil。
---@param body string
---@param gbk_map string
---@return string|nil
function Codec.gbkToUtf8(body, gbk_map)
    if not initLib() then return nil end
    local blen = #body
    if blen == 0 then return "" end
    -- GBK 最多 2 字节 -> 3 字节 UTF-8，上限 ceil(blen * 1.5) + 16
    local cap = math.floor(blen * 3 / 2) + 16
    local out, actual_cap = scratchBuf(cap)
    local n = FN_GBK_UTF8(body, blen, gbk_map, #gbk_map, out, actual_cap)
    if n == -2 then
        actual_cap = blen * 3 + 16
        out = ffi.new("uint8_t[?]", actual_cap)
        n = FN_GBK_UTF8(body, blen, gbk_map, #gbk_map, out, actual_cap)
    end
    if n < 0 then return nil end
    return ffi.string(out, n)
end

--- 规范化换行符（\r\n / \r -> \n）。无 \r 时零拷贝返回原串；原生不可用返回 nil。
---@param s string
---@return string|nil
function Codec.normalizeNewlines(s)
    if not initLib() then return nil end
    local len = #s
    if len == 0 then return s end
    local out = scratchBuf(len)
    local n = FN_NORM_NL(s, len, out)
    if n == -1 then return s end
    if n < 0 then return nil end
    return ffi.string(out, n)
end

--- XML/HTML 特殊字符转义（& < > "）。无特殊字符零拷贝返回原串；原生不可用返回 nil。
---@param s string
---@return string|nil
function Codec.xmlEscape(s)
    if not initLib() then return nil end
    local len = #s
    if len == 0 then return s end
    local cap = len * 2 + 64
    local out, actual_cap = scratchBuf(cap)
    local n = FN_XML_ESC(s, len, out, actual_cap)
    if n == -1 then return s end
    if n == -2 then
        actual_cap = len * 6
        out = ffi.new("uint8_t[?]", actual_cap)
        n = FN_XML_ESC(s, len, out, actual_cap)
    end
    if n < 0 then return nil end
    return ffi.string(out, n)
end

--- 整章段落 <p>...</p> 拼装（含可选 <h1>title</h1>、paragraphLine 裁剪与 XML 转义）。
--- 原生不可用返回 nil。
---@param title string
---@param include_h1 boolean
---@param body string
---@return string|nil
function Codec.formatChapterHtml(title, include_h1, body)
    if not initLib() then return nil end
    local tlen, blen = #title, #body
    local cap = blen * 2 + tlen * 2 + 256
    local out, actual_cap = scratchBuf(cap)
    local h1 = include_h1 and 1 or 0
    local n = FN_FMT_CH(title, tlen, h1, body, blen, out, actual_cap)
    if n == -2 then
        -- 极端情况：每字节都是引号或单字符行，最坏膨胀 8 倍
        actual_cap = blen * 8 + tlen * 6 + 64
        out = ffi.new("uint8_t[?]", actual_cap)
        n = FN_FMT_CH(title, tlen, h1, body, blen, out, actual_cap)
    end
    if n < 0 then return nil end
    return ffi.string(out, n)
end

--- 判断一行是否可能是章标题、目录表头或广告行（零漏报预筛）。原生不可用返回 nil。
---@param s string
---@return boolean|nil
function Codec.isSpecialLine(s)
    if not initLib() then return nil end
    return FN_IS_SPECIAL(s, #s) ~= 0
end

--- O(1)/像素可分离盒式模糊。成功返回 true，原生不可用或不支持返回 false。
---@param src ffi.cdata*
---@param src_stride integer
---@param tmp ffi.cdata*
---@param tmp_stride integer
---@param dst ffi.cdata*
---@param dst_stride integer
---@param w integer
---@param h integer
---@param bpp integer 1 或 4
---@param radius integer
---@return boolean
function Codec.boxBlur(src, src_stride, tmp, tmp_stride, dst, dst_stride, w, h, bpp, radius)
    if not initLib() then return false end
    return FN_BOX_BLUR(src, src_stride, tmp, tmp_stride, dst, dst_stride, w, h, bpp, radius) == 0
end

--- 原地 RGB32 夜间压暗（查表）。成功返回 true，原生不可用返回 false。
---@param data ffi.cdata*
---@param w integer
---@param h integer
---@param stride integer
---@param factor number
---@return boolean
function Codec.rgb32Darken(data, w, h, stride, factor)
    if not initLib() then return false end
    return FN_RGB32_DARKEN(data, w, h, stride, factor) == 0
end

--- 半透明纯色叠到已有像素。成功返回 true，原生不可用返回 false。
---@param data ffi.cdata* 矩形左上角
---@param stride integer
---@param w integer
---@param h integer
---@param bpp integer 1（只用 r）或 4
---@param r integer
---@param g integer
---@param b integer
---@param alpha number 0..1
---@return boolean
function Codec.blendRect(data, stride, w, h, bpp, r, g, b, alpha)
    if not initLib() then return false end
    return FN_BLEND_RECT(data, stride, w, h, bpp, r, g, b, alpha) == 0
end

--- 透明背景合成的一遍（RGB32，语义见 features/lockscreen/render.lua alphaPass）。成功返回 true。
---@param bb ffi.cdata*
---@param bg ffi.cdata*
---@param w integer
---@param h integer
---@param stride integer
---@param first boolean
---@return boolean
function Codec.alphaPass(bb, bg, w, h, stride, first)
    if not initLib() then return false end
    return FN_ALPHA_PASS(bb, bg, w, h, stride, first and 1 or 0) == 0
end

--- PalmDOC 解压 data 的前 size 字节到 dst（至少 size * 5 字节）。
--- 原生不可用或数据损坏返回 nil，由 Lua 版重跑报错。
---@param data string
---@param size integer
---@param dst ffi.cdata*
---@return integer|nil
function Codec.palmdoc(data, size, dst)
    if not initLib() then return nil end
    local n = FN_PALMDOC(data, size, dst)
    return n >= 0 and n or nil
end

--- 解压一条 HUFF/CDIC 记录。原生不可用、数据损坏或输出超过 scratch（64KB，记录上限）返回 nil。
---@param tables ffi.cdata* uint32_t[578]，布局见 native/codec/mobi_ops.h
---@param blob string 词典条目拼接
---@param slots ffi.cdata* uint32_t[2 * slot_count]
---@param slot_count integer
---@param data string
---@return string|nil
function Codec.huffUnpack(tables, blob, slots, slot_count, data)
    if not initLib() then return nil end
    local n = FN_HUFF(tables, blob, slots, slot_count, data, #data, SCRATCH, SCRATCH_CAP)
    return n >= 0 and ffi.string(SCRATCH, n) or nil
end

return Codec
