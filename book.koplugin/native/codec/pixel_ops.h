/* 图像像素算子：O(1)/像素可分离盒式模糊、RGB32 夜间压暗查表、半透明叠色、透明背景合成。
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

/* 半透明纯色叠到已有像素：out = floor(v * (1 - alpha) + c * alpha + 0.5)。
 * alpha 与颜色在整块内不变，每通道先算 256 项查表。分步赋值是为了不让编译器合成 FMA，
 * 保证舍入与 Lua 版逐位一致。bpp 为 4（前三字节 RGB，alpha 不动）或 1（只用 r）。
 */
static int32_t codec_blend_rect(uint8_t *data, int32_t stride, int32_t w, int32_t h, int32_t bpp,
                                int32_t r, int32_t g, int32_t b, double alpha) {
    if (!data || w <= 0 || h <= 0 || (bpp != 1 && bpp != 4) || stride < w * bpp) return -1;
    if (!(alpha >= 0.0 && alpha <= 1.0)) return -1;
    int32_t color[3] = { r, g, b };
    uint8_t lut[3][256];
    int32_t channels = bpp == 4 ? 3 : 1;
    double inv = 1.0 - alpha;
    for (int32_t c = 0; c < channels; c++) {
        double add = (double)color[c] * alpha;
        for (int32_t i = 0; i < 256; i++) {
            double v = (double)i * inv;
            v = v + add;
            v = v + 0.5;
            int32_t iv = (int32_t)v;
            lut[c][i] = (uint8_t)(iv > 255 ? 255 : iv);
        }
    }
    for (int32_t y = 0; y < h; y++) {
        uint8_t *p = data + (int64_t)y * stride;
        if (bpp == 1) {
            for (int32_t x = 0; x < w; x++) p[x] = lut[0][p[x]];
        } else {
            for (int32_t x = 0; x < w; x++, p += 4) {
                p[0] = lut[0][p[0]];
                p[1] = lut[1][p[1]];
                p[2] = lut[2][p[2]];
            }
        }
    }
    return 0;
}

/* 透明背景两遍处理（RGB32，bg 为预乘 alpha 原图）：
 * first != 0：背景透明处压白并置不透明；
 * first == 0：主体没画过（仍等于压白值）的像素还原成背景的直通 alpha。
 */
static int32_t codec_alpha_pass(uint8_t *bb, const uint8_t *bg, int32_t w, int32_t h,
                                int32_t stride, int32_t first) {
    if (!bb || !bg || w <= 0 || h <= 0 || stride < w * 4) return -1;
    for (int32_t y = 0; y < h; y++) {
        uint8_t *d = bb + (int64_t)y * stride;
        const uint8_t *s = bg + (int64_t)y * stride;
        for (int32_t x = 0; x < w; x++, d += 4, s += 4) {
            int32_t a = s[3];
            if (a == 255) continue;
            int32_t r = s[0] + 255 - a, g = s[1] + 255 - a, b = s[2] + 255 - a;
            if (first) {
                d[0] = (uint8_t)r; d[1] = (uint8_t)g; d[2] = (uint8_t)b; d[3] = 255;
            } else if (d[0] == r && d[1] == g && d[2] == b) {
                double k = a > 0 ? 255.0 / (double)a : 0.0;
                for (int32_t c = 0; c < 3; c++) {
                    double v = (double)s[c] * k;
                    v = v + 0.5;
                    d[c] = v >= 255.0 ? 255 : (uint8_t)(int32_t)v;
                }
                d[3] = (uint8_t)a;
            }
        }
    }
    return 0;
}
