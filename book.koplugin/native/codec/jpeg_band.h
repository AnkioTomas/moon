/* freestanding 基线 SOF0 JPEG 无损 MCU 行条带抽取器。
 * 零 malloc，单遍流式扫描：
 *   - row < first_row：仅跟踪 DC 预测器与 RST 标记，零系数存储；
 *   - first_row <= row < last_row：逐块解码到栈上 int16_t[64] 并立即重打包写入输出缓冲。
 * 仅支持 SOF0 基线、8-bit、1 或 3 分量；渐进 / CMYK / 算术编码 / 非法头返回 -1。
 * 输出缓冲不足返回 -2（调用方扩容重试）；成功返回输出 JPEG 字节数（> 0）。
 */

#define JB_FAST_BITS 8
#define JB_FAST_SIZE (1 << JB_FAST_BITS)

typedef struct {
    int32_t valid;
    int32_t min_code[17];
    int32_t max_code[17];
    int32_t valptr[17];
    uint8_t values[256];
    uint8_t fast_sym[JB_FAST_SIZE];
    uint8_t fast_len[JB_FAST_SIZE]; /* 0 表示码长 > 8 或无码 */
    uint16_t enc_code[256];
    uint8_t enc_len[256];
} jb_huff;

typedef struct {
    uint8_t id;
    uint8_t h;
    uint8_t v;
    uint8_t qt;
    uint8_t td;
    uint8_t ta;
} jb_comp;

typedef struct {
    const uint8_t *data;
    int32_t len;
    int32_t pos;
    uint32_t bits;
    int32_t nbits;
    int32_t ended;
} jb_reader;

typedef struct {
    uint8_t *out;
    int32_t cap;
    int32_t pos;
    uint32_t bits;
    int32_t nbits;
    int32_t overflow;
} jb_writer;

static int32_t jb_build_huff(jb_huff *h, const uint8_t bits[16], const uint8_t *vals, int32_t total) {
    mc_zero((uint8_t *)h, (int32_t)sizeof(jb_huff));
    int32_t code = 0, k = 0;
    for (int32_t len = 1; len <= 16; len++) {
        int32_t cnt = bits[len - 1];
        if (cnt > 0) {
            h->min_code[len] = code;
            h->valptr[len] = k;
            for (int32_t n = 0; n < cnt; n++) {
                if (k >= total || k >= 256) return 0;
                uint8_t sym = vals[k];
                h->values[k] = sym;
                h->enc_code[sym] = (uint16_t)code;
                h->enc_len[sym] = (uint8_t)len;
                if (len <= JB_FAST_BITS) {
                    int32_t shift = JB_FAST_BITS - len;
                    int32_t base = code << shift;
                    int32_t span = 1 << shift;
                    for (int32_t j = 0; j < span; j++) {
                        h->fast_sym[base + j] = sym;
                        h->fast_len[base + j] = (uint8_t)len;
                    }
                }
                k++;
                code++;
            }
            h->max_code[len] = code - 1;
        } else {
            h->min_code[len] = -1;
            h->max_code[len] = -1;
            h->valptr[len] = k;
        }
        code <<= 1;
    }
    h->valid = 1;
    return 1;
}

static void jb_fill(jb_reader *r, int32_t need) {
    while (r->nbits < need && !r->ended) {
        if (r->pos >= r->len) {
            r->ended = 1;
            break;
        }
        uint8_t b = r->data[r->pos++];
        if (b == 0xFF) {
            if (r->pos >= r->len) {
                r->pos--;
                r->ended = 1;
                break;
            }
            uint8_t nxt = r->data[r->pos];
            if (nxt == 0x00) {
                r->pos++;
                r->bits = (r->bits << 8) | 0xFFu;
                r->nbits += 8;
            } else {
                r->pos--;
                r->ended = 1;
                break;
            }
        } else {
            r->bits = (r->bits << 8) | (uint32_t)b;
            r->nbits += 8;
        }
    }
}

static int32_t jb_read_bits(jb_reader *r, int32_t n) {
    if (n == 0) return 0;
    if (r->nbits < n) jb_fill(r, n);
    if (r->nbits < n) return -1;
    r->nbits -= n;
    return (int32_t)((r->bits >> r->nbits) & ((1u << n) - 1u));
}

