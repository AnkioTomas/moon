/* 月读编解码与像素/文本热路径原生库（libmoon_codec_<tag>_v1）。
 *
 * 导出 moon_codec_* C ABI，供以下模块经 native/codec.lua 调用：
 *   1. inflate：流式 deflate / zlib / gzip 解压（替代 utils/inflate.lua 纯 Lua 兜底）
 *   2. jpeg_band：SOF0 基线 JPEG 无损 MCU 条带切分（替代 source/cbz_jpeg_band.lua）
 *   3. text_ops：UTF-8 校验、GBK 转码、换行规范化、XML 转义、整章 HTML 拼装与标题候选预筛
 *   4. pixel_ops：盒式模糊（blurBuffer）、RGB32 夜间压暗（nightPixels）、半透明叠色（blendRect）、
 *      透明背景合成（alphaPass）
 *   5. mobi_ops：PalmDOC 与 HUFF/CDIC 文本记录解压（features/azw3）
 *
 * 约定：
 *   - 完全 freestanding，不依赖 libc / libm，零 malloc / free，全部状态与输出缓冲由调用方持有。
 *   - 12 平台交叉编译 0 警告，产物无未定义外部符号。
 */

#include "common.h"
#include "inflate.h"
#include "jpeg_band.h"
#include "text_ops.h"
#include "pixel_ops.h"
#include "mobi_ops.h"

/* ---- 流式 Inflate ---- */

int32_t moon_codec_inflate_state_size(void) {
    return inf_state_size();
}

int32_t moon_codec_inflate_init(void *state, int32_t window_bits) {
    return inf_init(state, window_bits);
}

int32_t moon_codec_inflate_step(void *state, const uint8_t *in, int32_t in_len, int32_t *in_used,
                                uint8_t *out, int32_t out_cap, int32_t *out_written) {
    return inf_step(state, in, in_len, in_used, out, out_cap, out_written);
}

/* ---- JPEG 无损 MCU 条带切分 ---- */

int32_t moon_codec_jpeg_extract_band(const uint8_t *src, int32_t src_len,
                                     int32_t y, int32_t h,
                                     uint8_t *out, int32_t out_cap,
                                     int32_t *aligned_y, int32_t *aligned_h) {
    return codec_jpeg_extract_band(src, src_len, y, h, out, out_cap, aligned_y, aligned_h);
}

/* ---- 文本与编码热路径 ---- */

int32_t moon_codec_utf8_valid(const uint8_t *s, int32_t len) {
    return codec_utf8_valid(s, len);
}

int32_t moon_codec_gbk_to_utf8(const uint8_t *in, int32_t in_len,
                               const uint8_t *gbk_map, int32_t map_len,
                               uint8_t *out, int32_t out_cap) {
    return codec_gbk_to_utf8(in, in_len, gbk_map, map_len, out, out_cap);
}

int32_t moon_codec_normalize_newlines(const uint8_t *in, int32_t len, uint8_t *out) {
    return codec_normalize_newlines(in, len, out);
}

int32_t moon_codec_xml_escape(const uint8_t *in, int32_t len, uint8_t *out, int32_t out_cap) {
    return codec_xml_escape(in, len, out, out_cap);
}

int32_t moon_codec_format_chapter_html(const uint8_t *title, int32_t title_len, int32_t include_h1,
                                       const uint8_t *body, int32_t body_len,
                                       uint8_t *out, int32_t out_cap) {
    return codec_format_chapter_html(title, title_len, include_h1, body, body_len, out, out_cap);
}

int32_t moon_codec_is_special_line(const uint8_t *s, int32_t len) {
    return codec_is_special_line(s, len);
}

/* ---- 像素算子 ---- */

int32_t moon_codec_box_blur(const uint8_t *src, int32_t src_stride,
                            uint8_t *tmp, int32_t tmp_stride,
                            uint8_t *dst, int32_t dst_stride,
                            int32_t w, int32_t h, int32_t bpp, int32_t radius) {
    return codec_box_blur(src, src_stride, tmp, tmp_stride, dst, dst_stride, w, h, bpp, radius);
}

int32_t moon_codec_rgb32_darken(uint8_t *data, int32_t w, int32_t h, int32_t stride, double factor) {
    return codec_rgb32_darken(data, w, h, stride, factor);
}

int32_t moon_codec_blend_rect(uint8_t *data, int32_t stride, int32_t w, int32_t h, int32_t bpp,
                              int32_t r, int32_t g, int32_t b, double alpha) {
    return codec_blend_rect(data, stride, w, h, bpp, r, g, b, alpha);
}

int32_t moon_codec_alpha_pass(uint8_t *bb, const uint8_t *bg, int32_t w, int32_t h,
                              int32_t stride, int32_t first) {
    return codec_alpha_pass(bb, bg, w, h, stride, first);
}

/* ---- MOBI / KF8 文本记录 ---- */

int32_t moon_codec_palmdoc(const uint8_t *src, int32_t size, uint8_t *dst) {
    return codec_palmdoc(src, size, dst);
}

int32_t moon_codec_huff_unpack(const uint32_t *tables, const uint8_t *blob,
                               const uint32_t *slots, int32_t slot_count,
                               const uint8_t *data, int32_t len, uint8_t *out, int32_t cap) {
    return codec_huff_unpack(tables, blob, slots, slot_count, data, len, out, cap);
}
