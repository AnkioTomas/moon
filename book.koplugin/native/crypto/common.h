/* freestanding 公共小工具：不依赖 libc，调用方给缓冲区。
 * 拷贝 / 清零逐字节写 volatile 指针，禁止编译器把循环换成 memcpy / memset 调用。
 * 本目录所有头文件只被 crypto.c 包含一次。
 */

typedef signed char int8_t;
typedef unsigned char uint8_t;
typedef unsigned short uint16_t;
typedef unsigned int uint32_t;
typedef unsigned long long uint64_t;
typedef int int32_t;

static void mc_copy(uint8_t *dst, const uint8_t *src, int32_t n) {
    volatile uint8_t *d = dst;
    for (int32_t i = 0; i < n; i++) d[i] = src[i];
}

static void mc_zero(uint8_t *dst, int32_t n) {
    volatile uint8_t *d = dst;
    for (int32_t i = 0; i < n; i++) d[i] = 0;
}

static void mc_xor(uint8_t *dst, const uint8_t *a, const uint8_t *b, int32_t n) {
    for (int32_t i = 0; i < n; i++) dst[i] = (uint8_t)(a[i] ^ b[i]);
}

/* 常数时间比较：相等返回 0。 */
static int32_t mc_diff(const uint8_t *a, const uint8_t *b, int32_t n) {
    uint8_t d = 0;
    for (int32_t i = 0; i < n; i++) d = (uint8_t)(d | (a[i] ^ b[i]));
    return d;
}

static uint32_t mc_load_be32(const uint8_t *p) {
    return ((uint32_t)p[0] << 24) | ((uint32_t)p[1] << 16) | ((uint32_t)p[2] << 8) | (uint32_t)p[3];
}

static void mc_store_be32(uint8_t *p, uint32_t x) {
    p[0] = (uint8_t)(x >> 24);
    p[1] = (uint8_t)(x >> 16);
    p[2] = (uint8_t)(x >> 8);
    p[3] = (uint8_t)x;
}

static uint32_t mc_load_le32(const uint8_t *p) {
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}

static void mc_store_le32(uint8_t *p, uint32_t x) {
    p[0] = (uint8_t)x;
    p[1] = (uint8_t)(x >> 8);
    p[2] = (uint8_t)(x >> 16);
    p[3] = (uint8_t)(x >> 24);
}

/* n 取 1..31。 */
static uint32_t mc_rotl32(uint32_t x, int32_t n) { return (x << n) | (x >> (32 - n)); }
static uint32_t mc_rotr32(uint32_t x, int32_t n) { return (x >> n) | (x << (32 - n)); }