static int32_t jb_decode_huff(jb_reader *r, const jb_huff *h) {
    if (r->nbits < JB_FAST_BITS) jb_fill(r, 16);
    if (r->nbits >= JB_FAST_BITS) {
        uint32_t idx = (r->bits >> (r->nbits - JB_FAST_BITS)) & (JB_FAST_SIZE - 1u);
        uint8_t flen = h->fast_len[idx];
        if (flen != 0) {
            r->nbits -= flen;
            return (int32_t)h->fast_sym[idx];
        }
    }
    int32_t code = 0;
    for (int32_t len = 1; len <= 16; len++) {
        if (r->nbits < 1) jb_fill(r, 8);
        if (r->nbits < 1) return -1;
        r->nbits--;
        int32_t bit = (int32_t)((r->bits >> r->nbits) & 1u);
        code = (code << 1) | bit;
        if (h->max_code[len] >= 0 && code <= h->max_code[len]) {
            int32_t idx = h->valptr[len] + (code - h->min_code[len]);
            if (idx < 0 || idx >= 256) return -1;
            return (int32_t)h->values[idx];
        }
    }
    return -1;
}

static int32_t jb_extend(int32_t v, int32_t nbits) {
    if (nbits == 0) return 0;
    int32_t vt = 1 << (nbits - 1);
    if (v < vt) return v - ((1 << nbits) - 1);
    return v;
}

static int32_t jb_consume_restart(jb_reader *r) {
    r->bits = 0;
    r->nbits = 0;
    r->ended = 0;
    while (r->pos < r->len && r->data[r->pos] != 0xFF) r->pos++;
    while (r->pos + 1 < r->len && r->data[r->pos] == 0xFF && r->data[r->pos + 1] == 0xFF) r->pos++;
    if (r->pos + 1 >= r->len || r->data[r->pos] != 0xFF) return 0;
    uint8_t m = r->data[r->pos + 1];
    if (m < 0xD0 || m > 0xD7) return 0;
    r->pos += 2;
    return 1;
}

/* 仅更新 DC 预测器并跳过 AC 系数（row < first_row 热路径） */
static int32_t jb_skip_block(jb_reader *r, const jb_huff *dc, const jb_huff *ac, int32_t *pred) {
    int32_t cat = jb_decode_huff(r, dc);
    if (cat < 0 || cat > 11) return 0;
    int32_t diff = 0;
    if (cat > 0) {
        int32_t v = jb_read_bits(r, cat);
        if (v < 0) return 0;
        diff = jb_extend(v, cat);
    }
    *pred += diff;
    int32_t k = 1;
    while (k < 64) {
        int32_t rs = jb_decode_huff(r, ac);
        if (rs < 0) return 0;
        if (rs == 0) break; /* EOB */
        int32_t run = rs >> 4;
        int32_t size = rs & 0x0F;
        if (size == 0) {
            if (run != 15) return 0;
            k += 16;
        } else {
            k += run;
            if (k >= 64) return 0;
            int32_t v = jb_read_bits(r, size);
            if (v < 0) return 0;
            k++;
        }
    }
    return 1;
}

static int32_t jb_decode_block(jb_reader *r, const jb_huff *dc, const jb_huff *ac,
                               int32_t *pred, int16_t coeffs[64]) {
    for (int32_t i = 0; i < 64; i++) coeffs[i] = 0;
    int32_t cat = jb_decode_huff(r, dc);
    if (cat < 0 || cat > 11) return 0;
    int32_t diff = 0;
    if (cat > 0) {
        int32_t v = jb_read_bits(r, cat);
        if (v < 0) return 0;
        diff = jb_extend(v, cat);
    }
    *pred += diff;
    coeffs[0] = (int16_t)(*pred);
    int32_t k = 1;
    while (k < 64) {
        int32_t rs = jb_decode_huff(r, ac);
        if (rs < 0) return 0;
        if (rs == 0) break;
        int32_t run = rs >> 4;
        int32_t size = rs & 0x0F;
        if (size == 0) {
            if (run != 15) return 0;
            k += 16;
        } else {
            k += run;
            if (k >= 64) return 0;
            int32_t v = jb_read_bits(r, size);
            if (v < 0) return 0;
            coeffs[k] = (int16_t)jb_extend(v, size);
            k++;
        }
    }
    return 1;
}

