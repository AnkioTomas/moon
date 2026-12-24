/* freestanding 流式 deflate / zlib / gzip 解压器（RFC 1950 / 1951 / 1952）。
 * 零 malloc：全部状态（含 32KB 滑窗与 9-bit 哈夫曼快表）位于调用方提供的缓冲区中。
 * 支持任意分块推送输入与任意大小输出缓冲，适合几十 MB CJK 字体在低内存设备流式解压。
 */

#define INF_WIN_SIZE 32768
#define INF_WIN_MASK 32767
#define INF_FAST_BITS 9
#define INF_FAST_SIZE (1 << INF_FAST_BITS)
#define INF_FAST_MASK (INF_FAST_SIZE - 1)
#define INF_MAX_BITS 15

#define INF_OK 0
#define INF_DONE 1
#define INF_NEED_INPUT 2
#define INF_ERR_ARG -2
#define INF_ERR_DATA -3

enum {
    INF_MODE_RAW = 0,
    INF_MODE_ZLIB = 1,
    INF_MODE_GZIP = 2,
    INF_MODE_AUTO = 3
};

enum {
    INF_ST_HEAD = 0,
    INF_ST_ZLIB_HEAD,
    INF_ST_GZIP_HEAD,
    INF_ST_GZIP_EXTRA_LEN,
    INF_ST_GZIP_EXTRA,
    INF_ST_GZIP_NAME,
    INF_ST_GZIP_COMMENT,
    INF_ST_GZIP_HCRC,
    INF_ST_BLOCK_HDR,
    INF_ST_STORED_LEN,
    INF_ST_STORED_DATA,
    INF_ST_DYN_HDR,
    INF_ST_DYN_CLEN,
    INF_ST_DYN_LENS,
    INF_ST_LIT,
    INF_ST_LEN_EXTRA,
    INF_ST_DIST,
    INF_ST_DIST_EXTRA,
    INF_ST_MATCH,
    INF_ST_TRAILER,
    INF_ST_DONE,
    INF_ST_ERROR
};

typedef struct {
    uint16_t fast[INF_FAST_SIZE]; /* (sym << 4) | len; 0 表示码长 > 9 走慢表 */
    uint16_t count[INF_MAX_BITS + 1];
    uint16_t symbol[320];
} inf_huff;

typedef struct {
    int32_t state;
    int32_t mode;
    int32_t actual_mode;
    int32_t bfinal;

    uint64_t bitbuf;
    int32_t bitcnt;

    /* 32KB 滑窗 */
    uint8_t win[INF_WIN_SIZE];
    uint32_t wpos;
    uint32_t total_out;

    /* 校验和 */
    uint32_t adler_s1;
    uint32_t adler_s2;
    uint32_t crc;
    int32_t want_adler;
    int32_t want_crc;

    /* 头/尾临时字节收集 */
    uint8_t tmp[12];
    int32_t tmp_need;
    int32_t tmp_have;
    int32_t gz_flags;
    int32_t gz_extra_left;

    /* stored 块剩余字节 */
    int32_t stored_left;

    /* 动态哈夫曼表构造状态 */
    int32_t nlit;
    int32_t ndist;
    int32_t nclen;
    int32_t lens_idx;
    uint8_t lens[320];

    /* 匹配拷贝状态 */
    int32_t match_len;
    int32_t match_dist;
    int32_t len_sym;
    int32_t dist_sym;

    inf_huff lit_huff;
    inf_huff dist_huff;
} inf_state;

/* 静态查表：IEEE 802.3 CRC32（256 项，零运行期初始化竞态） */
static uint32_t inf_crc32_update(uint32_t crc, const uint8_t *buf, int32_t len) {
    static const uint32_t tbl[16] = {
        0x00000000u, 0x1db71064u, 0x3b6e20c8u, 0x26d930acu,
        0x76dc4190u, 0x6b6b51f4u, 0x4db26158u, 0x5005713cu,
        0xedb88320u, 0xf00f9344u, 0xd6d6a3e8u, 0xcb61b38cu,
        0x9b64c2b0u, 0x86d3d2d4u, 0xa00ae278u, 0xbdbdf21cu
    };
    for (int32_t i = 0; i < len; i++) {
        crc ^= buf[i];
        crc = (crc >> 4) ^ tbl[crc & 0x0fu];
        crc = (crc >> 4) ^ tbl[crc & 0x0fu];
    }
    return crc;
}

