/* MD5、SHA-1、SHA-256 与 HMAC-SHA256、HKDF-SHA256。流式状态放在调用栈上，不分配内存。 */

typedef void (*mc_compress_fn)(uint32_t *state, const uint8_t *block);

typedef struct {
    uint32_t state[8];
    uint64_t total; /* 已吸收字节数 */
    uint8_t buf[64];
    int32_t buflen;
    int32_t block;  /* 分组长，均为 64 */
    int32_t digest; /* 摘要字节数 */
    int32_t little; /* MD5 长度与字序为小端 */
    mc_compress_fn compress;
} mc_hash;

static void mc_hash_update(mc_hash *h, const uint8_t *data, int32_t len) {
    h->total += (uint64_t)len;
    if (h->buflen > 0) {
        int32_t need = h->block - h->buflen;
        int32_t take = len < need ? len : need;
        if (take > 0) mc_copy(h->buf + h->buflen, data, take);
        h->buflen += take;
        data += take;
        len -= take;
        if (h->buflen < h->block) return;
        h->compress(h->state, h->buf);
        h->buflen = 0;
    }
    while (len >= h->block) {
        h->compress(h->state, data);
        data += h->block;
        len -= h->block;
    }
    if (len > 0) {
        mc_copy(h->buf, data, len);
        h->buflen = len;
    }
}

static void mc_hash_final(mc_hash *h, uint8_t *out) {
    uint8_t tail[128];
    int32_t rest = h->buflen;
    mc_zero(tail, 128);
    if (rest > 0) mc_copy(tail, h->buf, rest);
    tail[rest] = 0x80;
    int32_t total = rest + 1 <= 56 ? 64 : 128;
    uint64_t bits = h->total * 8;
    if (h->little) {
        for (int32_t i = 0; i < 8; i++) tail[total - 8 + i] = (uint8_t)(bits >> (8 * i));
    } else {
        for (int32_t i = 0; i < 8; i++) tail[total - 1 - i] = (uint8_t)(bits >> (8 * i));
    }
    h->compress(h->state, tail);
    if (total == 128) h->compress(h->state, tail + 64);
    int32_t words = h->digest / 4;
    for (int32_t i = 0; i < words; i++) {
        if (h->little) mc_store_le32(out + i * 4, h->state[i]);
        else mc_store_be32(out + i * 4, h->state[i]);
    }
}

/* ---- MD5 ---- */

static const uint32_t MD5_K[64] = {
    0xd76aa478u, 0xe8c7b756u, 0x242070dbu, 0xc1bdceeeu, 0xf57c0fafu, 0x4787c62au, 0xa8304613u, 0xfd469501u,
    0x698098d8u, 0x8b44f7afu, 0xffff5bb1u, 0x895cd7beu, 0x6b901122u, 0xfd987193u, 0xa679438eu, 0x49b40821u,
    0xf61e2562u, 0xc040b340u, 0x265e5a51u, 0xe9b6c7aau, 0xd62f105du, 0x02441453u, 0xd8a1e681u, 0xe7d3fbc8u,
    0x21e1cde6u, 0xc33707d6u, 0xf4d50d87u, 0x455a14edu, 0xa9e3e905u, 0xfcefa3f8u, 0x676f02d9u, 0x8d2a4c8au,
    0xfffa3942u, 0x8771f681u, 0x6d9d6122u, 0xfde5380cu, 0xa4beea44u, 0x4bdecfa9u, 0xf6bb4b60u, 0xbebfbc70u,
    0x289b7ec6u, 0xeaa127fau, 0xd4ef3085u, 0x04881d05u, 0xd9d4d039u, 0xe6db99e5u, 0x1fa27cf8u, 0xc4ac5665u,
    0xf4292244u, 0x432aff97u, 0xab9423a7u, 0xfc93a039u, 0x655b59c3u, 0x8f0ccc92u, 0xffeff47du, 0x85845dd1u,
    0x6fa87e4fu, 0xfe2ce6e0u, 0xa3014314u, 0x4e0811a1u, 0xf7537e82u, 0xbd3af235u, 0x2ad7d2bbu, 0xeb86d391u,
};
static const uint8_t MD5_S[64] = {
    7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22,
    5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20,
    4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23,
    6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21,
};

