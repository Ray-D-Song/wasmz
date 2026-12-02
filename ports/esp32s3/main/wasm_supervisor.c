#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include "esp_heap_caps.h"
#include "esp_timer.h"
#include "freertos/FreeRTOS.h"
#include "freertos/queue.h"
#include "freertos/semphr.h"
#include "freertos/task.h"
#include "wasmkit.h"
#include "wasmz.h"

extern const uint8_t _binary_lvgl_demo_wasm_start[] asm("_binary_lvgl_demo_wasm_start");
extern const uint8_t _binary_lvgl_demo_wasm_end[] asm("_binary_lvgl_demo_wasm_end");
extern const uint8_t _binary_sysmon_rust_wasm_start[] asm("_binary_sysmon_rust_wasm_start");
extern const uint8_t _binary_sysmon_rust_wasm_end[] asm("_binary_sysmon_rust_wasm_end");

typedef enum {
    SUP_CMD_SWITCH = 1,
    SUP_CMD_STOP = 2,
    SUP_CMD_RUN_TESTS = 3,
} sup_cmd_kind_t;

typedef struct {
    sup_cmd_kind_t kind;
    char app_name[WASMKIT_APP_NAME_MAX];
} sup_cmd_t;

static QueueHandle_t s_cmd_q = NULL;
static SemaphoreHandle_t s_state_mux = NULL;
static wasmkit_ctx_t *volatile s_active_wk = NULL;
static volatile bool s_stop_flag = false;

static wasmkit_runtime_status_t s_status = {
    .active_app = "@sysmon_rust.wasm",
    .last_error = "",
    .app_running = false,
};

static void set_status(const char *app, bool running, const char *err)
{
    if (s_state_mux) xSemaphoreTake(s_state_mux, portMAX_DELAY);
    if (app) snprintf(s_status.active_app, sizeof(s_status.active_app), "%s", app);
    s_status.app_running = running;
    if (err) snprintf(s_status.last_error, sizeof(s_status.last_error), "%s", err);
    if (s_state_mux) xSemaphoreGive(s_state_mux);
}

static void show_idle_banner(lv_display_t *disp, const char *title, const char *detail)
{
    if (!disp) return;
    char ip[32];
    wasmkit_net_get_ip(ip, sizeof(ip));

    wasmkit_lvgl_port_lock();
    lv_obj_t *scr = lv_display_get_screen_active(disp);
    if (scr) {
        lv_obj_clean(scr);
        lv_obj_set_style_bg_color(scr, lv_color_hex(0x0B1324), 0);
        lv_obj_set_style_bg_opa(scr, LV_OPA_COVER, 0);

        lv_obj_t *lbl = lv_label_create(scr);
        lv_obj_set_style_text_font(lbl, &lv_font_montserrat_16, 0);
        lv_obj_set_style_text_color(lbl, lv_color_hex(0x5CE1E6), 0);
        lv_obj_set_width(lbl, 220);
        lv_label_set_long_mode(lbl, LV_LABEL_LONG_WRAP);
        char msg[256];
        snprintf(msg, sizeof(msg), "%s\nIP: %s:%d\n%s",
                 title ? title : "esp32-wasm-runtime",
                 ip, WASMKIT_NET_HTTP_PORT,
                 detail ? detail : "Ready for OTA");
        lv_label_set_text(lbl, msg);
        lv_obj_center(lbl);
    }
    wasmkit_lvgl_port_unlock();
}

static uint8_t *load_app_bytes(const char *app_name, size_t *out_len, bool *out_free)
{
    *out_free = false;
    if (strcmp(app_name, "@sysmon_rust.wasm") == 0) {
        *out_len = (size_t)(_binary_sysmon_rust_wasm_end - _binary_sysmon_rust_wasm_start);
        return (uint8_t *)_binary_sysmon_rust_wasm_start;
    }
    if (strcmp(app_name, "@lvgl_demo.wasm") == 0) {
        *out_len = (size_t)(_binary_lvgl_demo_wasm_end - _binary_lvgl_demo_wasm_start);
        return (uint8_t *)_binary_lvgl_demo_wasm_start;
    }

    char path[64];
    snprintf(path, sizeof(path), "/wasm/%s", app_name);
    FILE *f = fopen(path, "rb");
    if (!f) return NULL;
    fseek(f, 0, SEEK_END);
    long sz = ftell(f);
    fseek(f, 0, SEEK_SET);
    if (sz <= 8 || sz > 3 * 1024 * 1024) {
        fclose(f);
        return NULL;
    }
    uint8_t *buf = (uint8_t *)malloc((size_t)sz);
    if (!buf || fread(buf, 1, (size_t)sz, f) != (size_t)sz) {
        free(buf);
        fclose(f);
        return NULL;
    }
    fclose(f);
    *out_len = (size_t)sz;
    *out_free = true;
    return buf;
}