static void jb_emit_byte(jb_writer *w, uint8_t b) {
    if (b == 0xFF) {
        if (w->pos + 2 > w->cap) { w->overflow = 1; return; }
        w->out[w->pos++] = 0xFF;
        w->out[w->pos++] = 0x00;
    } else {
        if (w->pos + 1 > w->cap) { w->overflow = 1; return; }
        w->out[w->pos++] = b;
    }
}

static void jb_write_bits(jb_writer *w, uint32_t val, int32_t n) {
    if (n <= 0 || w->overflow) return;
    w->bits = (w->bits << n) | (val & ((1u << n) - 1u));
    w->nbits += n;
    while (w->nbits >= 8) {
        w->nbits -= 8;
        jb_emit_byte(w, (uint8_t)((w->bits >> w->nbits) & 0xFFu));
    }
    if (w->nbits == 0) w->bits = 0;
    else w->bits &= (1u << w->nbits) - 1u;
}

static void jb_write_raw(jb_writer *w, const uint8_t *src, int32_t n) {
    if (w->overflow) return;
    if (w->pos + n > w->cap) { w->overflow = 1; return; }
    for (int32_t i = 0; i < n; i++) w->out[w->pos++] = src[i];
}

static int32_t jb_bit_size(int32_t v) {
    int32_t a = v < 0 ? -v : v;
    int32_t n = 0;
    while (a > 0) { a >>= 1; n++; }
    return n;
}

static int32_t jb_encode_block(jb_writer *w, const jb_huff *dc, const jb_huff *ac,
                               const int16_t coeffs[64], int32_t *enc_pred) {
    int32_t diff = (int32_t)coeffs[0] - *enc_pred;
    *enc_pred = (int32_t)coeffs[0];
    int32_t cat = jb_bit_size(diff);
    if (cat > 11 || dc->enc_len[cat] == 0) return 0;
    jb_write_bits(w, dc->enc_code[cat], dc->enc_len[cat]);
    if (cat > 0) {
        int32_t v = diff < 0 ? diff + ((1 << cat) - 1) : diff;
        jb_write_bits(w, (uint32_t)v, cat);
    }

    int32_t zero_run = 0;
    for (int32_t k = 1; k < 64; k++) {
        int32_t v = coeffs[k];
        if (v == 0) {
            zero_run++;
        } else {
            while (zero_run >= 16) {
                if (ac->enc_len[0xF0] == 0) return 0;
                jb_write_bits(w, ac->enc_code[0xF0], ac->enc_len[0xF0]);
                zero_run -= 16;
            }
            int32_t sz = jb_bit_size(v);
            if (sz > 10) return 0;
            uint8_t sym = (uint8_t)((zero_run << 4) | sz);
            if (ac->enc_len[sym] == 0) return 0;
            jb_write_bits(w, ac->enc_code[sym], ac->enc_len[sym]);
            int32_t ev = v < 0 ? v + ((1 << sz) - 1) : v;
            jb_write_bits(w, (uint32_t)ev, sz);
            zero_run = 0;
        }
    }
    if (zero_run > 0) {
        if (ac->enc_len[0x00] == 0) return 0;
        jb_write_bits(w, ac->enc_code[0x00], ac->enc_len[0x00]);
    }
    return 1;
}

typedef struct {
    jb_huff dc[4];
    jb_huff ac[4];
    jb_comp comps[3];
} jb_ctx;

/* 从基准 JPEG 抽出覆盖 [y, y+h) 的 MCU 对齐条带。
 * 成功返回输出 JPEG 字节数（> 0），并写 *aligned_y / *aligned_h；
 * 缓冲不足返回 -2；不支持或畸形 JPEG 返回 -1。
 */