static void md5_compress(uint32_t *st, const uint8_t *block) {
    uint32_t m[16];
    for (int32_t i = 0; i < 16; i++) m[i] = mc_load_le32(block + i * 4);
    uint32_t a = st[0], b = st[1], c = st[2], d = st[3];
    for (int32_t i = 0; i < 64; i++) {
        uint32_t f;
        int32_t g;
        if (i < 16) { f = (b & c) | (~b & d); g = i; }
        else if (i < 32) { f = (d & b) | (~d & c); g = (5 * i + 1) % 16; }
        else if (i < 48) { f = b ^ c ^ d; g = (3 * i + 5) % 16; }
        else { f = c ^ (b | ~d); g = (7 * i) % 16; }
        uint32_t t = d;
        d = c;
        c = b;
        b = b + mc_rotl32(a + f + MD5_K[i] + m[g], MD5_S[i]);
        a = t;
    }
    st[0] += a; st[1] += b; st[2] += c; st[3] += d;
}

static void md5_init(mc_hash *h) {
    h->state[0] = 0x67452301u; h->state[1] = 0xefcdab89u;
    h->state[2] = 0x98badcfeu; h->state[3] = 0x10325476u;
    h->total = 0; h->buflen = 0; h->block = 64; h->digest = 16; h->little = 1;
    h->compress = md5_compress;
}

/* ---- SHA-1 ---- */

static void sha1_compress(uint32_t *st, const uint8_t *block) {
    uint32_t w[80];
    for (int32_t i = 0; i < 16; i++) w[i] = mc_load_be32(block + i * 4);
    for (int32_t i = 16; i < 80; i++) w[i] = mc_rotl32(w[i - 3] ^ w[i - 8] ^ w[i - 14] ^ w[i - 16], 1);
    uint32_t a = st[0], b = st[1], c = st[2], d = st[3], e = st[4];
    for (int32_t i = 0; i < 80; i++) {
        uint32_t f, k;
        if (i < 20) { f = (b & c) | (~b & d); k = 0x5a827999u; }
        else if (i < 40) { f = b ^ c ^ d; k = 0x6ed9eba1u; }
        else if (i < 60) { f = (b & c) | (b & d) | (c & d); k = 0x8f1bbcdcu; }
        else { f = b ^ c ^ d; k = 0xca62c1d6u; }
        uint32_t t = mc_rotl32(a, 5) + f + e + k + w[i];
        e = d; d = c; c = mc_rotl32(b, 30); b = a; a = t;
    }
    st[0] += a; st[1] += b; st[2] += c; st[3] += d; st[4] += e;
}

static void sha1_init(mc_hash *h) {
    h->state[0] = 0x67452301u; h->state[1] = 0xefcdab89u; h->state[2] = 0x98badcfeu;
    h->state[3] = 0x10325476u; h->state[4] = 0xc3d2e1f0u;
    h->total = 0; h->buflen = 0; h->block = 64; h->digest = 20; h->little = 0;
    h->compress = sha1_compress;
}

/* ---- SHA-256 ---- */

static const uint32_t SHA256_K[64] = {
    0x428a2f98u, 0x71374491u, 0xb5c0fbcfu, 0xe9b5dba5u, 0x3956c25bu, 0x59f111f1u, 0x923f82a4u, 0xab1c5ed5u,
    0xd807aa98u, 0x12835b01u, 0x243185beu, 0x550c7dc3u, 0x72be5d74u, 0x80deb1feu, 0x9bdc06a7u, 0xc19bf174u,
    0xe49b69c1u, 0xefbe4786u, 0x0fc19dc6u, 0x240ca1ccu, 0x2de92c6fu, 0x4a7484aau, 0x5cb0a9dcu, 0x76f988dau,
    0x983e5152u, 0xa831c66du, 0xb00327c8u, 0xbf597fc7u, 0xc6e00bf3u, 0xd5a79147u, 0x06ca6351u, 0x14292967u,
    0x27b70a85u, 0x2e1b2138u, 0x4d2c6dfcu, 0x53380d13u, 0x650a7354u, 0x766a0abbu, 0x81c2c92eu, 0x92722c85u,
    0xa2bfe8a1u, 0xa81a664bu, 0xc24b8b70u, 0xc76c51a3u, 0xd192e819u, 0xd6990624u, 0xf40e3585u, 0x106aa070u,
    0x19a4c116u, 0x1e376c08u, 0x2748774cu, 0x34b0bcb5u, 0x391c0cb3u, 0x4ed8aa4au, 0x5b9cca4fu, 0x682e6ff3u,
    0x748f82eeu, 0x78a5636fu, 0x84c87814u, 0x8cc70208u, 0x90befffau, 0xa4506cebu, 0xbef9a3f7u, 0xc67178f2u,
};

