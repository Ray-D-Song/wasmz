#define ZIG_TARGET_MAX_INT_ALIGNMENT 8
#define ZIG_TARGET_SOFT_COMPILER_RT_F80_ABI
#define ZIG_TARGET_SOFT_COMPILER_RT_F128_ABI
#include "zig.h"

/*
 * Xtensa libgcc.a does not ship 128-bit integer multiplication (__multi3),
 * which Zig's C backend emits via zig_mul_i128 / zig_mul_u128 when
 * zig_has_int128 == 0.
 */
static uint64_t mul64_hi(uint64_t a, uint64_t b)
{
    uint64_t a0 = (uint32_t)a, a1 = a >> 32;
    uint64_t b0 = (uint32_t)b, b1 = b >> 32;
    uint64_t p00 = a0 * b0;
    uint64_t p01 = a0 * b1;
    uint64_t p10 = a1 * b0;
    uint64_t p11 = a1 * b1;
    uint64_t mid = (p00 >> 32) + (uint32_t)p01 + (uint32_t)p10;
    return p11 + (p01 >> 32) + (p10 >> 32) + (mid >> 32);
}

zig_i128 __multi3(zig_i128 lhs, zig_i128 rhs)
{
    uint64_t a_lo = lhs.lo, a_hi = (uint64_t)lhs.hi;
    uint64_t b_lo = rhs.lo, b_hi = (uint64_t)rhs.hi;
    zig_i128 res;
    res.lo = a_lo * b_lo;
    res.hi = (int64_t)(mul64_hi(a_lo, b_lo) + a_lo * b_hi + a_hi * b_lo);
    return res;
}
