/* 字形粗筛点积与像素采样。算术和采样边界与 utils/glyph.lua 的 Lua 路径一致。
 * 不分配内存，不依赖 libc/libm（跨平台 nostdlib / freestanding）。
 * int8 乘积先提升到 int32 再累加，上界 256*127*127 放得进 int32。
 * 采样坐标在字形外框内，恒非负；floor/ceil 用截断实现，对应 Lua math.*。
 * 禁止 fast-math。
 */

typedef signed char int8_t;
typedef unsigned char uint8_t;
typedef int int32_t;

/* x >= 0 时与 Lua math.floor / math.ceil 一致。 */
static int32_t floor_nonneg(double x) { return (int32_t)x; }

static int32_t ceil_nonneg(double x) {
    int32_t i = (int32_t)x;
    return (x == (double)i) ? i : i + 1;
}

int32_t moon_glyph_dot(const int8_t *a, const int8_t *b, int32_t n) {
    int32_t s = 0;
    for (int32_t k = 0; k < n; k++) s += (int32_t)a[k] * (int32_t)b[k];
    return s;
}

void moon_glyph_coarse(const int8_t *query, const int8_t *sigs, const int32_t *cands, int32_t count,
                       int32_t stride, int32_t coarse_off, int32_t len, int32_t *scores) {
    for (int32_t i = 0; i < count; i++) {
        const int8_t *p = sigs + (cands[i] - 1) * stride + coarse_off;
        scores[i] = moon_glyph_dot(query, p, len);
    }
}

void moon_glyph_samples(const uint8_t *pixels, int32_t stride, int32_t x0, int32_t y0, int32_t cw,
                        int32_t ch, int32_t n, int32_t *sums, int32_t *counts) {
    for (int32_t j = 0; j < n; j++) {
        double ya = (double)y0 + (double)j * (double)ch / (double)n;
        double yb = (double)y0 + (double)(j + 1) * (double)ch / (double)n;
        int32_t y_from = floor_nonneg(ya);
        int32_t y_to = ceil_nonneg(yb) - 1;
        if (y_to < y_from) y_to = y_from;
        for (int32_t i = 0; i < n; i++) {
            double xa = (double)x0 + (double)i * (double)cw / (double)n;
            double xb = (double)x0 + (double)(i + 1) * (double)cw / (double)n;
            int32_t x_from = floor_nonneg(xa);
            int32_t x_to = ceil_nonneg(xb) - 1;
            if (x_to < x_from) x_to = x_from;
            int32_t acc = 0, cnt = 0;
            for (int32_t y = y_from; y <= y_to; y++) {
                const uint8_t *row = pixels + y * stride;
                for (int32_t x = x_from; x <= x_to; x++) {
                    acc += row[x];
                    cnt++;
                }
            }
            int32_t o = j * n + i;
            sums[o] = acc;
            counts[o] = cnt;
        }
    }
}