static void inf_adler32_update(uint32_t *ps1, uint32_t *ps2, const uint8_t *buf, int32_t len) {
    uint32_t s1 = *ps1, s2 = *ps2;
    int32_t i = 0;
    while (i < len) {
        int32_t blk = len - i;
        if (blk > 5552) blk = 5552;
        int32_t end = i + blk;
        for (; i < end; i++) {
            s1 += buf[i];
            s2 += s1;
        }
        s1 %= 65521u;
        s2 %= 65521u;
    }
    *ps1 = s1;
    *ps2 = s2;
}

static const uint16_t INF_LEN_BASE[29] = {
    3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31,
    35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258
};
static const uint8_t INF_LEN_EXTRA[29] = {
    0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2,
    3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0
};
static const uint16_t INF_DIST_BASE[30] = {
    1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193,
    257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577
};
static const uint8_t INF_DIST_EXTRA[30] = {
    0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6,
    7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13
};
static const uint8_t INF_CLEN_ORDER[19] = {
    16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15
};

static uint32_t inf_rev16(uint32_t v, int32_t bits) {
    uint32_t r = 0;
    for (int32_t i = 0; i < bits; i++) {
        r = (r << 1) | (v & 1u);
        v >>= 1;
    }
    return r;
}

/* 构造哈夫曼表（同时建 9-bit 快表与规范慢表）。返回 0 成功，-1 非法（超满树）。 */
static int32_t inf_build_huff(inf_huff *h, const uint8_t *lens, int32_t n) {
    uint16_t offs[INF_MAX_BITS + 1];
    for (int32_t i = 0; i <= INF_MAX_BITS; i++) h->count[i] = 0;
    for (int32_t i = 0; i < INF_FAST_SIZE; i++) h->fast[i] = 0;

    for (int32_t i = 0; i < n; i++) {
        if (lens[i] > INF_MAX_BITS) return -1;
        h->count[lens[i]]++;
    }
    if (h->count[0] == n) return 0; /* 全零表允许（如全未使用的距离表） */

    int32_t left = 1;
    for (int32_t len = 1; len <= INF_MAX_BITS; len++) {
        left <<= 1;
        left -= h->count[len];
        if (left < 0) return -1; /* over-subscribed */
    }

    offs[1] = 0;
    for (int32_t len = 1; len < INF_MAX_BITS; len++) {
        offs[len + 1] = (uint16_t)(offs[len] + h->count[len]);
    }
    for (int32_t sym = 0; sym < n; sym++) {
        uint8_t l = lens[sym];
        if (l != 0) h->symbol[offs[l]++] = (uint16_t)sym;
    }

    /* 填充 9-bit LSB-first 快表 */
    uint32_t code = 0;
    int32_t idx = 0;
    for (int32_t len = 1; len <= INF_MAX_BITS; len++) {
        uint16_t cnt = h->count[len];
        if (len <= INF_FAST_BITS) {
            uint32_t step = 1u << len;
            for (int32_t j = 0; j < cnt; j++) {
                uint16_t sym = h->symbol[idx++];
                uint32_t rev = inf_rev16(code, len);
                uint16_t entry = (uint16_t)((sym << 4) | (uint32_t)len);
                for (uint32_t slot = rev; slot < INF_FAST_SIZE; slot += step) {
                    h->fast[slot] = entry;
                }
                code++;
            }
        } else {
            idx += cnt;
            code += cnt;
        }
        code <<= 1;
    }
    return 0;
}

static void inf_build_fixed(inf_state *s) {
    uint8_t l[288];
    int32_t i = 0;
    for (; i < 144; i++) l[i] = 8;
    for (; i < 256; i++) l[i] = 9;
    for (; i < 280; i++) l[i] = 7;
    for (; i < 288; i++) l[i] = 8;
    inf_build_huff(&s->lit_huff, l, 288);
    for (i = 0; i < 32; i++) l[i] = 5;
    inf_build_huff(&s->dist_huff, l, 32);
}

static int32_t inf_state_size(void) {
    return (int32_t)sizeof(inf_state);
}

static int32_t inf_init(void *mem, int32_t window_bits) {
    if (!mem) return INF_ERR_ARG;
    inf_state *s = (inf_state *)mem;
    mc_zero((uint8_t *)s, (int32_t)sizeof(inf_state));
    if (window_bits < 0) {
        s->mode = INF_MODE_RAW;
        s->actual_mode = INF_MODE_RAW;
        s->state = INF_ST_BLOCK_HDR;
    } else if (window_bits >= 32) {
        s->mode = INF_MODE_AUTO;
        s->state = INF_ST_HEAD;
    } else if (window_bits >= 16) {
        s->mode = INF_MODE_GZIP;
        s->actual_mode = INF_MODE_GZIP;
        s->state = INF_ST_GZIP_HEAD;
        s->tmp_need = 10;
    } else {
        s->mode = INF_MODE_ZLIB;
        s->actual_mode = INF_MODE_ZLIB;
        s->state = INF_ST_ZLIB_HEAD;
        s->tmp_need = 2;
    }
    s->adler_s1 = 1;
    s->adler_s2 = 0;
    s->crc = 0xFFFFFFFFu;
    return INF_OK;
}

