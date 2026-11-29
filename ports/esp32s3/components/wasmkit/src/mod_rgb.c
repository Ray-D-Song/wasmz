#include <stdlib.h>
#include <string.h>
#include "driver/gpio.h"
#include "driver/rmt_tx.h"
#include "esp_rom_sys.h"
#include "wasmkit_priv.h"

#define RGB_RMT_RES_HZ 10000000U /* 10 MHz -> 100 ns per tick */

static wasmkit_rgb_slot_t *get_rgb_slot(wasmkit_ctx_t *ctx, int32_t handle)
{
    if (!ctx || handle < 1 || handle > WASMKIT_MAX_RGB_HANDLES) {
        return NULL;
    }
    wasmkit_rgb_slot_t *s = &ctx->rgb[handle - 1];
    return s->in_use ? s : NULL;
}

static void close_rgb_slot(wasmkit_rgb_slot_t *s)
{
    if (!s->in_use) {
        return;
    }
    if (s->channel) {
        rmt_disable(s->channel);
        rmt_del_channel(s->channel);
        s->channel = NULL;
    }
    if (s->encoder) {
        rmt_del_encoder(s->encoder);
        s->encoder = NULL;
    }
    free(s->grb_buf);
    s->grb_buf = NULL;
    gpio_reset_pin((gpio_num_t)s->pin);
    s->in_use = false;
}

static int rgb_transmit(wasmkit_rgb_slot_t *s)
{
    rmt_transmit_config_t tx_cfg = {
        .loop_count = 0,
        .flags = { .eot_level = 0 },
    };
    esp_err_t err = rmt_transmit(s->channel, s->encoder, s->grb_buf,
                                 (size_t)s->num_leds * 3U, &tx_cfg);
    if (err != ESP_OK) {
        return WASMKIT_ERR_IO;
    }
    err = rmt_tx_wait_all_done(s->channel, 100);
    if (err == ESP_ERR_TIMEOUT) {
        return WASMKIT_ERR_TIMEOUT;
    }
    if (err != ESP_OK) {
        return WASMKIT_ERR_IO;
    }
    esp_rom_delay_us(300); /* >= 300 us reset latch for WS2818 / WS2812 */
    return WASMKIT_OK;
}

static int host_rgb_open(void *host_data, void *vm_ctx, const wasmz_val_t *params,
                         size_t param_count, wasmz_val_t *results, size_t result_count)
{
    (void)vm_ctx;
    wasmkit_ctx_t *ctx = (wasmkit_ctx_t *)host_data;
    if (!ctx || param_count != 2 || result_count != 1) {
        WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    }
    int32_t pin = params[0].of.i32;
    int32_t num_leds = params[1].of.i32;

    if (!wasmkit_pin_allowed(ctx, pin)) {
        WASMKIT_RET_I32(WASMKIT_ERR_DENIED);
    }
    if (num_leds < 1 || num_leds > WASMKIT_MAX_RGB_LEDS) {
        WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    }

    int idx = -1;
    for (int i = 0; i < WASMKIT_MAX_RGB_HANDLES; i++) {
        if (!ctx->rgb[i].in_use) {
            idx = i;
            break;
        }
    }
    if (idx < 0) {
        WASMKIT_RET_I32(WASMKIT_ERR_NO_HANDLE);
    }

    wasmkit_rgb_slot_t *s = &ctx->rgb[idx];
    memset(s, 0, sizeof(*s));
    s->pin = pin;
    s->num_leds = num_leds;
    s->grb_buf = (uint8_t *)calloc((size_t)num_leds, 3U);
    if (!s->grb_buf) {
        WASMKIT_RET_I32(WASMKIT_ERR_IO);
    }

    rmt_tx_channel_config_t tx_chan_cfg = {
        .clk_src = RMT_CLK_SRC_DEFAULT,
        .gpio_num = (gpio_num_t)pin,
        .mem_block_symbols = 64,
        .resolution_hz = RGB_RMT_RES_HZ,
        .trans_queue_depth = 4,
    };
    if (rmt_new_tx_channel(&tx_chan_cfg, &s->channel) != ESP_OK) {
        free(s->grb_buf);
        s->grb_buf = NULL;
        WASMKIT_RET_I32(WASMKIT_ERR_IO);
    }

    /* WS2818 / WS2812 800kHz timings @ 10MHz (1 tick = 100ns) */
    rmt_bytes_encoder_config_t enc_cfg = {
        .bit0 = { .level0 = 1, .duration0 = 3, .level1 = 0, .duration1 = 9 },
        .bit1 = { .level0 = 1, .duration0 = 9, .level1 = 0, .duration1 = 3 },
        .flags = { .msb_first = 1 },
    };
    if (rmt_new_bytes_encoder(&enc_cfg, &s->encoder) != ESP_OK ||
        rmt_enable(s->channel) != ESP_OK) {
        s->in_use = true;
        close_rgb_slot(s);
        WASMKIT_RET_I32(WASMKIT_ERR_IO);
    }

    s->in_use = true;
    WASMKIT_RET_I32(idx + 1);
}

