#include <string.h>
#include "esp_adc/adc_cali.h"
#include "esp_adc/adc_cali_scheme.h"
#include "esp_adc/adc_oneshot.h"
#include "esp_mac.h"
#include "wasmkit_priv.h"

/*
 * QEMU ESP32-S3 does not emulate SAR ADC conversion-done bits, so calling
 * adc_oneshot_read() polls forever. Real ESP32-S3 chips always carry a
 * factory-programmed non-zero base MAC in eFuse.
 */
static bool is_qemu_no_adc(void)
{
    uint8_t mac[6] = { 0 };
    if (esp_efuse_mac_get_default(mac) != ESP_OK) {
        return false;
    }
    static const uint8_t zero[6] = { 0 };
    return memcmp(mac, zero, sizeof(mac)) == 0;
}

static wasmkit_adc_slot_t *get_adc_slot(wasmkit_ctx_t *ctx, int32_t handle)
{
    if (!ctx || handle < 1 || handle > WASMKIT_MAX_ADC_HANDLES) {
        return NULL;
    }
    wasmkit_adc_slot_t *s = &ctx->adc[handle - 1];
    return s->in_use ? s : NULL;
}

static void close_adc_slot(wasmkit_ctx_t *ctx, wasmkit_adc_slot_t *s)
{
    if (!s->in_use) {
        return;
    }
#if ADC_CALI_SCHEME_CURVE_FITTING_SUPPORTED
    if (s->cali) {
        adc_cali_delete_scheme_curve_fitting(s->cali);
        s->cali = NULL;
    }
#endif
    int u = (int)s->unit;
    if (u >= 0 && u < 2 && ctx->adc_unit_refs[u] > 0) {
        ctx->adc_unit_refs[u]--;
        if (ctx->adc_unit_refs[u] == 0 && ctx->adc_units[u]) {
            adc_oneshot_del_unit(ctx->adc_units[u]);
            ctx->adc_units[u] = NULL;
        }
    }
    s->in_use = false;
}

static int host_adc_open(void *host_data, void *vm_ctx, const wasmz_val_t *params,
                         size_t param_count, wasmz_val_t *results, size_t result_count)
{
    (void)vm_ctx;
    wasmkit_ctx_t *ctx = (wasmkit_ctx_t *)host_data;
    if (!ctx || param_count != 3 || result_count != 1) {
        WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    }

    int32_t unit_i = params[0].of.i32;
    int32_t chan_i = params[1].of.i32;
    int32_t atten_i = params[2].of.i32;

    if (unit_i < 1 || unit_i > 2 || chan_i < 0 || chan_i > 9 || atten_i < 0 || atten_i > 3) {
        WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    }

    adc_unit_t unit = (unit_i == 1) ? ADC_UNIT_1 : ADC_UNIT_2;
    adc_channel_t chan = (adc_channel_t)chan_i;
    adc_atten_t atten = (adc_atten_t)atten_i;

    int idx = -1;
    for (int i = 0; i < WASMKIT_MAX_ADC_HANDLES; i++) {
        if (!ctx->adc[i].in_use) {
            idx = i;
            break;
        }
    }
    if (idx < 0) {
        WASMKIT_RET_I32(WASMKIT_ERR_NO_HANDLE);
    }

    int u = (int)unit;
    if (!ctx->adc_units[u]) {
        adc_oneshot_unit_init_cfg_t init_cfg = {
            .unit_id = unit,
            .ulp_mode = ADC_ULP_MODE_DISABLE,
        };
        if (adc_oneshot_new_unit(&init_cfg, &ctx->adc_units[u]) != ESP_OK) {
            WASMKIT_RET_I32(WASMKIT_ERR_IO);
        }
    }

    adc_oneshot_chan_cfg_t chan_cfg = {
        .atten = atten,
        .bitwidth = ADC_BITWIDTH_DEFAULT,
    };
    if (adc_oneshot_config_channel(ctx->adc_units[u], chan, &chan_cfg) != ESP_OK) {
        if (ctx->adc_unit_refs[u] == 0) {
            adc_oneshot_del_unit(ctx->adc_units[u]);
            ctx->adc_units[u] = NULL;
        }
        WASMKIT_RET_I32(WASMKIT_ERR_IO);
    }

    adc_cali_handle_t cali = NULL;
#if ADC_CALI_SCHEME_CURVE_FITTING_SUPPORTED
    adc_cali_curve_fitting_config_t cali_cfg = {
        .unit_id = unit,
        .chan = chan,
        .atten = atten,
        .bitwidth = ADC_BITWIDTH_DEFAULT,
    };
    if (adc_cali_create_scheme_curve_fitting(&cali_cfg, &cali) != ESP_OK) {
        cali = NULL;
    }
#endif

    ctx->adc_unit_refs[u]++;
    ctx->adc[idx].in_use = true;
    ctx->adc[idx].unit = unit;
    ctx->adc[idx].channel = chan;
    ctx->adc[idx].atten = atten;
    ctx->adc[idx].cali = cali;
    WASMKIT_RET_I32(idx + 1);
}