/* 向 bitbuf 补齐字节（至少尽量补到 >= 32 bit） */
static void inf_refill(inf_state *s, const uint8_t *in, int32_t in_len, int32_t *in_pos) {
    while (s->bitcnt <= 56 && *in_pos < in_len) {
        s->bitbuf |= ((uint64_t)in[(*in_pos)++]) << s->bitcnt;
        s->bitcnt += 8;
    }
}

/* 从 bitbuf（已字节对齐后优先取缓冲字节）或输入流取 1 字节。成功返回 1，缺输入返回 0。 */
static int32_t inf_take_byte(inf_state *s, const uint8_t *in, int32_t in_len, int32_t *in_pos, uint8_t *out_b) {
    if (s->bitcnt >= 8) {
        *out_b = (uint8_t)(s->bitbuf & 0xFFu);
        s->bitbuf >>= 8;
        s->bitcnt -= 8;
        return 1;
    }
    if (*in_pos < in_len) {
        *out_b = in[(*in_pos)++];
        return 1;
    }
    return 0;
}

/* 解码一个哈夫曼符号。成功返回 >=0 符号；缺输入返回 -1（不消耗 bit）；坏码返回 -2。 */
static int32_t inf_decode_sym(inf_state *s, const inf_huff *h, const uint8_t *in, int32_t in_len, int32_t *in_pos) {
    if (s->bitcnt < 15) inf_refill(s, in, in_len, in_pos);
    if (s->bitcnt >= 1) {
        uint16_t entry = h->fast[s->bitbuf & INF_FAST_MASK];
        if (entry != 0) {
            int32_t blen = (int32_t)(entry & 0x0Fu);
            if (s->bitcnt >= blen) {
                s->bitbuf >>= blen;
                s->bitcnt -= blen;
                return (int32_t)(entry >> 4);
            }
            return -1;
        }
    }
    /* 慢路径：码长 > 9 或输入不足 9 bit */
    int32_t code = 0, first = 0, index = 0;
    for (int32_t len = 1; len <= INF_MAX_BITS; len++) {
        if (s->bitcnt < len) return -1;
        code = (code << 1) | (int32_t)((s->bitbuf >> (len - 1)) & 1u);
        int32_t cnt = h->count[len];
        if (code - cnt < first) {
            s->bitbuf >>= len;
            s->bitcnt -= len;
            return (int32_t)h->symbol[index + (code - first)];
        }
        index += cnt;
        first = (first + cnt) << 1;
    }
    return -2;
}

static void inf_update_sums(inf_state *s, const uint8_t *buf, int32_t n) {
    if (n <= 0) return;
    if (s->want_adler) inf_adler32_update(&s->adler_s1, &s->adler_s2, buf, n);
    if (s->want_crc) s->crc = inf_crc32_update(s->crc, buf, n);
    s->total_out += (uint32_t)n;
}

