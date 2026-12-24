/* freestanding 公共小工具：不依赖 libc / libm，调用方提供全部缓冲区。
 * 拷贝 / 清零使用 volatile 指针，禁止编译器把循环替换成 memcpy / memset。
 * 本目录所有头文件只被 codec.c 包含一次。
 */

typedef signed char int8_t;
typedef unsigned char uint8_t;
typedef short int16_t;
typedef unsigned short uint16_t;
typedef int int32_t;
typedef unsigned int uint32_t;
typedef long long int64_t;
typedef unsigned long long uint64_t;

static void mc_copy(uint8_t *dst, const uint8_t *src, int32_t n) {
    volatile uint8_t *d = dst;
    for (int32_t i = 0; i < n; i++) d[i] = src[i];
}

static void mc_zero(uint8_t *dst, int32_t n) {
    volatile uint8_t *d = dst;
    for (int32_t i = 0; i < n; i++) d[i] = 0;
}

static uint16_t mc_load_be16(const uint8_t *p) {
    return (uint16_t)(((uint32_t)p[0] << 8) | (uint32_t)p[1]);
}

static void mc_store_be16(uint8_t *p, uint16_t x) {
    p[0] = (uint8_t)(x >> 8);
    p[1] = (uint8_t)x;
}

static uint32_t mc_load_be32(const uint8_t *p) {
    return ((uint32_t)p[0] << 24) | ((uint32_t)p[1] << 16) | ((uint32_t)p[2] << 8) | (uint32_t)p[3];
}

static uint32_t mc_load_le32(const uint8_t *p) {
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}