static bool hook_validate_wasm(const uint8_t *bytes, size_t len, char *err_buf, size_t err_cap)
{
    wasmz_engine_t *eng = wasmz_engine_new();
    if (!eng) {
        snprintf(err_buf, err_cap, "engine_new OOM");
        return false;
    }
    wasmz_module_t *mod = NULL;
    wasmz_error_t *err = wasmz_module_new(eng, bytes, len, &mod);
    if (err) {
        snprintf(err_buf, err_cap, "%s", wasmz_error_message(err));
        wasmz_error_delete(err);
        wasmz_engine_delete(eng);
        return false;
    }
    wasmz_module_delete(mod);
    wasmz_engine_delete(eng);
    return true;
}

static void hook_request_switch(const char *app_name)
{
    if (!s_cmd_q || !app_name) return;
    sup_cmd_t cmd;
    memset(&cmd, 0, sizeof(cmd));
    cmd.kind = SUP_CMD_SWITCH;
    snprintf(cmd.app_name, sizeof(cmd.app_name), "%s", app_name);
    s_stop_flag = true;
    if (s_active_wk) wasmkit_lvgl_request_stop(&s_active_wk->lvgl);
    xQueueSend(s_cmd_q, &cmd, pdMS_TO_TICKS(100));
}

static void hook_request_stop(void)
{
    if (!s_cmd_q) return;
    sup_cmd_t cmd = { .kind = SUP_CMD_STOP };
    s_stop_flag = true;
    if (s_active_wk) wasmkit_lvgl_request_stop(&s_active_wk->lvgl);
    xQueueSend(s_cmd_q, &cmd, pdMS_TO_TICKS(100));
}

static void hook_get_status(wasmkit_runtime_status_t *out)
{
    if (!out) return;
    if (s_state_mux) xSemaphoreTake(s_state_mux, portMAX_DELAY);
    *out = s_status;
    if (s_state_mux) xSemaphoreGive(s_state_mux);
    out->heap_free = heap_caps_get_free_size(MALLOC_CAP_INTERNAL);
    out->psram_free = heap_caps_get_free_size(MALLOC_CAP_SPIRAM);
    out->uptime_s = esp_timer_get_time() / 1000000LL;
}

static void run_single_app(lv_display_t *disp, const char *app_name, int32_t max_ms)
{
    size_t wasm_len = 0;
    bool need_free = false;
    uint8_t *wasm_bytes = load_app_bytes(app_name, &wasm_len, &need_free);
    if (!wasm_bytes) {
        char msg[96];
        snprintf(msg, sizeof(msg), "failed to read %s", app_name);
        set_status(app_name, false, msg);
        show_idle_banner(disp, "Load Failed", msg);
        return;
    }

    wasmz_engine_t *engine = wasmz_engine_new();
    wasmz_store_t *store = wasmz_store_new(engine);
    wasmz_linker_t *linker = wasmz_linker_new();
    wasmz_module_t *mod = NULL;
    wasmz_instance_t *inst = NULL;

    wasmkit_ctx_t *wk = (wasmkit_ctx_t *)calloc(1, sizeof(wasmkit_ctx_t));
    if (!wk) {
        if (need_free) free(wasm_bytes);
        set_status(app_name, false, "wasmkit_ctx OOM");
        show_idle_banner(disp, "Memory Error", "wasmkit_ctx OOM");
        wasmz_linker_delete(linker);
        wasmz_store_delete(store);
        wasmz_engine_delete(engine);
        return;
    }
    wasmkit_policy_t pol = wasmkit_policy_default_esp32s3();
    wasmkit_ctx_init(wk, &pol);
    wasmkit_ctx_attach_lvgl(wk, disp);

    s_stop_flag = false;
    s_active_wk = wk;

    wasmz_error_t *err = wasmkit_register_all(linker, wk);
    if (!err) err = wasmz_module_new(engine, wasm_bytes, wasm_len, &mod);
    if (!err) err = wasmz_instance_new_with_linker(store, mod, linker, &inst);

    if (err) {
        char ebuf[128];
        snprintf(ebuf, sizeof(ebuf), "%s", wasmz_error_message(err));
        wasmz_error_delete(err);
        set_status(app_name, false, ebuf);
        show_idle_banner(disp, "Wasm Compile/Link Err", ebuf);
        goto cleanup;
    }

    if (wasmz_instance_is_command(inst)) {
        set_status(app_name, true, "");
        err = wasmz_instance_call_start(inst);
        if (err) {
            char ebuf[128];
            snprintf(ebuf, sizeof(ebuf), "%s", wasmz_error_message(err));
            wasmz_error_delete(err);
            set_status(app_name, false, ebuf);
            show_idle_banner(disp, "Wasm Runtime Trap", ebuf);
        } else {
            set_status(app_name, false, "");
        }
    } else {
        wasmz_val_t init_res = wasmz_val_i32(0);
        err = wasmz_instance_initialize(inst);
        if (!err) {
            err = wasmz_instance_call(inst, "on_init", NULL, 0, &init_res, 1);
        }
        if (err || init_res.of.i32 != 0) {
            char ebuf[128];
            if (err) {
                snprintf(ebuf, sizeof(ebuf), "%s", wasmz_error_message(err));
                wasmz_error_delete(err);
            } else {
                snprintf(ebuf, sizeof(ebuf), "on_init returned %d", (int)init_res.of.i32);
            }
            set_status(app_name, false, ebuf);
            show_idle_banner(disp, "Reactor Init Error", ebuf);
            goto cleanup;
        }

        set_status(app_name, true, "");
        printf("[supervisor] running '%s' (%zu bytes)\n", app_name, wasm_len);
        int64_t deadline = (max_ms > 0) ? (esp_timer_get_time() + (int64_t)max_ms * 1000LL) : 0;

        while (!s_stop_flag) {
            if (deadline > 0 && esp_timer_get_time() >= deadline) {
                break;
            }
            int32_t n = 0;
            err = wasmkit_lvgl_pump_reactor(inst, &wk->lvgl, 50, &n);
            if (err) {
                char ebuf[128];
                snprintf(ebuf, sizeof(ebuf), "%s", wasmz_error_message(err));
                wasmz_error_delete(err);
                set_status(app_name, false, ebuf);
                show_idle_banner(disp, "Reactor Trap", ebuf);
                break;
            }
        }
    }

cleanup:
    s_active_wk = NULL;
    wasmkit_ctx_cleanup(wk);
    free(wk);
    wasmz_instance_delete(inst);
    wasmz_module_delete(mod);
    wasmz_linker_delete(linker);
    wasmz_store_delete(store);
    wasmz_engine_delete(engine);
    if (need_free && wasm_bytes) {
        free(wasm_bytes);
    }
}

