#include "driver/gpio.h"
#include "esp_attr.h"
#include "wasmkit_priv.h"

typedef struct {
    wasmkit_ctx_t *ctx;
    int32_t pin;
} wasmkit_isr_arg_t;

typedef struct {
    int32_t pin;
} wasmkit_gpio_evt_t;

static wasmkit_isr_arg_t s_isr_args[49];

static void IRAM_ATTR gpio_isr_handler(void *arg)
{
    const wasmkit_isr_arg_t *ia = (const wasmkit_isr_arg_t *)arg;
    BaseType_t woken = pdFALSE;
    if (ia && ia->ctx && ia->ctx->gpio_evt_queue) {
        wasmkit_gpio_evt_t evt = { .pin = ia->pin };
        xQueueSendFromISR(ia->ctx->gpio_evt_queue, &evt, &woken);
    }
    if (woken) {
        portYIELD_FROM_ISR();
    }
}

static int host_gpio_config(void *host_data, void *vm_ctx, const wasmz_val_t *params,
                            size_t param_count, wasmz_val_t *results, size_t result_count)
{
    (void)vm_ctx;
    wasmkit_ctx_t *ctx = (wasmkit_ctx_t *)host_data;
    if (!ctx || param_count != 3 || result_count != 1) {
        WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    }

    int32_t pin = params[0].of.i32;
    int32_t mode_i = params[1].of.i32;
    int32_t pull_i = params[2].of.i32;

    if (!wasmkit_pin_allowed(ctx, pin)) {
        WASMKIT_RET_I32(WASMKIT_ERR_DENIED);
    }

    gpio_mode_t mode;
    switch (mode_i) {
        case 0: mode = GPIO_MODE_DISABLE; break;
        case 1: mode = GPIO_MODE_INPUT; break;
        case 2: mode = GPIO_MODE_OUTPUT; break;
        case 3: mode = GPIO_MODE_INPUT_OUTPUT; break;
        case 4: mode = GPIO_MODE_OUTPUT_OD; break;
        default: WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    }

    gpio_pullup_t pull_up = (pull_i == 1) ? GPIO_PULLUP_ENABLE : GPIO_PULLUP_DISABLE;
    gpio_pulldown_t pull_dn = (pull_i == 2) ? GPIO_PULLDOWN_ENABLE : GPIO_PULLDOWN_DISABLE;
    if (pull_i < 0 || pull_i > 2) {
        WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    }

    gpio_config_t cfg = {
        .pin_bit_mask = (1ULL << (uint32_t)pin),
        .mode = mode,
        .pull_up_en = pull_up,
        .pull_down_en = pull_dn,
        .intr_type = GPIO_INTR_DISABLE,
    };
    if (gpio_config(&cfg) != ESP_OK) {
        WASMKIT_RET_I32(WASMKIT_ERR_IO);
    }
    ctx->gpio_used_mask |= (1ULL << (uint32_t)pin);
    WASMKIT_RET_I32(WASMKIT_OK);
}

static int host_gpio_write(void *host_data, void *vm_ctx, const wasmz_val_t *params,
                           size_t param_count, wasmz_val_t *results, size_t result_count)
{
    (void)vm_ctx;
    wasmkit_ctx_t *ctx = (wasmkit_ctx_t *)host_data;
    if (!ctx || param_count != 2 || result_count != 1) {
        WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    }
    int32_t pin = params[0].of.i32;
    int32_t level = params[1].of.i32;
    if (!wasmkit_pin_allowed(ctx, pin)) {
        WASMKIT_RET_I32(WASMKIT_ERR_DENIED);
    }
    if (gpio_set_level((gpio_num_t)pin, level ? 1 : 0) != ESP_OK) {
        WASMKIT_RET_I32(WASMKIT_ERR_IO);
    }
    WASMKIT_RET_I32(WASMKIT_OK);
}