static int32_t codec_jpeg_extract_band(const uint8_t *src, int32_t src_len,
                                       int32_t y, int32_t h,
                                       uint8_t *out, int32_t out_cap,
                                       int32_t *aligned_y, int32_t *aligned_h) {
    if (!src || !out || !aligned_y || !aligned_h) return -1;
    if (src_len < 4 || out_cap < 4 || y < 0 || h < 1) return -1;
    if (src[0] != 0xFF || src[1] != 0xD8) return -1;

    jb_ctx ctx;
    mc_zero((uint8_t *)&ctx, (int32_t)sizeof(jb_ctx));

    int32_t width = 0, height = 0, nf = 0, dri = 0;
    int32_t sof_out_pos = -1;
    int32_t scan_start = -1;

    jb_writer w;
    w.out = out;
    w.cap = out_cap;
    w.pos = 0;
    w.bits = 0;
    w.nbits = 0;
    w.overflow = 0;

    /* 写 SOI */
    jb_write_raw(&w, src, 2);

    int32_t i = 2;
    while (i < src_len) {
        if (src[i] != 0xFF) return -1;
        while (i + 1 < src_len && src[i] == 0xFF && src[i + 1] == 0xFF) i++;
        if (i + 1 >= src_len) return -1;
        uint8_t marker = src[i + 1];

        if (marker == 0xDA) {
            if (i + 4 > src_len) return -1;
            int32_t seglen = (int32_t)mc_load_be16(src + i + 2);
            if (seglen < 6 || i + 2 + seglen > src_len) return -1;
            int32_t ns = src[i + 4];
            if (nf == 0 || ns != nf || seglen != 6 + 2 * ns) return -1;
            int32_t p = i + 5;
            for (int32_t c = 0; c < ns; c++) {
                uint8_t id = src[p];
                uint8_t dest = src[p + 1];
                int32_t found = 0;
                for (int32_t k = 0; k < nf; k++) {
                    if (ctx.comps[k].id == id) {
                        uint8_t td = (uint8_t)(dest >> 4);
                        uint8_t ta = (uint8_t)(dest & 0x0F);
                        if (td > 3 || ta > 3 || !ctx.dc[td].valid || !ctx.ac[ta].valid) return -1;
                        ctx.comps[k].td = td;
                        ctx.comps[k].ta = ta;
                        found = 1;
                        break;
                    }
                }
                if (!found) return -1;
                p += 2;
            }
            if (src[p] != 0 || src[p + 1] != 63 || src[p + 2] != 0) return -1;
            jb_write_raw(&w, src + i, 2 + seglen);
            scan_start = i + 2 + seglen;
            break;
        }
        if (marker == 0xD9) return -1;
        if ((marker >= 0xD0 && marker <= 0xD8) || marker == 0x01) {
            i += 2;
            continue;
        }
        if (i + 4 > src_len) return -1;
        int32_t seglen = (int32_t)mc_load_be16(src + i + 2);
        if (seglen < 2 || i + 2 + seglen > src_len) return -1;

        if (marker == 0xC0) {
            if (seglen < 8) return -1;
            int32_t prec = src[i + 4];
            height = (int32_t)mc_load_be16(src + i + 5);
            width = (int32_t)mc_load_be16(src + i + 7);
            nf = src[i + 9];
            if (prec != 8 || width < 1 || height < 1 || (nf != 1 && nf != 3)) return -1;
            if (seglen != 8 + 3 * nf) return -1;
            int32_t p = i + 10;
            for (int32_t c = 0; c < nf; c++) {
                uint8_t hv = src[p + 1];
                uint8_t ch = (uint8_t)(hv >> 4);
                uint8_t cv = (uint8_t)(hv & 0x0F);
                if (ch < 1 || cv < 1 || ch > 4 || cv > 4) return -1;
                ctx.comps[c].id = src[p];
                ctx.comps[c].h = ch;
                ctx.comps[c].v = cv;
                ctx.comps[c].qt = src[p + 2];
                p += 3;
            }
            sof_out_pos = w.pos;
            jb_write_raw(&w, src + i, 2 + seglen);
        } else if ((marker >= 0xC1 && marker <= 0xCF) && marker != 0xC4) {
            return -1;
        } else if (marker == 0xC4) {
            int32_t p = i + 4;
            int32_t seg_end = i + 2 + seglen;
            while (p < seg_end) {
                if (p + 17 > seg_end) return -1;
                uint8_t tc_th = src[p];
                int32_t tc = tc_th >> 4;
                int32_t th = tc_th & 0x0F;
                if (tc > 1 || th > 3) return -1;
                const uint8_t *bits = src + p + 1;
                int32_t total = 0;
                for (int32_t k = 0; k < 16; k++) total += bits[k];
                p += 17;
                if (total > 256 || p + total > seg_end) return -1;
                jb_huff *dst_h = (tc == 0) ? &ctx.dc[th] : &ctx.ac[th];
                if (!jb_build_huff(dst_h, bits, src + p, total)) return -1;
                p += total;
            }
            jb_write_raw(&w, src + i, 2 + seglen);
        } else if (marker == 0xDD) {
            if (seglen != 4) return -1;
            dri = (int32_t)mc_load_be16(src + i + 4);
            /* 输出不保留 DRI，与纯 Lua 版一致 */
        } else {
            jb_write_raw(&w, src + i, 2 + seglen);
        }
        i += 2 + seglen;
    }

    if (scan_start < 0 || sof_out_pos < 0 || nf == 0) return -1;
    if (w.overflow) return -2;

    int32_t max_h = 1, max_v = 1;
    for (int32_t c = 0; c < nf; c++) {
        if (ctx.comps[c].h > max_h) max_h = ctx.comps[c].h;
        if (ctx.comps[c].v > max_v) max_v = ctx.comps[c].v;
    }
    int32_t mcu_w = 8 * max_h;
    int32_t mcu_h = 8 * max_v;
    if (y >= height) return -1;
    int32_t src_end = y + h;
    if (src_end > height) src_end = height;
    if (src_end <= y) return -1;

    int32_t first_row = y / mcu_h;
    int32_t last_row = (src_end + mcu_h - 1) / mcu_h;
    int32_t total_rows = (height + mcu_h - 1) / mcu_h;
    int32_t total_cols = (width + mcu_w - 1) / mcu_w;
    if (last_row > total_rows) last_row = total_rows;
    if (first_row >= last_row) return -1;

    int32_t ay = first_row * mcu_h;
    int32_t out_h = (last_row - first_row) * mcu_h;
    if (ay + out_h > height) out_h = height - ay;

    /* 回填 SOF0 里的输出高度 */
    mc_store_be16(out + sof_out_pos + 5, (uint16_t)out_h);

    jb_reader r;
    r.data = src;
    r.len = src_len;
    r.pos = scan_start;
    r.bits = 0;
    r.nbits = 0;
    r.ended = 0;

    int32_t preds[3] = { 0, 0, 0 };
    int32_t enc_preds[3] = { 0, 0, 0 };
    int16_t coeffs[64];
    int32_t mcu_count = 0;

    for (int32_t row = 0; row < last_row; row++) {
        int32_t keep = (row >= first_row);
        for (int32_t col = 0; col < total_cols; col++) {
            if (dri > 0 && mcu_count > 0 && (mcu_count % dri) == 0) {
                if (!jb_consume_restart(&r)) return -1;
                for (int32_t c = 0; c < nf; c++) preds[c] = 0;
            }
            for (int32_t c = 0; c < nf; c++) {
                const jb_huff *dc = &ctx.dc[ctx.comps[c].td];
                const jb_huff *ac = &ctx.ac[ctx.comps[c].ta];
                int32_t blocks = (int32_t)ctx.comps[c].h * (int32_t)ctx.comps[c].v;
                for (int32_t b = 0; b < blocks; b++) {
                    if (!keep) {
                        if (!jb_skip_block(&r, dc, ac, &preds[c])) return -1;
                    } else {
                        if (!jb_decode_block(&r, dc, ac, &preds[c], coeffs)) return -1;
                        if (!jb_encode_block(&w, dc, ac, coeffs, &enc_preds[c])) return -1;
                        if (w.overflow) return -2;
                    }
                }
            }
            mcu_count++;
        }
    }

    /* 对齐剩余 bit（补 1）并写 EOI */
    if (w.nbits > 0) {
        int32_t pad = 8 - w.nbits;
        jb_write_bits(&w, (1u << pad) - 1u, pad);
    }
    uint8_t eoi[2] = { 0xFF, 0xD9 };
    jb_write_raw(&w, eoi, 2);
    if (w.overflow) return -2;

    *aligned_y = ay;
    *aligned_h = out_h;
    return w.pos;
}
