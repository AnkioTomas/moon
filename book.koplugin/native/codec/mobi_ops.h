/* MOBI / KF8 文本记录解压：PalmDOC 与 HUFF/CDIC。
 * 语义与 features/azw3/{kf8,huff}.lua 的纯 Lua 实现一致；坏数据一律返回负数，
 * 由 Lua 版重跑一遍报出精确错误，这里不重复错误分类。
 */

/* PalmDOC：dst 至少 size * 5 字节。返回输出字节数，坏反向引用返回 -1。 */
static int32_t codec_palmdoc(const uint8_t *src, int32_t size, uint8_t *dst) {
    int32_t i = 0, n = 0;
    while (i < size) {
        uint32_t c = src[i++];
        if (c >= 1 && c <= 8) {
            int32_t run = (int32_t)c < size - i ? (int32_t)c : size - i;
            while (run-- > 0) dst[n++] = src[i++];
        } else if (c < 0x80) {
            dst[n++] = (uint8_t)c;
        } else if (c >= 0xC0) {
            dst[n++] = 0x20;
            dst[n++] = (uint8_t)(c ^ 0x80);
        } else {
            if (i >= size) return -1;
            uint32_t pair = (c << 8) | src[i++];
            int32_t dist = (int32_t)((pair & 0x3FFF) >> 3);
            if (dist == 0 || dist > n) return -1;
            for (int32_t k = (int32_t)(pair & 7) + 3; k > 0; k--, n++) dst[n] = dst[n - dist];
        }
    }
    return n;
}

#define HUFF_MAX_DEPTH 16
#define HUFF_SYMBOL_BUDGET (1 << 20)

/* tables：256 组 {codelen | term, maxcode}，随后 mincode[33]、maxcode[33]。
 * slots：每条词典 {blob 内偏移, 长度 | 0x80000000（已是明文）}。
 */
typedef struct {
    const uint32_t *tables;
    const uint8_t *blob;
    const uint32_t *slots;
    uint32_t slot_count;
    uint8_t *out;
    int32_t cap;
    int32_t n;
    int32_t budget; /* 坏词典互相引用时，深度限制挡不住指数级展开 */
} huff_ctx;

/* 读 4 字节大端，越界部分按 0（Lua 版在尾部补 8 个 0）。 */
static uint32_t huff_word(const uint8_t *s, int32_t len, int32_t pos) {
    if (pos + 4 <= len) return mc_load_be32(s + pos);
    uint32_t v = 0;
    for (int32_t i = 0; i < 4; i++) v = (v << 8) | (pos + i < len ? s[pos + i] : 0u);
    return v;
}

static int32_t huff_run(huff_ctx *c, const uint8_t *data, int32_t len, int32_t depth) {
    if (depth > HUFF_MAX_DEPTH) return -1;
    const uint32_t *mincode = c->tables + 512, *maxcode = mincode + 33;
    int32_t bitsleft = len * 8, pos = 0, n = 32;
    uint32_t hi = huff_word(data, len, 0), lo = huff_word(data, len, 4);
    for (;;) {
        if (n <= 0) {
            pos += 4;
            n += 32;
            hi = lo;
            lo = huff_word(data, len, pos + 4);
        }
        uint32_t code = n == 32 ? hi : (hi << (32 - n)) | (lo >> n);
        const uint32_t *entry = c->tables + (code >> 24) * 2;
        uint32_t codelen = entry[0] & 0x1F, maxc = entry[1];
        if (!(entry[0] & 0x80)) {
            while (codelen <= 32 && code < mincode[codelen]) codelen++;
            if (codelen > 32) return -1;
            maxc = maxcode[codelen];
        }
        n -= (int32_t)codelen;
        bitsleft -= (int32_t)codelen;
        if (bitsleft < 0) return 0;

        uint32_t r = (maxc - code) >> (32 - codelen);
        if (r >= c->slot_count || --c->budget < 0) return -1;
        const uint8_t *slice = c->blob + c->slots[r * 2];
        uint32_t meta = c->slots[r * 2 + 1];
        int32_t slen = (int32_t)(meta & 0x7FFFFFFF);
        if (!(meta & 0x80000000u)) {
            int32_t rc = huff_run(c, slice, slen, depth + 1);
            if (rc < 0) return rc;
            continue;
        }
        if (slen > c->cap - c->n) return -2;
        uint8_t *d = c->out + c->n;
        for (int32_t i = 0; i < slen; i++) d[i] = slice[i];
        c->n += slen;
    }
}

/* 解压一条 HUFF/CDIC 文本记录。返回输出字节数，坏数据 -1，out 不够 -2。 */
static int32_t codec_huff_unpack(const uint32_t *tables, const uint8_t *blob,
                                 const uint32_t *slots, int32_t slot_count,
                                 const uint8_t *data, int32_t len, uint8_t *out, int32_t cap) {
    huff_ctx c = { tables, blob, slots, (uint32_t)slot_count, out, cap, 0, HUFF_SYMBOL_BUDGET };
    int32_t rc = huff_run(&c, data, len, 0);
    return rc < 0 ? rc : c.n;
}
