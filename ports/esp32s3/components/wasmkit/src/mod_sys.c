#include <string.h>
#include "driver/temperature_sensor.h"
#include "esp_heap_caps.h"
#include "esp_log.h"
#include "esp_random.h"
#include "esp_timer.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"
#include "wasmkit_priv.h"

static int host_sleep_ms(void *host_data, void *vm_ctx, const wasmz_val_t *params,
                         size_t param_count, wasmz_val_t *results, size_t result_count)
{
    (void)host_data;
    (void)vm_ctx;
    if (param_count != 1 || result_count != 1) {
        WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    }
    int32_t ms = params[0].of.i32;
    if (ms < 0) {
        WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    }
    if (ms > 0) {
        TickType_t ticks = pdMS_TO_TICKS((uint32_t)ms);
        if (ticks == 0) {
            ticks = 1;
        }
        vTaskDelay(ticks);
    } else {
        taskYIELD();
    }
    WASMKIT_RET_I32(WASMKIT_OK);
}

static int host_uptime_us(void *host_data, void *vm_ctx, const wasmz_val_t *params,
                          size_t param_count, wasmz_val_t *results, size_t result_count)
{
    (void)host_data;
    (void)vm_ctx;
    (void)params;
    (void)param_count;
    if (result_count != 1) {
        WASMKIT_RET_I64(0);
    }
    WASMKIT_RET_I64(esp_timer_get_time());
}

static int host_random_u32(void *host_data, void *vm_ctx, const wasmz_val_t *params,
                           size_t param_count, wasmz_val_t *results, size_t result_count)
{
    (void)host_data;
    (void)vm_ctx;
    (void)params;
    (void)param_count;
    (void)result_count;
    WASMKIT_RET_I32((int32_t)esp_random());
}

static int host_random_bytes(void *host_data, void *vm_ctx, const wasmz_val_t *params,
                             size_t param_count, wasmz_val_t *results, size_t result_count)
{
    (void)host_data;
    if (param_count != 2 || result_count != 1) {
        WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    }
    uint32_t ptr = (uint32_t)params[0].of.i32;
    int32_t len_i = params[1].of.i32;
    if (len_i < 0) {
        WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    }
    uint32_t len = (uint32_t)len_i;
    uint8_t tmp[256];
    uint32_t off = 0;

    while (off < len) {
        uint32_t n = len - off;
        if (n > sizeof(tmp)) {
            n = sizeof(tmp);
        }
        esp_fill_random(tmp, n);
        if (wasmz_context_write_memory(vm_ctx, ptr + off, tmp, n) != 0) {
            WASMKIT_RET_I32(WASMKIT_ERR_MEM_OOB);
        }
        off += n;
    }
    WASMKIT_RET_I32(len_i);
}

static int ret_heap_stat(size_t (*fn)(uint32_t), uint32_t caps, wasmz_val_t *results, size_t result_count)
{
    if (result_count != 1) {
        return -1;
    }
    WASMKIT_RET_I32((int32_t)fn(caps));
}

static int host_heap_free(void *hd, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *r, size_t rc)
{ (void)hd; (void)vm; (void)p; (void)pc; return ret_heap_stat(heap_caps_get_free_size, MALLOC_CAP_INTERNAL, r, rc); }

static int host_heap_total(void *hd, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *r, size_t rc)
{ (void)hd; (void)vm; (void)p; (void)pc; return ret_heap_stat(heap_caps_get_total_size, MALLOC_CAP_INTERNAL, r, rc); }

static int host_heap_min_free(void *hd, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *r, size_t rc)
{ (void)hd; (void)vm; (void)p; (void)pc; return ret_heap_stat(heap_caps_get_minimum_free_size, MALLOC_CAP_INTERNAL, r, rc); }

static int host_psram_free(void *hd, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *r, size_t rc)
{ (void)hd; (void)vm; (void)p; (void)pc; return ret_heap_stat(heap_caps_get_free_size, MALLOC_CAP_SPIRAM, r, rc); }

static int host_psram_total(void *hd, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *r, size_t rc)
{ (void)hd; (void)vm; (void)p; (void)pc; return ret_heap_stat(heap_caps_get_total_size, MALLOC_CAP_SPIRAM, r, rc); }

static int host_psram_min_free(void *hd, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *r, size_t rc)
{ (void)hd; (void)vm; (void)p; (void)pc; return ret_heap_stat(heap_caps_get_minimum_free_size, MALLOC_CAP_SPIRAM, r, rc); }

static int host_task_count(void *hd, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *results, size_t rc)
{
    (void)hd; (void)vm; (void)p; (void)pc;
    if (rc != 1) return -1;
    WASMKIT_RET_I32((int32_t)uxTaskGetNumberOfTasks());
}

static temperature_sensor_handle_t s_tsens = NULL;
static bool s_tsens_failed = false;