static void sha256_compress(uint32_t *st, const uint8_t *block) {
    uint32_t w[64];
    for (int32_t i = 0; i < 16; i++) w[i] = mc_load_be32(block + i * 4);
    for (int32_t i = 16; i < 64; i++) {
        uint32_t s0 = mc_rotr32(w[i - 15], 7) ^ mc_rotr32(w[i - 15], 18) ^ (w[i - 15] >> 3);
        uint32_t s1 = mc_rotr32(w[i - 2], 17) ^ mc_rotr32(w[i - 2], 19) ^ (w[i - 2] >> 10);
        w[i] = w[i - 16] + s0 + w[i - 7] + s1;
    }
    uint32_t a = st[0], b = st[1], c = st[2], d = st[3], e = st[4], f = st[5], g = st[6], h = st[7];
    for (int32_t i = 0; i < 64; i++) {
        uint32_t s1 = mc_rotr32(e, 6) ^ mc_rotr32(e, 11) ^ mc_rotr32(e, 25);
        uint32_t ch = (e & f) ^ (~e & g);
        uint32_t t1 = h + s1 + ch + SHA256_K[i] + w[i];
        uint32_t s0 = mc_rotr32(a, 2) ^ mc_rotr32(a, 13) ^ mc_rotr32(a, 22);
        uint32_t maj = (a & b) ^ (a & c) ^ (b & c);
        uint32_t t2 = s0 + maj;
        h = g; g = f; f = e; e = d + t1; d = c; c = b; b = a; a = t1 + t2;
    }
    st[0] += a; st[1] += b; st[2] += c; st[3] += d;
    st[4] += e; st[5] += f; st[6] += g; st[7] += h;
}

static void sha256_init(mc_hash *h) {
    h->state[0] = 0x6a09e667u; h->state[1] = 0xbb67ae85u; h->state[2] = 0x3c6ef372u; h->state[3] = 0xa54ff53au;
    h->state[4] = 0x510e527fu; h->state[5] = 0x9b05688cu; h->state[6] = 0x1f83d9abu; h->state[7] = 0x5be0cd19u;
    h->total = 0; h->buflen = 0; h->block = 64; h->digest = 32; h->little = 0;
    h->compress = sha256_compress;
}

static void mc_digest(void (*init)(mc_hash *), const uint8_t *msg, int32_t len, uint8_t *out) {
    mc_hash h;
    init(&h);
    if (len > 0) mc_hash_update(&h, msg, len);
    mc_hash_final(&h, out);
}

/* HMAC：块长 64。长密钥先摘要。 */
static void mc_hmac(void (*init)(mc_hash *), int32_t dlen, const uint8_t *key, int32_t klen,
                    const uint8_t *msg, int32_t len, uint8_t *out) {
    uint8_t k[64], pad[64], inner[32];
    mc_hash h;
    mc_zero(k, 64);
    if (klen > 64) mc_digest(init, key, klen, k);
    else if (klen > 0) mc_copy(k, key, klen);
    for (int32_t i = 0; i < 64; i++) pad[i] = (uint8_t)(k[i] ^ 0x36);
    init(&h);
    mc_hash_update(&h, pad, 64);
    if (len > 0) mc_hash_update(&h, msg, len);
    mc_hash_final(&h, inner);
    for (int32_t i = 0; i < 64; i++) pad[i] = (uint8_t)(k[i] ^ 0x5c);
    init(&h);
    mc_hash_update(&h, pad, 64);
    mc_hash_update(&h, inner, dlen);
    mc_hash_final(&h, out);
}

/* HMAC-SHA256 的内层起手：key 固定 32 字节（HKDF 的 PRK）。 */
static void hmac_sha256_start(mc_hash *h, const uint8_t *key32, uint8_t pad[64]) {
    mc_copy(pad, key32, 32);
    mc_zero(pad + 32, 32);
    for (int32_t i = 0; i < 64; i++) pad[i] = (uint8_t)(pad[i] ^ 0x36);
    sha256_init(h);
    mc_hash_update(h, pad, 64);
}

