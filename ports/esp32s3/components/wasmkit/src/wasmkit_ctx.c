#include <string.h>
#include "esp_mac.h"
#include "wasmkit_priv.h"

bool wasmkit_is_qemu(void)
{
    uint8_t mac[6] = { 0 };
    if (esp_efuse_mac_get_default(mac) != ESP_OK) {
        return false;
    }
    static const uint8_t zero[6] = { 0 };
    return memcmp(mac, zero, sizeof(mac)) == 0;
}

wasmkit_policy_t wasmkit_policy_default_esp32s3(void)
{
    /* Allow GPIO 0..48 (bits 0..48) */
    uint64_t mask = (1ULL << 49) - 1ULL;

    /* Mask out GPIO26..37 (SPI Flash and Octal PSRAM on ESP32-S3R8) */
    for (int pin = 26; pin <= 37; pin++) {
        mask &= ~(1ULL << pin);
    }

    /* Mask out GPIO43..44 (UART0 console TX/RX) */
    mask &= ~(1ULL << 43);
    mask &= ~(1ULL << 44);

    wasmkit_policy_t pol = {
        .gpio_allow_mask = mask,
        .allow_gpio = true,
        .allow_pwm = true,
        .allow_adc = true,
        .allow_rgb = true,
        .allow_i2c = true,
        .allow_spi = true,
        .allow_uart = true,
        .allow_nvs = true,
        .allow_lvgl = true,
        .allow_http = true,
    };
    return pol;
}

void wasmkit_ctx_init(wasmkit_ctx_t *ctx, const wasmkit_policy_t *policy)
{
    memset(ctx, 0, sizeof(*ctx));
    ctx->policy = policy ? *policy : wasmkit_policy_default_esp32s3();
}

void wasmkit_ctx_attach_lvgl(wasmkit_ctx_t *ctx, lv_display_t *disp)
{
    if (!ctx) {
        return;
    }
    wasmkit_lvgl_ctx_init(&ctx->lvgl, ctx->policy.allow_lvgl, disp);
}

void wasmkit_ctx_cleanup(wasmkit_ctx_t *ctx)
{
    if (!ctx) {
        return;
    }
    wasmkit_lvgl_ctx_cleanup(&ctx->lvgl);
    wasmkit_http_cleanup(ctx);
    wasmkit_nvs_cleanup(ctx);
    wasmkit_uart_cleanup(ctx);
    wasmkit_spi_cleanup(ctx);
    wasmkit_i2c_cleanup(ctx);
    wasmkit_rgb_cleanup(ctx);
    wasmkit_pwm_cleanup(ctx);
    wasmkit_adc_cleanup(ctx);
    wasmkit_gpio_cleanup(ctx);
}

bool wasmkit_ctx_exited(const wasmkit_ctx_t *ctx, int32_t *out_code)
{
    if (!ctx || !ctx->exited) {
        return false;
    }
    if (out_code) {
        *out_code = ctx->exit_code;
    }
    return true;
}

wasmz_error_t *wasmkit_register_all(wasmz_linker_t *linker, wasmkit_ctx_t *ctx)
{
    wasmz_error_t *err = NULL;
    if ((err = wasmkit_register_wasi(linker, ctx)) != NULL) return err;
    if ((err = wasmkit_register_sys(linker, ctx)) != NULL) return err;
    if (ctx->policy.allow_gpio && (err = wasmkit_register_gpio(linker, ctx)) != NULL) return err;
    if (ctx->policy.allow_pwm  && (err = wasmkit_register_pwm(linker, ctx)) != NULL) return err;
    if (ctx->policy.allow_adc  && (err = wasmkit_register_adc(linker, ctx)) != NULL) return err;
    if (ctx->policy.allow_rgb  && (err = wasmkit_register_rgb(linker, ctx)) != NULL) return err;
    if (ctx->policy.allow_i2c  && (err = wasmkit_register_i2c(linker, ctx)) != NULL) return err;
    if (ctx->policy.allow_spi  && (err = wasmkit_register_spi(linker, ctx)) != NULL) return err;
    if (ctx->policy.allow_uart && (err = wasmkit_register_uart(linker, ctx)) != NULL) return err;
    if (ctx->policy.allow_nvs  && (err = wasmkit_register_nvs(linker, ctx)) != NULL) return err;
    if (ctx->policy.allow_http && (err = wasmkit_register_http(linker, ctx)) != NULL) return err;
    if (ctx->policy.allow_lvgl && (err = wasmkit_register_lvgl(linker, &ctx->lvgl)) != NULL) return err;
    return NULL;
}