void wasm_supervisor_run(lv_display_t *disp, void (*run_tests_cb)(void))
{
    s_cmd_q = xQueueCreate(8, sizeof(sup_cmd_t));
    s_state_mux = xSemaphoreCreateMutex();

    wasmkit_net_hooks_t hooks = {
        .validate_wasm = hook_validate_wasm,
        .request_switch = hook_request_switch,
        .request_stop = hook_request_stop,
        .request_run_tests = run_tests_cb,
        .get_status = hook_get_status,
    };
    wasmkit_net_start(&hooks);

    char initial_app[WASMKIT_APP_NAME_MAX] = {0};
    if (!wasmkit_net_get_active_app(initial_app, sizeof(initial_app))) {
        snprintf(initial_app, sizeof(initial_app), "@sysmon_rust.wasm");
        wasmkit_net_set_active_app(initial_app);
    }

    sup_cmd_t cur = { .kind = SUP_CMD_SWITCH };
    snprintf(cur.app_name, sizeof(cur.app_name), "%s", initial_app);

    for (;;) {
        if (cur.kind == SUP_CMD_SWITCH) {
            run_single_app(disp, cur.app_name, 0);
            /* If exited/trapped without a new queued command, wait for next OTA/console command */
            if (xQueueReceive(s_cmd_q, &cur, 0) != pdTRUE) {
                if (s_status.last_error[0] == '\0') {
                    show_idle_banner(disp, "esp32-wasm-runtime", "Idle - Send .wasm via Wi-Fi");
                }
                xQueueReceive(s_cmd_q, &cur, portMAX_DELAY);
            }
        } else {
            set_status("@stopped", false, "");
            show_idle_banner(disp, "esp32-wasm-runtime", "Stopped - Ready for OTA");
            xQueueReceive(s_cmd_q, &cur, portMAX_DELAY);
        }
    }
}

bool wasm_supervisor_test_spiffs_hotswap(lv_display_t *disp)
{
    /* Write embedded sysmon_rust.wasm to SPIFFS, hot-swap run it, then unlink */
    size_t sz = (size_t)(_binary_sysmon_rust_wasm_end - _binary_sysmon_rust_wasm_start);
    FILE *f = fopen("/wasm/ci_hotswap.wasm", "wb");
    if (!f) {
        printf("      [hotswap-test] fopen write failed\n");
        return false;
    }
    bool wrote_ok = (fwrite(_binary_sysmon_rust_wasm_start, 1, sz, f) == sz);
    fclose(f);
    if (!wrote_ok) {
        printf("      [hotswap-test] fwrite failed\n");
        unlink("/wasm/ci_hotswap.wasm");
        return false;
    }

    char verr[128] = {0};
    if (!hook_validate_wasm(_binary_sysmon_rust_wasm_start, sz, verr, sizeof(verr))) {
        printf("      [hotswap-test] validate failed: %s\n", verr);
        unlink("/wasm/ci_hotswap.wasm");
        return false;
    }

    run_single_app(disp, "ci_hotswap.wasm", 650);
    printf("      [hotswap-test] after run: active='%s' running=%d err='%s'\n",
           s_status.active_app, (int)s_status.app_running, s_status.last_error);
    bool ok = s_status.app_running && strcmp(s_status.active_app, "ci_hotswap.wasm") == 0;
    unlink("/wasm/ci_hotswap.wasm");
    return ok;
}