static void hmac_sha256_finish(mc_hash *h, const uint8_t *key32, uint8_t pad[64], uint8_t *out) {
    uint8_t inner[32];
    mc_hash_final(h, inner);
    mc_copy(pad, key32, 32);
    mc_zero(pad + 32, 32);
    for (int32_t i = 0; i < 64; i++) pad[i] = (uint8_t)(pad[i] ^ 0x5c);
    sha256_init(h);
    mc_hash_update(h, pad, 64);
    mc_hash_update(h, inner, 32);
    mc_hash_final(h, out);
}

/* HKDF-SHA256（RFC 5869），info 任意长。length 最大 255*32。返回 0 成功。 */
static int32_t hkdf_sha256(const uint8_t *ikm, int32_t ikmlen, const uint8_t *salt, int32_t saltlen,
                           const uint8_t *info, int32_t infolen, uint8_t *out, int32_t length) {
    if (length < 0 || length > 255 * 32) return -1;
    uint8_t prk[32], t[32], pad[64], ctr[1];
    mc_hmac(sha256_init, 32, salt, saltlen, ikm, ikmlen, prk);
    int32_t done = 0;
    for (int32_t i = 1; done < length; i++) {
        mc_hash h;
        hmac_sha256_start(&h, prk, pad);
        if (i > 1) mc_hash_update(&h, t, 32);
        if (infolen > 0) mc_hash_update(&h, info, infolen);
        ctr[0] = (uint8_t)i;
        mc_hash_update(&h, ctr, 1);
        hmac_sha256_finish(&h, prk, pad, t);
        int32_t take = length - done < 32 ? length - done : 32;
        mc_copy(out + done, t, take);
        done += take;
    }
    return 0;
}

/* ---- CRC32 (IEEE 802.3) ---- */