static int host_adc_read_raw(void *host_data, void *vm_ctx, const wasmz_val_t *params,
                             size_t param_count, wasmz_val_t *results, size_t result_count)
{
    (void)vm_ctx;
    wasmkit_ctx_t *ctx = (wasmkit_ctx_t *)host_data;
    if (param_count != 1 || result_count != 1) {
        WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    }
    wasmkit_adc_slot_t *s = get_adc_slot(ctx, params[0].of.i32);
    if (!s) {
        WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    }
    if (is_qemu_no_adc()) {
        WASMKIT_RET_I32(WASMKIT_ERR_UNSUPPORTED);
    }
    int raw = 0;
    if (adc_oneshot_read(ctx->adc_units[(int)s->unit], s->channel, &raw) != ESP_OK) {
        WASMKIT_RET_I32(WASMKIT_ERR_IO);
    }
    WASMKIT_RET_I32(raw);
}

static int host_adc_read_mv(void *host_data, void *vm_ctx, const wasmz_val_t *params,
                            size_t param_count, wasmz_val_t *results, size_t result_count)
{
    (void)vm_ctx;
    wasmkit_ctx_t *ctx = (wasmkit_ctx_t *)host_data;
    if (param_count != 1 || result_count != 1) {
        WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    }
    wasmkit_adc_slot_t *s = get_adc_slot(ctx, params[0].of.i32);
    if (!s) {
        WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    }
    if (is_qemu_no_adc()) {
        WASMKIT_RET_I32(WASMKIT_ERR_UNSUPPORTED);
    }
    int raw = 0;
    if (adc_oneshot_read(ctx->adc_units[(int)s->unit], s->channel, &raw) != ESP_OK) {
        WASMKIT_RET_I32(WASMKIT_ERR_IO);
    }
    int mv = 0;
    if (s->cali && adc_cali_raw_to_voltage(s->cali, raw, &mv) == ESP_OK) {
        WASMKIT_RET_I32(mv);
    }
    /* Approximate fallback when eFuse calibration is unavailable (e.g. QEMU) */
    int fs_mv = (s->atten == ADC_ATTEN_DB_0) ? 950 :
                (s->atten == ADC_ATTEN_DB_2_5) ? 1250 :
                (s->atten == ADC_ATTEN_DB_6) ? 1750 : 3100;
    WASMKIT_RET_I32((raw * fs_mv) / 4095);
}

static int host_adc_close(void *host_data, void *vm_ctx, const wasmz_val_t *params,
                          size_t param_count, wasmz_val_t *results, size_t result_count)
{
    (void)vm_ctx;
    wasmkit_ctx_t *ctx = (wasmkit_ctx_t *)host_data;
    if (param_count != 1 || result_count != 1) {
        WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    }
    wasmkit_adc_slot_t *s = get_adc_slot(ctx, params[0].of.i32);
    if (!s) {
        WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    }
    close_adc_slot(ctx, s);
    WASMKIT_RET_I32(WASMKIT_OK);
}

void wasmkit_adc_cleanup(wasmkit_ctx_t *ctx)
{
    for (int i = 0; i < WASMKIT_MAX_ADC_HANDLES; i++) {
        close_adc_slot(ctx, &ctx->adc[i]);
    }
}

wasmz_error_t *wasmkit_register_adc(wasmz_linker_t *linker, wasmkit_ctx_t *ctx)
{
    static const char *MOD = "esp_adc";
    static const wasmz_val_kind_t one_i32[1]   = { WASMZ_VAL_I32 };
    static const wasmz_val_kind_t three_i32[3] = { WASMZ_VAL_I32, WASMZ_VAL_I32, WASMZ_VAL_I32 };

    wasmz_error_t *err = NULL;
    if ((err = wasmz_linker_define_func(linker, MOD, "open",
                                        three_i32, 3, one_i32, 1,
                                        host_adc_open, ctx)) != NULL) return err;
    if ((err = wasmz_linker_define_func(linker, MOD, "read_raw",
                                        one_i32, 1, one_i32, 1,
                                        host_adc_read_raw, ctx)) != NULL) return err;
    if ((err = wasmz_linker_define_func(linker, MOD, "read_mv",
                                        one_i32, 1, one_i32, 1,
                                        host_adc_read_mv, ctx)) != NULL) return err;
    if ((err = wasmz_linker_define_func(linker, MOD, "close",
                                        one_i32, 1, one_i32, 1,
                                        host_adc_close, ctx)) != NULL) return err;
    return NULL;
}