static int32_t inf_step(void *mem, const uint8_t *in, int32_t in_len, int32_t *in_used,
                        uint8_t *out, int32_t out_cap, int32_t *out_written) {
    if (!mem || !in_used || !out_written || in_len < 0 || out_cap < 0) return INF_ERR_ARG;
    if ((in_len > 0 && !in) || (out_cap > 0 && !out)) return INF_ERR_ARG;

    inf_state *s = (inf_state *)mem;
    int32_t ip = 0;
    int32_t op = 0;
    int32_t rc = INF_OK;

    for (;;) {
        switch (s->state) {
        case INF_ST_HEAD: {
            uint8_t b;
            if (!inf_take_byte(s, in, in_len, &ip, &b)) { rc = INF_NEED_INPUT; goto done; }
            s->tmp[0] = b;
            s->tmp_have = 1;
            if (b == 0x1F) {
                s->actual_mode = INF_MODE_GZIP;
                s->state = INF_ST_GZIP_HEAD;
                s->tmp_need = 10;
            } else {
                s->actual_mode = INF_MODE_ZLIB;
                s->state = INF_ST_ZLIB_HEAD;
                s->tmp_need = 2;
            }
            break;
        }
        case INF_ST_ZLIB_HEAD: {
            while (s->tmp_have < s->tmp_need) {
                uint8_t b;
                if (!inf_take_byte(s, in, in_len, &ip, &b)) { rc = INF_NEED_INPUT; goto done; }
                s->tmp[s->tmp_have++] = b;
            }
            uint8_t cmf = s->tmp[0], flg = s->tmp[1];
            if ((cmf & 0x0Fu) != 8 || (cmf >> 4) > 7 ||
                (((uint32_t)cmf * 256u + flg) % 31u) != 0 || (flg & 0x20u) != 0) {
                s->state = INF_ST_ERROR;
                rc = INF_ERR_DATA;
                goto done;
            }
            s->want_adler = 1;
            s->state = INF_ST_BLOCK_HDR;
            break;
        }
        case INF_ST_GZIP_HEAD: {
            while (s->tmp_have < s->tmp_need) {
                uint8_t b;
                if (!inf_take_byte(s, in, in_len, &ip, &b)) { rc = INF_NEED_INPUT; goto done; }
                s->tmp[s->tmp_have++] = b;
            }
            if (s->tmp[0] != 0x1F || s->tmp[1] != 0x8B || s->tmp[2] != 8 || (s->tmp[3] & 0xE0u) != 0) {
                s->state = INF_ST_ERROR;
                rc = INF_ERR_DATA;
                goto done;
            }
            s->gz_flags = s->tmp[3];
            s->want_crc = 1;
            if (s->gz_flags & 0x04) { s->tmp_have = 0; s->tmp_need = 2; s->state = INF_ST_GZIP_EXTRA_LEN; }
            else if (s->gz_flags & 0x08) s->state = INF_ST_GZIP_NAME;
            else if (s->gz_flags & 0x10) s->state = INF_ST_GZIP_COMMENT;
            else if (s->gz_flags & 0x02) { s->tmp_have = 0; s->tmp_need = 2; s->state = INF_ST_GZIP_HCRC; }
            else s->state = INF_ST_BLOCK_HDR;
            break;
        }
        case INF_ST_GZIP_EXTRA_LEN: {
            while (s->tmp_have < s->tmp_need) {
                uint8_t b;
                if (!inf_take_byte(s, in, in_len, &ip, &b)) { rc = INF_NEED_INPUT; goto done; }
                s->tmp[s->tmp_have++] = b;
            }
            s->gz_extra_left = (int32_t)s->tmp[0] | ((int32_t)s->tmp[1] << 8);
            s->state = INF_ST_GZIP_EXTRA;
            break;
        }
        case INF_ST_GZIP_EXTRA: {
            while (s->gz_extra_left > 0) {
                uint8_t b;
                if (!inf_take_byte(s, in, in_len, &ip, &b)) { rc = INF_NEED_INPUT; goto done; }
                s->gz_extra_left--;
            }
            if (s->gz_flags & 0x08) s->state = INF_ST_GZIP_NAME;
            else if (s->gz_flags & 0x10) s->state = INF_ST_GZIP_COMMENT;
            else if (s->gz_flags & 0x02) { s->tmp_have = 0; s->tmp_need = 2; s->state = INF_ST_GZIP_HCRC; }
            else s->state = INF_ST_BLOCK_HDR;
            break;
        }
        case INF_ST_GZIP_NAME: {
            for (;;) {
                uint8_t b;
                if (!inf_take_byte(s, in, in_len, &ip, &b)) { rc = INF_NEED_INPUT; goto done; }
                if (b == 0) break;
            }
            if (s->gz_flags & 0x10) s->state = INF_ST_GZIP_COMMENT;
            else if (s->gz_flags & 0x02) { s->tmp_have = 0; s->tmp_need = 2; s->state = INF_ST_GZIP_HCRC; }
            else s->state = INF_ST_BLOCK_HDR;
            break;
        }
        case INF_ST_GZIP_COMMENT: {
            for (;;) {
                uint8_t b;
                if (!inf_take_byte(s, in, in_len, &ip, &b)) { rc = INF_NEED_INPUT; goto done; }
                if (b == 0) break;
            }
            if (s->gz_flags & 0x02) { s->tmp_have = 0; s->tmp_need = 2; s->state = INF_ST_GZIP_HCRC; }
            else s->state = INF_ST_BLOCK_HDR;
            break;
        }
        case INF_ST_GZIP_HCRC: {
            while (s->tmp_have < s->tmp_need) {
                uint8_t b;
                if (!inf_take_byte(s, in, in_len, &ip, &b)) { rc = INF_NEED_INPUT; goto done; }
                s->tmp[s->tmp_have++] = b;
            }
            s->state = INF_ST_BLOCK_HDR;
            break;
        }
        case INF_ST_BLOCK_HDR: {
            if (s->bitcnt < 3) inf_refill(s, in, in_len, &ip);
            if (s->bitcnt < 3) { rc = INF_NEED_INPUT; goto done; }
            s->bfinal = (int32_t)(s->bitbuf & 1u);
            int32_t btype = (int32_t)((s->bitbuf >> 1) & 3u);
            s->bitbuf >>= 3;
            s->bitcnt -= 3;
            if (btype == 0) {
                int32_t drop = s->bitcnt & 7;
                s->bitbuf >>= drop;
                s->bitcnt -= drop;
                s->tmp_have = 0;
                s->tmp_need = 4;
                s->state = INF_ST_STORED_LEN;
            } else if (btype == 1) {
                inf_build_fixed(s);
                s->state = INF_ST_LIT;
            } else if (btype == 2) {
                s->state = INF_ST_DYN_HDR;
            } else {
                s->state = INF_ST_ERROR;
                rc = INF_ERR_DATA;
                goto done;
            }
            break;
        }
        case INF_ST_STORED_LEN: {
            while (s->tmp_have < 4) {
                uint8_t b;
                if (!inf_take_byte(s, in, in_len, &ip, &b)) { rc = INF_NEED_INPUT; goto done; }
                s->tmp[s->tmp_have++] = b;
            }
            uint32_t slen = (uint32_t)s->tmp[0] | ((uint32_t)s->tmp[1] << 8);
            uint32_t nlen = (uint32_t)s->tmp[2] | ((uint32_t)s->tmp[3] << 8);
            if ((slen ^ 0xFFFFu) != nlen) {
                s->state = INF_ST_ERROR;
                rc = INF_ERR_DATA;
                goto done;
            }
            s->stored_left = (int32_t)slen;
            s->state = INF_ST_STORED_DATA;
            break;
        }
        case INF_ST_STORED_DATA: {
            while (s->stored_left > 0) {
                if (op >= out_cap) { rc = INF_OK; goto done; }
                if (s->bitcnt >= 8) {
                    uint8_t b = (uint8_t)(s->bitbuf & 0xFFu);
                    s->bitbuf >>= 8;
                    s->bitcnt -= 8;
                    out[op++] = b;
                    s->win[s->wpos] = b;
                    s->wpos = (s->wpos + 1u) & INF_WIN_MASK;
                    s->stored_left--;
                } else {
                    int32_t avail_in = in_len - ip;
                    if (avail_in <= 0) { rc = INF_NEED_INPUT; goto done; }
                    int32_t avail_out = out_cap - op;
                    int32_t take = s->stored_left;
                    if (take > avail_in) take = avail_in;
                    if (take > avail_out) take = avail_out;
                    const uint8_t *src = in + ip;
                    uint8_t *dst = out + op;
                    uint32_t wp = s->wpos;
                    for (int32_t k = 0; k < take; k++) {
                        uint8_t b = src[k];
                        dst[k] = b;
                        s->win[wp] = b;
                        wp = (wp + 1u) & INF_WIN_MASK;
                    }
                    s->wpos = wp;
                    ip += take;
                    op += take;
                    s->stored_left -= take;
                }
            }
            if (s->bfinal) {
                if (s->actual_mode == INF_MODE_RAW) {
                    s->state = INF_ST_DONE;
                    rc = INF_DONE;
                    goto done;
                }
                s->tmp_have = 0;
                s->tmp_need = (s->actual_mode == INF_MODE_ZLIB) ? 4 : 8;
                s->state = INF_ST_TRAILER;
            } else {
                s->state = INF_ST_BLOCK_HDR;
            }
            break;
        }
        case INF_ST_DYN_HDR: {
            if (s->bitcnt < 14) inf_refill(s, in, in_len, &ip);
            if (s->bitcnt < 14) { rc = INF_NEED_INPUT; goto done; }
            s->nlit = (int32_t)(s->bitbuf & 0x1Fu) + 257;
            s->ndist = (int32_t)((s->bitbuf >> 5) & 0x1Fu) + 1;
            s->nclen = (int32_t)((s->bitbuf >> 10) & 0x0Fu) + 4;
            s->bitbuf >>= 14;
            s->bitcnt -= 14;
            if (s->nlit > 286 || s->ndist > 30) {
                s->state = INF_ST_ERROR;
                rc = INF_ERR_DATA;
                goto done;
            }
            for (int32_t i = 0; i < 19; i++) s->lens[i] = 0;
            s->lens_idx = 0;
            s->state = INF_ST_DYN_CLEN;
            break;
        }
        case INF_ST_DYN_CLEN: {
            while (s->lens_idx < s->nclen) {
                if (s->bitcnt < 3) inf_refill(s, in, in_len, &ip);
                if (s->bitcnt < 3) { rc = INF_NEED_INPUT; goto done; }
                s->lens[INF_CLEN_ORDER[s->lens_idx++]] = (uint8_t)(s->bitbuf & 7u);
                s->bitbuf >>= 3;
                s->bitcnt -= 3;
            }
            if (inf_build_huff(&s->lit_huff, s->lens, 19) != 0) {
                s->state = INF_ST_ERROR;
                rc = INF_ERR_DATA;
                goto done;
            }
            s->lens_idx = 0;
            s->state = INF_ST_DYN_LENS;
            break;
        }
        case INF_ST_DYN_LENS: {
            int32_t total = s->nlit + s->ndist;
            while (s->lens_idx < total) {
                if (s->bitcnt < 15) inf_refill(s, in, in_len, &ip);
                /* 预留足够 bit 避免 RLE 附加位不足导致回滚：最坏 7-bit 符号 + 7-bit 附加位 = 14 bit */
                uint64_t saved_buf = s->bitbuf;
                int32_t saved_cnt = s->bitcnt;
                int32_t sym = inf_decode_sym(s, &s->lit_huff, in, in_len, &ip);
                if (sym == -1) { rc = INF_NEED_INPUT; goto done; }
                if (sym < 0) { s->state = INF_ST_ERROR; rc = INF_ERR_DATA; goto done; }
                if (sym < 16) {
                    s->lens[s->lens_idx++] = (uint8_t)sym;
                } else {
                    int32_t extra = (sym == 16) ? 2 : (sym == 17 ? 3 : 7);
                    if (s->bitcnt < extra) inf_refill(s, in, in_len, &ip);
                    if (s->bitcnt < extra) {
                        s->bitbuf = saved_buf;
                        s->bitcnt = saved_cnt;
                        rc = INF_NEED_INPUT;
                        goto done;
                    }
                    int32_t rep = (int32_t)(s->bitbuf & ((1u << extra) - 1u));
                    s->bitbuf >>= extra;
                    s->bitcnt -= extra;
                    uint8_t val = 0;
                    if (sym == 16) {
                        if (s->lens_idx == 0) { s->state = INF_ST_ERROR; rc = INF_ERR_DATA; goto done; }
                        val = s->lens[s->lens_idx - 1];
                        rep += 3;
                    } else if (sym == 17) {
                        rep += 3;
                    } else {
                        rep += 11;
                    }
                    if (s->lens_idx + rep > total) {
                        s->state = INF_ST_ERROR;
                        rc = INF_ERR_DATA;
                        goto done;
                    }
                    for (int32_t k = 0; k < rep; k++) s->lens[s->lens_idx++] = val;
                }
            }
            if (s->lens[256] == 0) { s->state = INF_ST_ERROR; rc = INF_ERR_DATA; goto done; }
            if (inf_build_huff(&s->lit_huff, s->lens, s->nlit) != 0 ||
                inf_build_huff(&s->dist_huff, s->lens + s->nlit, s->ndist) != 0) {
                s->state = INF_ST_ERROR;
                rc = INF_ERR_DATA;
                goto done;
            }
            s->state = INF_ST_LIT;
            break;
        }
        case INF_ST_LIT: {
            /* 极速内循环（类似 zlib inffast）：输入余量 >= 16 且输出余量 >= 258 时，
             * 全程在寄存器中完成字面量与匹配拷贝，避免每次匹配回跳大 switch。 */
            {
                const uint16_t *lfast = s->lit_huff.fast;
                const uint16_t *dfast = s->dist_huff.fast;
                uint64_t bb = s->bitbuf;
                int32_t bc = s->bitcnt;
                uint32_t wp = s->wpos;
                uint8_t *win = s->win;
                int32_t in_fast_end = in_len - 16;
                int32_t out_fast_end = out_cap - 258;
                while (ip <= in_fast_end && op <= out_fast_end) {
                    if (bc < 32) {
                        bb |= ((uint64_t)in[ip] | ((uint64_t)in[ip + 1] << 8) |
                               ((uint64_t)in[ip + 2] << 16) | ((uint64_t)in[ip + 3] << 24)) << bc;
                        ip += 4;
                        bc += 32;
                    }
                    uint16_t e = lfast[bb & INF_FAST_MASK];
                    if (e == 0) break;
                    bb >>= (e & 0x0Fu);
                    bc -= (int32_t)(e & 0x0Fu);
                    uint32_t sym = e >> 4;
                    if (sym < 256u) {
                        uint8_t b = (uint8_t)sym;
                        out[op++] = b;
                        win[wp] = b;
                        wp = (wp + 1u) & INF_WIN_MASK;
                        continue;
                    }
                    if (sym == 256u) {
                        s->bitbuf = bb;
                        s->bitcnt = bc;
                        s->wpos = wp;
                        if (s->bfinal) {
                            int32_t drop = s->bitcnt & 7;
                            s->bitbuf >>= drop;
                            s->bitcnt -= drop;
                            if (s->actual_mode == INF_MODE_RAW) {
                                s->state = INF_ST_DONE;
                                rc = INF_DONE;
                                goto done;
                            }
                            s->tmp_have = 0;
                            s->tmp_need = (s->actual_mode == INF_MODE_ZLIB) ? 4 : 8;
                            s->state = INF_ST_TRAILER;
                        } else {
                            s->state = INF_ST_BLOCK_HDR;
                        }
                        goto lit_break;
                    }
                    uint32_t li = sym - 257u;
                    if (li >= 29u) {
                        s->bitbuf = bb; s->bitcnt = bc; s->wpos = wp;
                        s->state = INF_ST_ERROR; rc = INF_ERR_DATA; goto done;
                    }
                    int32_t leb = INF_LEN_EXTRA[li];
                    int32_t mlen = (int32_t)INF_LEN_BASE[li];
                    if (leb > 0) {
                        mlen += (int32_t)(bb & ((1u << leb) - 1u));
                        bb >>= leb;
                        bc -= leb;
                    }
                    if (bc < 32) {
                        bb |= ((uint64_t)in[ip] | ((uint64_t)in[ip + 1] << 8) |
                               ((uint64_t)in[ip + 2] << 16) | ((uint64_t)in[ip + 3] << 24)) << bc;
                        ip += 4;
                        bc += 32;
                    }
                    uint16_t de = dfast[bb & INF_FAST_MASK];
                    if (de == 0) {
                        s->bitbuf = bb; s->bitcnt = bc; s->wpos = wp;
                        s->match_len = mlen;
                        s->state = INF_ST_DIST;
                        goto lit_break;
                    }
                    bb >>= (de & 0x0Fu);
                    bc -= (int32_t)(de & 0x0Fu);
                    uint32_t di = de >> 4;
                    if (di >= 30u) {
                        s->bitbuf = bb; s->bitcnt = bc; s->wpos = wp;
                        s->state = INF_ST_ERROR; rc = INF_ERR_DATA; goto done;
                    }
                    int32_t deb = INF_DIST_EXTRA[di];
                    int32_t mdist = (int32_t)INF_DIST_BASE[di];
                    if (deb > 0) {
                        mdist += (int32_t)(bb & ((1u << deb) - 1u));
                        bb >>= deb;
                        bc -= deb;
                    }
                    uint32_t src_pos = (wp - (uint32_t)mdist) & INF_WIN_MASK;
                    uint8_t *dst = out + op;
                    for (int32_t k = 0; k < mlen; k++) {
                        uint8_t b = win[src_pos];
                        src_pos = (src_pos + 1u) & INF_WIN_MASK;
                        dst[k] = b;
                        win[wp] = b;
                        wp = (wp + 1u) & INF_WIN_MASK;
                    }
                    op += mlen;
                }
                s->bitbuf = bb;
                s->bitcnt = bc;
                s->wpos = wp;
            }
            /* 常规热循环：处理流末尾、缓冲边界或 > 9-bit 哈夫曼长码 */
            for (;;) {
                if (op >= out_cap) { rc = INF_OK; goto done; }
                int32_t sym = inf_decode_sym(s, &s->lit_huff, in, in_len, &ip);
                if (sym == -1) { rc = INF_NEED_INPUT; goto done; }
                if (sym < 0) { s->state = INF_ST_ERROR; rc = INF_ERR_DATA; goto done; }
                if (sym < 256) {
                    uint8_t b = (uint8_t)sym;
                    out[op++] = b;
                    s->win[s->wpos] = b;
                    s->wpos = (s->wpos + 1u) & INF_WIN_MASK;
                } else if (sym == 256) {
                    if (s->bfinal) {
                        int32_t drop = s->bitcnt & 7;
                        s->bitbuf >>= drop;
                        s->bitcnt -= drop;
                        if (s->actual_mode == INF_MODE_RAW) {
                            s->state = INF_ST_DONE;
                            rc = INF_DONE;
                            goto done;
                        }
                        s->tmp_have = 0;
                        s->tmp_need = (s->actual_mode == INF_MODE_ZLIB) ? 4 : 8;
                        s->state = INF_ST_TRAILER;
                    } else {
                        s->state = INF_ST_BLOCK_HDR;
                    }
                    break;
                } else {
                    int32_t li = sym - 257;
                    if (li >= 29) { s->state = INF_ST_ERROR; rc = INF_ERR_DATA; goto done; }
                    s->len_sym = li;
                    s->state = INF_ST_LEN_EXTRA;
                    break;
                }
            }
        lit_break:
            break;
        }
        case INF_ST_LEN_EXTRA: {
            int32_t eb = INF_LEN_EXTRA[s->len_sym];
            if (eb > 0) {
                if (s->bitcnt < eb) inf_refill(s, in, in_len, &ip);
                if (s->bitcnt < eb) { rc = INF_NEED_INPUT; goto done; }
                int32_t ev = (int32_t)(s->bitbuf & ((1u << eb) - 1u));
                s->bitbuf >>= eb;
                s->bitcnt -= eb;
                s->match_len = (int32_t)INF_LEN_BASE[s->len_sym] + ev;
            } else {
                s->match_len = (int32_t)INF_LEN_BASE[s->len_sym];
            }
            s->state = INF_ST_DIST;
            break;
        }
        case INF_ST_DIST: {
            int32_t dsym = inf_decode_sym(s, &s->dist_huff, in, in_len, &ip);
            if (dsym == -1) { rc = INF_NEED_INPUT; goto done; }
            if (dsym < 0 || dsym >= 30) { s->state = INF_ST_ERROR; rc = INF_ERR_DATA; goto done; }
            s->dist_sym = dsym;
            s->state = INF_ST_DIST_EXTRA;
            break;
        }
        case INF_ST_DIST_EXTRA: {
            int32_t eb = INF_DIST_EXTRA[s->dist_sym];
            if (eb > 0) {
                if (s->bitcnt < eb) inf_refill(s, in, in_len, &ip);
                if (s->bitcnt < eb) { rc = INF_NEED_INPUT; goto done; }
                int32_t ev = (int32_t)(s->bitbuf & ((1u << eb) - 1u));
                s->bitbuf >>= eb;
                s->bitcnt -= eb;
                s->match_dist = (int32_t)INF_DIST_BASE[s->dist_sym] + ev;
            } else {
                s->match_dist = (int32_t)INF_DIST_BASE[s->dist_sym];
            }
            s->state = INF_ST_MATCH;
            break;
        }
        case INF_ST_MATCH: {
            int32_t avail_out = out_cap - op;
            if (avail_out <= 0) { rc = INF_OK; goto done; }
            int32_t take = s->match_len < avail_out ? s->match_len : avail_out;
            uint32_t wp = s->wpos;
            uint32_t src_pos = (wp - (uint32_t)s->match_dist) & INF_WIN_MASK;
            uint8_t *dst = out + op;
            for (int32_t k = 0; k < take; k++) {
                uint8_t b = s->win[src_pos];
                src_pos = (src_pos + 1u) & INF_WIN_MASK;
                dst[k] = b;
                s->win[wp] = b;
                wp = (wp + 1u) & INF_WIN_MASK;
            }
            s->wpos = wp;
            op += take;
            s->match_len -= take;
            if (s->match_len == 0) {
                s->state = INF_ST_LIT;
            } else {
                rc = INF_OK;
                goto done;
            }
            break;
        }
        case INF_ST_TRAILER: {
            /* 先把本轮已写出的字节计入校验和，再核对尾部 */
            if (op > 0) {
                inf_update_sums(s, out, op);
                *in_used = ip;
                *out_written = op;
                return INF_OK;
            }
            while (s->tmp_have < s->tmp_need) {
                uint8_t b;
                if (!inf_take_byte(s, in, in_len, &ip, &b)) { rc = INF_NEED_INPUT; goto done; }
                s->tmp[s->tmp_have++] = b;
            }
            if (s->actual_mode == INF_MODE_ZLIB) {
                uint32_t want = mc_load_be32(s->tmp);
                uint32_t got = (s->adler_s2 << 16) | s->adler_s1;
                if (want != got) { s->state = INF_ST_ERROR; rc = INF_ERR_DATA; goto done; }
            } else if (s->actual_mode == INF_MODE_GZIP) {
                uint32_t want_crc = mc_load_le32(s->tmp);
                uint32_t want_size = mc_load_le32(s->tmp + 4);
                uint32_t got_crc = s->crc ^ 0xFFFFFFFFu;
                if (want_crc != got_crc || want_size != s->total_out) {
                    s->state = INF_ST_ERROR;
                    rc = INF_ERR_DATA;
                    goto done;
                }
            }
            s->state = INF_ST_DONE;
            rc = INF_DONE;
            goto done;
        }
        case INF_ST_DONE:
            rc = INF_DONE;
            goto done;
        default:
            rc = INF_ERR_DATA;
            goto done;
        }
    }

done:
    if (op > 0) inf_update_sums(s, out, op);
    *in_used = ip;
    *out_written = op;
    return rc;
}