static int host_cpu_temp_mc(void *hd, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *results, size_t rc)
{
    (void)hd; (void)vm; (void)p; (void)pc;
    if (rc != 1) return -1;
    if (wasmkit_is_qemu() || s_tsens_failed) {
        WASMKIT_RET_I32(WASMKIT_ERR_UNSUPPORTED);
    }
    if (!s_tsens) {
        temperature_sensor_config_t cfg = TEMPERATURE_SENSOR_CONFIG_DEFAULT(-10, 80);
        if (temperature_sensor_install(&cfg, &s_tsens) != ESP_OK ||
            temperature_sensor_enable(s_tsens) != ESP_OK) {
            if (s_tsens) {
                temperature_sensor_uninstall(s_tsens);
                s_tsens = NULL;
            }
            s_tsens_failed = true;
            WASMKIT_RET_I32(WASMKIT_ERR_UNSUPPORTED);
        }
    }
    float c = 0.0f;
    if (temperature_sensor_get_celsius(s_tsens, &c) != ESP_OK) {
        WASMKIT_RET_I32(WASMKIT_ERR_IO);
    }
    WASMKIT_RET_I32((int32_t)(c * 1000.0f));
}

static int host_log(void *host_data, void *vm_ctx, const wasmz_val_t *params,
                    size_t param_count, wasmz_val_t *results, size_t result_count)
{
    (void)host_data;
    if (param_count != 3 || result_count != 1) {
        WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    }
    int32_t level = params[0].of.i32;
    uint32_t ptr = (uint32_t)params[1].of.i32;
    int32_t len_i = params[2].of.i32;
    if (len_i < 0) {
        WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    }

    char buf[256];
    uint32_t n = (uint32_t)len_i;
    if (n >= sizeof(buf)) {
        n = sizeof(buf) - 1;
    }
    if (n > 0 && wasmz_context_read_memory(vm_ctx, ptr, n, (uint8_t *)buf) != 0) {
        WASMKIT_RET_I32(WASMKIT_ERR_MEM_OOB);
    }
    buf[n] = '\0';
    wasmkit_net_log_append(buf, n);
    wasmkit_net_log_append("\n", 1);

    switch (level) {
        case 0: ESP_LOGE("wasm", "%s", buf); break;
        case 1: ESP_LOGW("wasm", "%s", buf); break;
        case 3: ESP_LOGD("wasm", "%s", buf); break;
        default: ESP_LOGI("wasm", "%s", buf); break;
    }
    WASMKIT_RET_I32(WASMKIT_OK);
}

wasmz_error_t *wasmkit_register_sys(wasmz_linker_t *linker, wasmkit_ctx_t *ctx)
{
    static const char *MOD = "esp_sys";
    static const wasmz_val_kind_t one_i32[1]   = { WASMZ_VAL_I32 };
    static const wasmz_val_kind_t one_i64[1]   = { WASMZ_VAL_I64 };
    static const wasmz_val_kind_t two_i32[2]   = { WASMZ_VAL_I32, WASMZ_VAL_I32 };
    static const wasmz_val_kind_t three_i32[3] = { WASMZ_VAL_I32, WASMZ_VAL_I32, WASMZ_VAL_I32 };

    wasmz_error_t *err = NULL;
    if ((err = wasmz_linker_define_func(linker, MOD, "sleep_ms",
                                        one_i32, 1, one_i32, 1,
                                        host_sleep_ms, ctx)) != NULL) return err;
    if ((err = wasmz_linker_define_func(linker, MOD, "uptime_us",
                                        NULL, 0, one_i64, 1,
                                        host_uptime_us, ctx)) != NULL) return err;
    if ((err = wasmz_linker_define_func(linker, MOD, "random_u32",
                                        NULL, 0, one_i32, 1,
                                        host_random_u32, ctx)) != NULL) return err;
    if ((err = wasmz_linker_define_func(linker, MOD, "random_bytes",
                                        two_i32, 2, one_i32, 1,
                                        host_random_bytes, ctx)) != NULL) return err;
    if ((err = wasmz_linker_define_func(linker, MOD, "heap_free",
                                        NULL, 0, one_i32, 1,
                                        host_heap_free, ctx)) != NULL) return err;
    if ((err = wasmz_linker_define_func(linker, MOD, "heap_total",
                                        NULL, 0, one_i32, 1,
                                        host_heap_total, ctx)) != NULL) return err;
    if ((err = wasmz_linker_define_func(linker, MOD, "heap_min_free",
                                        NULL, 0, one_i32, 1,
                                        host_heap_min_free, ctx)) != NULL) return err;
    if ((err = wasmz_linker_define_func(linker, MOD, "psram_free",
                                        NULL, 0, one_i32, 1,
                                        host_psram_free, ctx)) != NULL) return err;
    if ((err = wasmz_linker_define_func(linker, MOD, "psram_total",
                                        NULL, 0, one_i32, 1,
                                        host_psram_total, ctx)) != NULL) return err;
    if ((err = wasmz_linker_define_func(linker, MOD, "psram_min_free",
                                        NULL, 0, one_i32, 1,
                                        host_psram_min_free, ctx)) != NULL) return err;
    if ((err = wasmz_linker_define_func(linker, MOD, "task_count",
                                        NULL, 0, one_i32, 1,
                                        host_task_count, ctx)) != NULL) return err;
    if ((err = wasmz_linker_define_func(linker, MOD, "cpu_temp_mc",
                                        NULL, 0, one_i32, 1,
                                        host_cpu_temp_mc, ctx)) != NULL) return err;
    if ((err = wasmz_linker_define_func(linker, MOD, "log",
                                        three_i32, 3, one_i32, 1,
                                        host_log, ctx)) != NULL) return err;
    return NULL;
}
