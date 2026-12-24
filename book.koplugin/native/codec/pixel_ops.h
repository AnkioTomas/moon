/* 图像像素算子：O(1)/像素可分离盒式模糊 + RGB32 夜间压暗查表。
 * 完全 freestanding，零堆分配，支持任意行跨度（stride）。
 */

static uint8_t pix_round_div(uint32_t sum, uint32_t n) {
    uint32_t v = (sum * 2u + n) / (2u * n);
    return (uint8_t)(v > 255u ? 255u : v);
}

/* 可分离两遍滑动窗口盒式模糊：src -> tmp（水平）-> dst（垂直）。
 * bpp 仅支持 4（TYPE_BBRGB32，输出 alpha 固定 0xFF）或 1（TYPE_BB8 灰度）。
 * 返回 0 成功，负数参数非法。
 */
static int32_t codec_box_blur(const uint8_t *src, int32_t src_stride,
                              uint8_t *tmp, int32_t tmp_stride,
                              uint8_t *dst, int32_t dst_stride,
                              int32_t w, int32_t h, int32_t bpp, int32_t radius) {
    if (!src || !tmp || !dst) return -1;
    if (w <= 0 || h <= 0 || radius < 1) return -1;
    if (bpp != 1 && bpp != 4) return -1;
    if (src_stride < w * bpp || tmp_stride < w * bpp || dst_stride < w * bpp) return -1;

    if (bpp == 4) {
        /* Pass 1: 水平滑动窗口 src -> tmp */
        for (int32_t y = 0; y < h; y++) {
            const uint8_t *srow = src + (int64_t)y * src_stride;
            uint8_t *trow = tmp + (int64_t)y * tmp_stride;
            int32_t r_end = radius < w - 1 ? radius : w - 1;
            uint32_t sr = 0, sg = 0, sb = 0, cnt = 0;
            for (int32_t k = 0; k <= r_end; k++) {
                const uint8_t *p = srow + k * 4;
                sr += p[0]; sg += p[1]; sb += p[2];
                cnt++;
            }
            for (int32_t x = 0; x < w; x++) {
                uint8_t *o = trow + x * 4;
                o[0] = pix_round_div(sr, cnt);
                o[1] = pix_round_div(sg, cnt);
                o[2] = pix_round_div(sb, cnt);
                o[3] = 0xFF;
                int32_t out_x = x - radius;
                int32_t in_x = x + radius + 1;
                if (out_x >= 0) {
                    const uint8_t *p = srow + out_x * 4;
                    sr -= p[0]; sg -= p[1]; sb -= p[2];
                    cnt--;
                }
                if (in_x < w) {
                    const uint8_t *p = srow + in_x * 4;
                    sr += p[0]; sg += p[1]; sb += p[2];
                    cnt++;
                }
            }
        }
        /* Pass 2: 垂直滑动窗口 tmp -> dst */
        int32_t b_end = radius < h - 1 ? radius : h - 1;
        for (int32_t x = 0; x < w; x++) {
            uint32_t sr = 0, sg = 0, sb = 0, cnt = 0;
            int32_t xoff = x * 4;
            for (int32_t k = 0; k <= b_end; k++) {
                const uint8_t *p = tmp + (int64_t)k * tmp_stride + xoff;
                sr += p[0]; sg += p[1]; sb += p[2];
                cnt++;
            }
            for (int32_t y = 0; y < h; y++) {
                uint8_t *o = dst + (int64_t)y * dst_stride + xoff;
                o[0] = pix_round_div(sr, cnt);
                o[1] = pix_round_div(sg, cnt);
                o[2] = pix_round_div(sb, cnt);
                o[3] = 0xFF;
                int32_t out_y = y - radius;
                int32_t in_y = y + radius + 1;
                if (out_y >= 0) {
                    const uint8_t *p = tmp + (int64_t)out_y * tmp_stride + xoff;
                    sr -= p[0]; sg -= p[1]; sb -= p[2];
                    cnt--;
                }
                if (in_y < h) {
                    const uint8_t *p = tmp + (int64_t)in_y * tmp_stride + xoff;
                    sr += p[0]; sg += p[1]; sb += p[2];
                    cnt++;
                }
            }
        }
    } else {
        /* bpp == 1 (TYPE_BB8 灰度) */
        for (int32_t y = 0; y < h; y++) {
            const uint8_t *srow = src + (int64_t)y * src_stride;
            uint8_t *trow = tmp + (int64_t)y * tmp_stride;
            int32_t r_end = radius < w - 1 ? radius : w - 1;
            uint32_t sv = 0, cnt = 0;
            for (int32_t k = 0; k <= r_end; k++) {
                sv += srow[k];
                cnt++;
            }
            for (int32_t x = 0; x < w; x++) {
                trow[x] = pix_round_div(sv, cnt);
                int32_t out_x = x - radius;
                int32_t in_x = x + radius + 1;
                if (out_x >= 0) { sv -= srow[out_x]; cnt--; }
                if (in_x < w)   { sv += srow[in_x];  cnt++; }
            }
        }
        int32_t b_end = radius < h - 1 ? radius : h - 1;
        for (int32_t x = 0; x < w; x++) {
            uint32_t sv = 0, cnt = 0;
            for (int32_t k = 0; k <= b_end; k++) {
                sv += tmp[(int64_t)k * tmp_stride + x];
                cnt++;
            }
            for (int32_t y = 0; y < h; y++) {
                dst[(int64_t)y * dst_stride + x] = pix_round_div(sv, cnt);
                int32_t out_y = y - radius;
                int32_t in_y = y + radius + 1;
                if (out_y >= 0) { sv -= tmp[(int64_t)out_y * tmp_stride + x]; cnt--; }
                if (in_y < h)   { sv += tmp[(int64_t)in_y * tmp_stride + x];  cnt++; }
            }
        }
    }
    return 0;
}

/* 原地 RGB32 夜间压暗：每像素前 3 字节查 256 字节 LUT，alpha 字节不变。
 * LUT 按 math.floor(v * factor) 构造（v in 0..255），零像素循环浮点开销。
 */
static int32_t codec_rgb32_darken(uint8_t *data, int32_t w, int32_t h, int32_t stride, double factor) {
    if (!data || w <= 0 || h <= 0 || stride < w * 4) return -1;
    uint8_t lut[256];
    for (int32_t i = 0; i < 256; i++) {
        double v = (double)i * factor;
        int32_t iv = (int32_t)v;
        if (v < (double)iv) iv--;
        if (iv < 0) iv = 0;
        if (iv > 255) iv = 255;
        lut[i] = (uint8_t)iv;
    }
    for (int32_t y = 0; y < h; y++) {
        uint8_t *row = data + (int64_t)y * stride;
        for (int32_t x = 0; x < w; x++) {
            uint8_t *p = row + x * 4;
            p[0] = lut[p[0]];
            p[1] = lut[p[1]];
            p[2] = lut[p[2]];
        }
    }
    return 0;
}
