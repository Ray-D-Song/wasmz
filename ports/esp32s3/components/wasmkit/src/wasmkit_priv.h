#ifndef WASMKIT_PRIV_H
#define WASMKIT_PRIV_H

#include <stdbool.h>
#include <stdint.h>
#include "wasmkit.h"

#define WASMKIT_RET_I32(v)                         \
    do {                                           \
        results[0].kind = WASMZ_VAL_I32;           \
        results[0].of.i32 = (int32_t)(v);          \
        return 0;                                  \
    } while (0)

#define WASMKIT_RET_I64(v)                         \
    do {                                           \
        results[0].kind = WASMZ_VAL_I64;           \
        results[0].of.i64 = (int64_t)(v);          \
        return 0;                                  \
    } while (0)

static inline bool wasmkit_pin_valid(int32_t pin)
{
    return pin >= 0 && pin <= 48;
}

static inline bool wasmkit_pin_allowed(const wasmkit_ctx_t *ctx, int32_t pin)
{
    if (!wasmkit_pin_valid(pin)) {
        return false;
    }
    return ((ctx->policy.gpio_allow_mask >> (uint32_t)pin) & 1ULL) != 0ULL;
}

static inline int wasmkit_read_u32(void *vm_ctx, uint32_t addr, uint32_t *out)
{
    return wasmz_context_read_memory(vm_ctx, addr, sizeof(*out), (uint8_t *)out);
}

static inline int wasmkit_write_u32(void *vm_ctx, uint32_t addr, uint32_t val)
{
    return wasmz_context_write_memory(vm_ctx, addr, (const uint8_t *)&val, sizeof(val));
}

static inline int wasmkit_write_i32(void *vm_ctx, uint32_t addr, int32_t val)
{
    return wasmz_context_write_memory(vm_ctx, addr, (const uint8_t *)&val, sizeof(val));
}

static inline int wasmkit_write_u64(void *vm_ctx, uint32_t addr, uint64_t val)
{
    return wasmz_context_write_memory(vm_ctx, addr, (const uint8_t *)&val, sizeof(val));
}

bool wasmkit_is_qemu(void);

void wasmkit_gpio_cleanup(wasmkit_ctx_t *ctx);
void wasmkit_pwm_cleanup(wasmkit_ctx_t *ctx);
void wasmkit_adc_cleanup(wasmkit_ctx_t *ctx);
void wasmkit_rgb_cleanup(wasmkit_ctx_t *ctx);
void wasmkit_i2c_cleanup(wasmkit_ctx_t *ctx);
void wasmkit_spi_cleanup(wasmkit_ctx_t *ctx);
void wasmkit_uart_cleanup(wasmkit_ctx_t *ctx);
void wasmkit_nvs_cleanup(wasmkit_ctx_t *ctx);
void wasmkit_http_cleanup(wasmkit_ctx_t *ctx);

#endif /* WASMKIT_PRIV_H */