static int host_gpio_read(void *host_data, void *vm_ctx, const wasmz_val_t *params,
                          size_t param_count, wasmz_val_t *results, size_t result_count)
{
    (void)vm_ctx;
    wasmkit_ctx_t *ctx = (wasmkit_ctx_t *)host_data;
    if (!ctx || param_count != 1 || result_count != 1) {
        WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    }
    int32_t pin = params[0].of.i32;
    if (!wasmkit_pin_allowed(ctx, pin)) {
        WASMKIT_RET_I32(WASMKIT_ERR_DENIED);
    }
    WASMKIT_RET_I32(gpio_get_level((gpio_num_t)pin));
}

static int host_gpio_irq_enable(void *host_data, void *vm_ctx, const wasmz_val_t *params,
                                size_t param_count, wasmz_val_t *results, size_t result_count)
{
    (void)vm_ctx;
    wasmkit_ctx_t *ctx = (wasmkit_ctx_t *)host_data;
    if (!ctx || param_count != 2 || result_count != 1) {
        WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    }
    int32_t pin = params[0].of.i32;
    int32_t intr_i = params[1].of.i32;
    if (!wasmkit_pin_allowed(ctx, pin)) {
        WASMKIT_RET_I32(WASMKIT_ERR_DENIED);
    }

    gpio_int_type_t intr_type;
    switch (intr_i) {
        case 1: intr_type = GPIO_INTR_POSEDGE; break;
        case 2: intr_type = GPIO_INTR_NEGEDGE; break;
        case 3: intr_type = GPIO_INTR_ANYEDGE; break;
        default: WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    }

    if (!ctx->gpio_evt_queue) {
        ctx->gpio_evt_queue = xQueueCreate(16, sizeof(wasmkit_gpio_evt_t));
        if (!ctx->gpio_evt_queue) {
            WASMKIT_RET_I32(WASMKIT_ERR_IO);
        }
    }

    esp_err_t err = gpio_install_isr_service(0);
    if (err != ESP_OK && err != ESP_ERR_INVALID_STATE) {
        WASMKIT_RET_I32(WASMKIT_ERR_IO);
    }

    if (gpio_set_intr_type((gpio_num_t)pin, intr_type) != ESP_OK) {
        WASMKIT_RET_I32(WASMKIT_ERR_IO);
    }

    s_isr_args[pin].ctx = ctx;
    s_isr_args[pin].pin = pin;
    gpio_isr_handler_remove((gpio_num_t)pin);
    if (gpio_isr_handler_add((gpio_num_t)pin, gpio_isr_handler, &s_isr_args[pin]) != ESP_OK) {
        WASMKIT_RET_I32(WASMKIT_ERR_IO);
    }
    ctx->gpio_irq_mask |= (1ULL << (uint32_t)pin);
    ctx->gpio_used_mask |= (1ULL << (uint32_t)pin);
    WASMKIT_RET_I32(WASMKIT_OK);
}

static int host_gpio_irq_disable(void *host_data, void *vm_ctx, const wasmz_val_t *params,
                                 size_t param_count, wasmz_val_t *results, size_t result_count)
{
    (void)vm_ctx;
    wasmkit_ctx_t *ctx = (wasmkit_ctx_t *)host_data;
    if (!ctx || param_count != 1 || result_count != 1) {
        WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    }
    int32_t pin = params[0].of.i32;
    if (!wasmkit_pin_allowed(ctx, pin)) {
        WASMKIT_RET_I32(WASMKIT_ERR_DENIED);
    }
    gpio_isr_handler_remove((gpio_num_t)pin);
    gpio_set_intr_type((gpio_num_t)pin, GPIO_INTR_DISABLE);
    ctx->gpio_irq_mask &= ~(1ULL << (uint32_t)pin);
    WASMKIT_RET_I32(WASMKIT_OK);
}