static const uint32_t CRC32_TAB[256] = {
    0x00000000u, 0x77073096u, 0xee0e612cu, 0x990951bau, 0x076dc419u, 0x706af48fu, 0xe963a535u, 0x9e6495a3u,
    0x0edb8832u, 0x79dcb8a4u, 0xe0d5e91eu, 0x97d2d988u, 0x09b64c2bu, 0x7eb17cbdu, 0xe7b82d07u, 0x90bf1d91u,
    0x1db71064u, 0x6ab020f2u, 0xf3b97148u, 0x84be41deu, 0x1adad47du, 0x6ddde4ebu, 0xf4d4b551u, 0x83d385c7u,
    0x136c9856u, 0x646ba8c0u, 0xfd62f97au, 0x8a65c9ecu, 0x14015c4fu, 0x63066cd9u, 0xfa0f3d63u, 0x8d080df5u,
    0x3b6e20c8u, 0x4c69105eu, 0xd56041e4u, 0xa2677172u, 0x3c03e4d1u, 0x4b04d447u, 0xd20d85fdu, 0xa50ab56bu,
    0x35b5a8fau, 0x42b2986cu, 0xdbbbc9d6u, 0xacbcf940u, 0x32d86ce3u, 0x45df5c75u, 0xdcd60dcfu, 0xabd13d59u,
    0x26d930acu, 0x51de003au, 0xc8d75180u, 0xbfd06116u, 0x21b4f4b5u, 0x56b3c423u, 0xcfba9599u, 0xb8bda50fu,
    0x2802b89eu, 0x5f058808u, 0xc60cd9b2u, 0xb10be924u, 0x2f6f7c87u, 0x58684c11u, 0xc1611dabu, 0xb6662d3du,
    0x76dc4190u, 0x01db7106u, 0x98d220bcu, 0xefd5102au, 0x71b18589u, 0x06b6b51fu, 0x9fbfe4a5u, 0xe8b8d433u,
    0x7807c9a2u, 0x0f00f934u, 0x9609a88eu, 0xe10e9818u, 0x7f6a0dbbu, 0x086d3d2du, 0x91646c97u, 0xe6635c01u,
    0x6b6b51f4u, 0x1c6c6162u, 0x856530d8u, 0xf262004eu, 0x6c0695edu, 0x1b01a57bu, 0x8208f4c1u, 0xf50fc457u,
    0x65b0d9c6u, 0x12b7e950u, 0x8bbeb8eau, 0xfcb9887cu, 0x62dd1ddfu, 0x15da2d49u, 0x8cd37cf3u, 0xfbd44c65u,
    0x4db26158u, 0x3ab551ceu, 0xa3bc0074u, 0xd4bb30e2u, 0x4adfa541u, 0x3dd895d7u, 0xa4d1c46du, 0xd3d6f4fbu,
    0x4369e96au, 0x346ed9fcu, 0xad678846u, 0xda60b8d0u, 0x44042d73u, 0x33031de5u, 0xaa0a4c5fu, 0xdd0d7cc9u,
    0x5005713cu, 0x270241aau, 0xbe0b1010u, 0xc90c2086u, 0x5768b525u, 0x206f85b3u, 0xb966d409u, 0xce61e49fu,
    0x5edef90eu, 0x29d9c998u, 0xb0d09822u, 0xc7d7a8b4u, 0x59b33d17u, 0x2eb40d81u, 0xb7bd5c3bu, 0xc0ba6cadu,
    0xedb88320u, 0x9abfb3b6u, 0x03b6e20cu, 0x74b1d29au, 0xead54739u, 0x9dd277afu, 0x04db2615u, 0x73dc1683u,
    0xe3630b12u, 0x94643b84u, 0x0d6d6a3eu, 0x7a6a5aa8u, 0xe40ecf0bu, 0x9309ff9du, 0x0a00ae27u, 0x7d079eb1u,
    0xf00f9344u, 0x8708a3d2u, 0x1e01f268u, 0x6906c2feu, 0xf762575du, 0x806567cbu, 0x196c3671u, 0x6e6b06e7u,
    0xfed41b76u, 0x89d32be0u, 0x10da7a5au, 0x67dd4accu, 0xf9b9df6fu, 0x8ebeeff9u, 0x17b7be43u, 0x60b08ed5u,
    0xd6d6a3e8u, 0xa1d1937eu, 0x38d8c2c4u, 0x4fdff252u, 0xd1bb67f1u, 0xa6bc5767u, 0x3fb506ddu, 0x48b2364bu,
    0xd80d2bdau, 0xaf0a1b4cu, 0x36034af6u, 0x41047a60u, 0xdf60efc3u, 0xa867df55u, 0x316e8eefu, 0x4669be79u,
    0xcb61b38cu, 0xbc66831au, 0x256fd2a0u, 0x5268e236u, 0xcc0c7795u, 0xbb0b4703u, 0x220216b9u, 0x5505262fu,
    0xc5ba3bbeu, 0xb2bd0b28u, 0x2bb45a92u, 0x5cb36a04u, 0xc2d7ffa7u, 0xb5d0cf31u, 0x2cd99e8bu, 0x5bdeae1du,
    0x9b64c2b0u, 0xec63f226u, 0x756aa39cu, 0x026d930au, 0x9c0906a9u, 0xeb0e363fu, 0x72076785u, 0x05005713u,
    0x95bf4a82u, 0xe2b87a14u, 0x7bb12baeu, 0x0cb61b38u, 0x92d28e9bu, 0xe5d5be0du, 0x7cdcefb7u, 0x0bdbdf21u,
    0x86d3d2d4u, 0xf1d4e242u, 0x68ddb3f8u, 0x1fda836eu, 0x81be16cdu, 0xf6b9265bu, 0x6fb077e1u, 0x18b74777u,
    0x88085ae6u, 0xff0f6a70u, 0x66063bcau, 0x11010b5cu, 0x8f659effu, 0xf862ae69u, 0x616bffd3u, 0x166ccf45u,
    0xa00ae278u, 0xd70dd2eeu, 0x4e048354u, 0x3903b3c2u, 0xa7672661u, 0xd06016f7u, 0x4969474du, 0x3e6e77dbu,
    0xaed16a4au, 0xd9d65adcu, 0x40df0b66u, 0x37d83bf0u, 0xa9bcae53u, 0xdebb9ec5u, 0x47b2cf7fu, 0x30b5ffe9u,
    0xbdbdf21cu, 0xcabac28au, 0x53b39330u, 0x24b4a3a6u, 0xbad03605u, 0xcdd70693u, 0x54de5729u, 0x23d967bfu,
    0xb3667a2eu, 0xc4614ab8u, 0x5d681b02u, 0x2a6f2b94u, 0xb40bbe37u, 0xc30c8ea1u, 0x5a05df1bu, 0x2d02ef8du
};

static uint32_t mc_crc32(uint32_t seed, const uint8_t *data, int32_t len) {
    uint32_t c = ~seed;
    if (data && len > 0) {
        for (int32_t i = 0; i < len; i++) {
            c = (c >> 8) ^ CRC32_TAB[(c ^ data[i]) & 0xFFu];
        }
    }
    return ~c;
}
