#include "driver/gpio.h"
#include "driver/ledc.h"
#include "wasmkit_priv.h"

static wasmkit_pwm_slot_t *get_pwm_slot(wasmkit_ctx_t *ctx, int32_t handle)
{
    if (!ctx || handle < 1 || handle > WASMKIT_MAX_PWM_HANDLES) {
        return NULL;
    }
    wasmkit_pwm_slot_t *s = &ctx->pwm[handle - 1];
    return s->in_use ? s : NULL;
}

static void close_pwm_slot(wasmkit_pwm_slot_t *s)
{
    if (!s->in_use) {
        return;
    }
    ledc_stop(LEDC_LOW_SPEED_MODE, s->channel, 0);
    gpio_reset_pin((gpio_num_t)s->pin);
    s->in_use = false;
}

static int host_pwm_open(void *host_data, void *vm_ctx, const wasmz_val_t *params,
                         size_t param_count, wasmz_val_t *results, size_t result_count)
{
    (void)vm_ctx;
    wasmkit_ctx_t *ctx = (wasmkit_ctx_t *)host_data;
    if (!ctx || param_count != 3 || result_count != 1) {
        WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    }

    int32_t pin = params[0].of.i32;
    int32_t freq_hz = params[1].of.i32;
    int32_t res_bits = params[2].of.i32;

    if (!wasmkit_pin_allowed(ctx, pin)) {
        WASMKIT_RET_I32(WASMKIT_ERR_DENIED);
    }
    if (freq_hz <= 0 || res_bits < 1 || res_bits > 14) {
        WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    }

    int idx = -1;
    for (int i = 0; i < WASMKIT_MAX_PWM_HANDLES; i++) {
        if (!ctx->pwm[i].in_use) {
            idx = i;
            break;
        }
    }
    if (idx < 0) {
        WASMKIT_RET_I32(WASMKIT_ERR_NO_HANDLE);
    }

    ledc_timer_t timer = (ledc_timer_t)(LEDC_TIMER_0 + idx);
    ledc_channel_t chan = (ledc_channel_t)(LEDC_CHANNEL_0 + idx);

    ledc_timer_config_t tcfg = {
        .speed_mode = LEDC_LOW_SPEED_MODE,
        .duty_resolution = (ledc_timer_bit_t)res_bits,
        .timer_num = timer,
        .freq_hz = (uint32_t)freq_hz,
        .clk_cfg = LEDC_AUTO_CLK,
    };
    if (ledc_timer_config(&tcfg) != ESP_OK) {
        WASMKIT_RET_I32(WASMKIT_ERR_IO);
    }

    ledc_channel_config_t ccfg = {
        .gpio_num = pin,
        .speed_mode = LEDC_LOW_SPEED_MODE,
        .channel = chan,
        .intr_type = LEDC_INTR_DISABLE,
        .timer_sel = timer,
        .duty = 0,
        .hpoint = 0,
    };
    if (ledc_channel_config(&ccfg) != ESP_OK) {
        WASMKIT_RET_I32(WASMKIT_ERR_IO);
    }

    ctx->pwm[idx].in_use = true;
    ctx->pwm[idx].pin = pin;
    ctx->pwm[idx].timer = timer;
    ctx->pwm[idx].channel = chan;
    ctx->pwm[idx].duty_res = (ledc_timer_bit_t)res_bits;
    ctx->pwm[idx].max_duty = (1U << (uint32_t)res_bits) - 1U;
    WASMKIT_RET_I32(idx + 1);
}