static int host_gpio_wait_event(void *host_data, void *vm_ctx, const wasmz_val_t *params,
                                size_t param_count, wasmz_val_t *results, size_t result_count)
{
    wasmkit_ctx_t *ctx = (wasmkit_ctx_t *)host_data;
    if (!ctx || param_count != 3 || result_count != 1) {
        WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    }
    uint32_t out_pin_ptr = (uint32_t)params[0].of.i32;
    uint32_t out_lvl_ptr = (uint32_t)params[1].of.i32;
    int32_t timeout_ms = params[2].of.i32;
    if (timeout_ms < 0) {
        WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    }
    if (!ctx->gpio_evt_queue) {
        WASMKIT_RET_I32(0);
    }

    wasmkit_gpio_evt_t evt;
    if (xQueueReceive(ctx->gpio_evt_queue, &evt, pdMS_TO_TICKS((uint32_t)timeout_ms)) == pdTRUE) {
        int32_t lvl = gpio_get_level((gpio_num_t)evt.pin);
        if (wasmkit_write_u32(vm_ctx, out_pin_ptr, (uint32_t)evt.pin) != 0 ||
            wasmkit_write_u32(vm_ctx, out_lvl_ptr, (uint32_t)lvl) != 0) {
            WASMKIT_RET_I32(WASMKIT_ERR_MEM_OOB);
        }
        WASMKIT_RET_I32(1);
    }
    WASMKIT_RET_I32(0);
}

void wasmkit_gpio_cleanup(wasmkit_ctx_t *ctx)
{
    for (int pin = 0; pin <= 48; pin++) {
        uint64_t bit = 1ULL << (uint32_t)pin;
        if (ctx->gpio_irq_mask & bit) {
            gpio_isr_handler_remove((gpio_num_t)pin);
            gpio_set_intr_type((gpio_num_t)pin, GPIO_INTR_DISABLE);
            s_isr_args[pin].ctx = NULL;
        }
        if (ctx->gpio_used_mask & bit) {
            gpio_reset_pin((gpio_num_t)pin);
        }
    }
    ctx->gpio_irq_mask = 0;
    ctx->gpio_used_mask = 0;
    if (ctx->gpio_evt_queue) {
        vQueueDelete(ctx->gpio_evt_queue);
        ctx->gpio_evt_queue = NULL;
    }
}

wasmz_error_t *wasmkit_register_gpio(wasmz_linker_t *linker, wasmkit_ctx_t *ctx)
{
    static const char *MOD = "esp_gpio";
    static const wasmz_val_kind_t one_i32[1]   = { WASMZ_VAL_I32 };
    static const wasmz_val_kind_t two_i32[2]   = { WASMZ_VAL_I32, WASMZ_VAL_I32 };
    static const wasmz_val_kind_t three_i32[3] = { WASMZ_VAL_I32, WASMZ_VAL_I32, WASMZ_VAL_I32 };

    wasmz_error_t *err = NULL;
    if ((err = wasmz_linker_define_func(linker, MOD, "config",
                                        three_i32, 3, one_i32, 1,
                                        host_gpio_config, ctx)) != NULL) return err;
    if ((err = wasmz_linker_define_func(linker, MOD, "write",
                                        two_i32, 2, one_i32, 1,
                                        host_gpio_write, ctx)) != NULL) return err;
    if ((err = wasmz_linker_define_func(linker, MOD, "read",
                                        one_i32, 1, one_i32, 1,
                                        host_gpio_read, ctx)) != NULL) return err;
    if ((err = wasmz_linker_define_func(linker, MOD, "irq_enable",
                                        two_i32, 2, one_i32, 1,
                                        host_gpio_irq_enable, ctx)) != NULL) return err;
    if ((err = wasmz_linker_define_func(linker, MOD, "irq_disable",
                                        one_i32, 1, one_i32, 1,
                                        host_gpio_irq_disable, ctx)) != NULL) return err;
    if ((err = wasmz_linker_define_func(linker, MOD, "wait_event",
                                        three_i32, 3, one_i32, 1,
                                        host_gpio_wait_event, ctx)) != NULL) return err;
    return NULL;
}