static int host_rgb_set_pixel(void *host_data, void *vm_ctx, const wasmz_val_t *params,
                              size_t param_count, wasmz_val_t *results, size_t result_count)
{
    (void)vm_ctx;
    wasmkit_ctx_t *ctx = (wasmkit_ctx_t *)host_data;
    if (param_count != 5 || result_count != 1) {
        WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    }
    wasmkit_rgb_slot_t *s = get_rgb_slot(ctx, params[0].of.i32);
    int32_t index = params[1].of.i32;
    if (!s || index < 0 || index >= s->num_leds) {
        WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    }
    uint8_t r = (uint8_t)(params[2].of.i32 & 0xFF);
    uint8_t g = (uint8_t)(params[3].of.i32 & 0xFF);
    uint8_t b = (uint8_t)(params[4].of.i32 & 0xFF);

    s->grb_buf[(size_t)index * 3U + 0U] = g;
    s->grb_buf[(size_t)index * 3U + 1U] = r;
    s->grb_buf[(size_t)index * 3U + 2U] = b;
    WASMKIT_RET_I32(WASMKIT_OK);
}

static int host_rgb_show(void *host_data, void *vm_ctx, const wasmz_val_t *params,
                         size_t param_count, wasmz_val_t *results, size_t result_count)
{
    (void)vm_ctx;
    wasmkit_ctx_t *ctx = (wasmkit_ctx_t *)host_data;
    if (param_count != 1 || result_count != 1) {
        WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    }
    wasmkit_rgb_slot_t *s = get_rgb_slot(ctx, params[0].of.i32);
    if (!s) {
        WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    }
    WASMKIT_RET_I32(rgb_transmit(s));
}

static int host_rgb_clear(void *host_data, void *vm_ctx, const wasmz_val_t *params,
                          size_t param_count, wasmz_val_t *results, size_t result_count)
{
    (void)vm_ctx;
    wasmkit_ctx_t *ctx = (wasmkit_ctx_t *)host_data;
    if (param_count != 1 || result_count != 1) {
        WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    }
    wasmkit_rgb_slot_t *s = get_rgb_slot(ctx, params[0].of.i32);
    if (!s) {
        WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    }
    memset(s->grb_buf, 0, (size_t)s->num_leds * 3U);
    WASMKIT_RET_I32(rgb_transmit(s));
}

static int host_rgb_close(void *host_data, void *vm_ctx, const wasmz_val_t *params,
                          size_t param_count, wasmz_val_t *results, size_t result_count)
{
    (void)vm_ctx;
    wasmkit_ctx_t *ctx = (wasmkit_ctx_t *)host_data;
    if (param_count != 1 || result_count != 1) {
        WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    }
    wasmkit_rgb_slot_t *s = get_rgb_slot(ctx, params[0].of.i32);
    if (!s) {
        WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    }
    close_rgb_slot(s);
    WASMKIT_RET_I32(WASMKIT_OK);
}

void wasmkit_rgb_cleanup(wasmkit_ctx_t *ctx)
{
    for (int i = 0; i < WASMKIT_MAX_RGB_HANDLES; i++) {
        close_rgb_slot(&ctx->rgb[i]);
    }
}

wasmz_error_t *wasmkit_register_rgb(wasmz_linker_t *linker, wasmkit_ctx_t *ctx)
{
    static const char *MOD = "esp_rgb";
    static const wasmz_val_kind_t one_i32[1]  = { WASMZ_VAL_I32 };
    static const wasmz_val_kind_t two_i32[2]  = { WASMZ_VAL_I32, WASMZ_VAL_I32 };
    static const wasmz_val_kind_t five_i32[5] = {
        WASMZ_VAL_I32, WASMZ_VAL_I32, WASMZ_VAL_I32, WASMZ_VAL_I32, WASMZ_VAL_I32
    };

    wasmz_error_t *err = NULL;
    if ((err = wasmz_linker_define_func(linker, MOD, "open",
                                        two_i32, 2, one_i32, 1,
                                        host_rgb_open, ctx)) != NULL) return err;
    if ((err = wasmz_linker_define_func(linker, MOD, "set_pixel",
                                        five_i32, 5, one_i32, 1,
                                        host_rgb_set_pixel, ctx)) != NULL) return err;
    if ((err = wasmz_linker_define_func(linker, MOD, "show",
                                        one_i32, 1, one_i32, 1,
                                        host_rgb_show, ctx)) != NULL) return err;
    if ((err = wasmz_linker_define_func(linker, MOD, "clear",
                                        one_i32, 1, one_i32, 1,
                                        host_rgb_clear, ctx)) != NULL) return err;
    if ((err = wasmz_linker_define_func(linker, MOD, "close",
                                        one_i32, 1, one_i32, 1,
                                        host_rgb_close, ctx)) != NULL) return err;
    return NULL;
}