static int host_pwm_set_duty(void *host_data, void *vm_ctx, const wasmz_val_t *params,
                             size_t param_count, wasmz_val_t *results, size_t result_count)
{
    (void)vm_ctx;
    wasmkit_ctx_t *ctx = (wasmkit_ctx_t *)host_data;
    if (param_count != 2 || result_count != 1) {
        WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    }
    wasmkit_pwm_slot_t *s = get_pwm_slot(ctx, params[0].of.i32);
    if (!s) {
        WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    }
    int32_t duty = params[1].of.i32;
    if (duty < 0 || (uint32_t)duty > s->max_duty) {
        WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    }
    if (ledc_set_duty(LEDC_LOW_SPEED_MODE, s->channel, (uint32_t)duty) != ESP_OK ||
        ledc_update_duty(LEDC_LOW_SPEED_MODE, s->channel) != ESP_OK) {
        WASMKIT_RET_I32(WASMKIT_ERR_IO);
    }
    WASMKIT_RET_I32(WASMKIT_OK);
}

static int host_pwm_set_freq(void *host_data, void *vm_ctx, const wasmz_val_t *params,
                             size_t param_count, wasmz_val_t *results, size_t result_count)
{
    (void)vm_ctx;
    wasmkit_ctx_t *ctx = (wasmkit_ctx_t *)host_data;
    if (param_count != 2 || result_count != 1) {
        WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    }
    wasmkit_pwm_slot_t *s = get_pwm_slot(ctx, params[0].of.i32);
    int32_t freq_hz = params[1].of.i32;
    if (!s || freq_hz <= 0) {
        WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    }
    ledc_timer_config_t tcfg = {
        .speed_mode = LEDC_LOW_SPEED_MODE,
        .duty_resolution = s->duty_res,
        .timer_num = s->timer,
        .freq_hz = (uint32_t)freq_hz,
        .clk_cfg = LEDC_AUTO_CLK,
    };
    if (ledc_timer_config(&tcfg) != ESP_OK) {
        WASMKIT_RET_I32(WASMKIT_ERR_IO);
    }
    WASMKIT_RET_I32(WASMKIT_OK);
}

static int host_pwm_close(void *host_data, void *vm_ctx, const wasmz_val_t *params,
                          size_t param_count, wasmz_val_t *results, size_t result_count)
{
    (void)vm_ctx;
    wasmkit_ctx_t *ctx = (wasmkit_ctx_t *)host_data;
    if (param_count != 1 || result_count != 1) {
        WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    }
    wasmkit_pwm_slot_t *s = get_pwm_slot(ctx, params[0].of.i32);
    if (!s) {
        WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    }
    close_pwm_slot(s);
    WASMKIT_RET_I32(WASMKIT_OK);
}

void wasmkit_pwm_cleanup(wasmkit_ctx_t *ctx)
{
    for (int i = 0; i < WASMKIT_MAX_PWM_HANDLES; i++) {
        close_pwm_slot(&ctx->pwm[i]);
    }
}

wasmz_error_t *wasmkit_register_pwm(wasmz_linker_t *linker, wasmkit_ctx_t *ctx)
{
    static const char *MOD = "esp_pwm";
    static const wasmz_val_kind_t one_i32[1]   = { WASMZ_VAL_I32 };
    static const wasmz_val_kind_t two_i32[2]   = { WASMZ_VAL_I32, WASMZ_VAL_I32 };
    static const wasmz_val_kind_t three_i32[3] = { WASMZ_VAL_I32, WASMZ_VAL_I32, WASMZ_VAL_I32 };

    wasmz_error_t *err = NULL;
    if ((err = wasmz_linker_define_func(linker, MOD, "open",
                                        three_i32, 3, one_i32, 1,
                                        host_pwm_open, ctx)) != NULL) return err;
    if ((err = wasmz_linker_define_func(linker, MOD, "set_duty",
                                        two_i32, 2, one_i32, 1,
                                        host_pwm_set_duty, ctx)) != NULL) return err;
    if ((err = wasmz_linker_define_func(linker, MOD, "set_freq",
                                        two_i32, 2, one_i32, 1,
                                        host_pwm_set_freq, ctx)) != NULL) return err;
    if ((err = wasmz_linker_define_func(linker, MOD, "close",
                                        one_i32, 1, one_i32, 1,
                                        host_pwm_close, ctx)) != NULL) return err;
    return NULL;
}
