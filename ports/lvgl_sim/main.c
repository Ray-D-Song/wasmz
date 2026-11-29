#include <errno.h>
#include <pthread.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include "lvgl.h"
#include "wasmkit_lvgl.h"
#include "wasmz.h"

/* ── Platform Sync Implementation for macOS/POSIX pthreads ── */

typedef struct {
    pthread_mutex_t mu;
    pthread_cond_t cond;
    bool signaled;
} posix_evt_sync_t;

static pthread_mutex_t g_lvgl_mux;

static void init_recursive_mux(void)
{
    pthread_mutexattr_t attr;
    pthread_mutexattr_init(&attr);
    pthread_mutexattr_settype(&attr, PTHREAD_MUTEX_RECURSIVE);
    pthread_mutex_init(&g_lvgl_mux, &attr);
    pthread_mutexattr_destroy(&attr);
}

void wasmkit_lvgl_port_lock(void)   { pthread_mutex_lock(&g_lvgl_mux); }
void wasmkit_lvgl_port_unlock(void) { pthread_mutex_unlock(&g_lvgl_mux); }

void *wasmkit_lvgl_evt_sync_create(void)
{
    posix_evt_sync_t *s = (posix_evt_sync_t *)calloc(1, sizeof(posix_evt_sync_t));
    if (!s) return NULL;
    pthread_mutex_init(&s->mu, NULL);
    pthread_cond_init(&s->cond, NULL);
    return s;
}

void wasmkit_lvgl_evt_sync_destroy(void *sync)
{
    posix_evt_sync_t *s = (posix_evt_sync_t *)sync;
    if (!s) return;
    pthread_cond_destroy(&s->cond);
    pthread_mutex_destroy(&s->mu);
    free(s);
}

void wasmkit_lvgl_evt_sync_lock(void *sync)
{
    posix_evt_sync_t *s = (posix_evt_sync_t *)sync;
    if (s) pthread_mutex_lock(&s->mu);
}

void wasmkit_lvgl_evt_sync_unlock(void *sync)
{
    posix_evt_sync_t *s = (posix_evt_sync_t *)sync;
    if (s) pthread_mutex_unlock(&s->mu);
}

void wasmkit_lvgl_evt_sync_signal(void *sync)
{
    posix_evt_sync_t *s = (posix_evt_sync_t *)sync;
    if (!s) return;
    /* Called while evt_sync_lock is held by push_event */
    s->signaled = true;
    pthread_cond_signal(&s->cond);
}

bool wasmkit_lvgl_evt_sync_wait(void *sync, int32_t timeout_ms)
{
    posix_evt_sync_t *s = (posix_evt_sync_t *)sync;
    if (!s) return false;
    pthread_mutex_lock(&s->mu);
    bool got = false;
    if (s->signaled) {
        s->signaled = false;
        got = true;
    } else if (timeout_ms < 0) {
        while (!s->signaled) {
            pthread_cond_wait(&s->cond, &s->mu);
        }
        s->signaled = false;
        got = true;
    } else if (timeout_ms > 0) {
        struct timespec ts;
        clock_gettime(CLOCK_REALTIME, &ts);
        ts.tv_sec += timeout_ms / 1000;
        ts.tv_nsec += (long)(timeout_ms % 1000) * 1000000L;
        if (ts.tv_nsec >= 1000000000L) {
            ts.tv_sec += 1;
            ts.tv_nsec -= 1000000000L;
        }
        while (!s->signaled) {
            int rc = pthread_cond_timedwait(&s->cond, &s->mu, &ts);
            if (rc == ETIMEDOUT) break;
        }
        if (s->signaled) {
            s->signaled = false;
            got = true;
        }
    }
    pthread_mutex_unlock(&s->mu);
    return got;
}

/* ── Minimal WASI + esp_sys Shims so ESP32-S3 .wasm Runs Unmodified ── */

static uint64_t monotonic_us(void)
{
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (uint64_t)ts.tv_sec * 1000000ULL + (uint64_t)ts.tv_nsec / 1000ULL;
}

static uint32_t sim_tick_ms(void)
{
    return (uint32_t)(monotonic_us() / 1000ULL);
}

static int shim_wasi_fd_write(void *hd, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *r, size_t rc)
{
    (void)hd;
    if (pc != 4 || rc != 1) return -1;
    int32_t fd = p[0].of.i32;
    uint32_t iovs = (uint32_t)p[1].of.i32;
    uint32_t iovs_len = (uint32_t)p[2].of.i32;
    uint32_t nwritten_ptr = (uint32_t)p[3].of.i32;
    if (fd != 1 && fd != 2) {
        r[0].kind = WASMZ_VAL_I32; r[0].of.i32 = 8;
        return 0;
    }
    uint32_t total = 0;
    for (uint32_t i = 0; i < iovs_len; i++) {
        uint32_t vec[2] = {0, 0};
        if (wasmz_context_read_memory(vm, iovs + i * 8U, 8, (uint8_t *)vec) != 0) return -1;
        if (vec[1] > 0) {
            uint8_t *buf = (uint8_t *)malloc(vec[1]);
            if (!buf) return -1;
            if (wasmz_context_read_memory(vm, vec[0], vec[1], buf) != 0) {
                free(buf);
                return -1;
            }
            fwrite(buf, 1, vec[1], fd == 1 ? stdout : stderr);
            free(buf);
            total += vec[1];
        }
    }
    fflush(fd == 1 ? stdout : stderr);
    wasmz_context_write_memory(vm, nwritten_ptr, (const uint8_t *)&total, sizeof(total));
    r[0].kind = WASMZ_VAL_I32; r[0].of.i32 = 0;
    return 0;
}

static int shim_wasi_clock_time_get(void *hd, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *r, size_t rc)
{
    (void)hd; (void)p;
    if (pc != 3 || rc != 1) return -1;
    uint64_t ns = monotonic_us() * 1000ULL;
    wasmz_context_write_memory(vm, (uint32_t)p[2].of.i32, (const uint8_t *)&ns, sizeof(ns));
    r[0].kind = WASMZ_VAL_I32; r[0].of.i32 = 0;
    return 0;
}

static int shim_wasi_random_get(void *hd, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *r, size_t rc)
{
    (void)hd;
    if (pc != 2 || rc != 1) return -1;
    uint32_t len = (uint32_t)p[1].of.i32;
    uint8_t *buf = len ? (uint8_t *)malloc(len) : NULL;
    if (len && !buf) return -1;
    for (uint32_t i = 0; i < len; i++) buf[i] = (uint8_t)rand();
    if (len) {
        wasmz_context_write_memory(vm, (uint32_t)p[0].of.i32, buf, len);
        free(buf);
    }
    r[0].kind = WASMZ_VAL_I32; r[0].of.i32 = 0;
    return 0;
}

static int shim_wasi_proc_exit(void *hd, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *r, size_t rc)
{
    (void)hd; (void)p; (void)pc; (void)r; (void)rc;
    wasmz_context_trap(vm, "proc_exit");
    return 1;
}

static int shim_sys_sleep_ms(void *hd, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *r, size_t rc)
{
    (void)hd; (void)vm;
    if (pc != 1 || rc != 1) return -1;
    if (p[0].of.i32 > 0) usleep((useconds_t)p[0].of.i32 * 1000U);
    r[0].kind = WASMZ_VAL_I32; r[0].of.i32 = 0;
    return 0;
}

static int shim_sys_uptime_us(void *hd, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *r, size_t rc)
{
    (void)hd; (void)vm; (void)p; (void)pc;
    if (rc != 1) return -1;
    r[0].kind = WASMZ_VAL_I64; r[0].of.i64 = (int64_t)monotonic_us();
    return 0;
}

static int shim_sys_random_u32(void *hd, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *r, size_t rc)
{
    (void)hd; (void)vm; (void)p; (void)pc;
    if (rc != 1) return -1;
    r[0].kind = WASMZ_VAL_I32; r[0].of.i32 = (int32_t)rand();
    return 0;
}

static int shim_sys_const_i32(int32_t val, wasmz_val_t *r, size_t rc)
{
    if (rc != 1) return -1;
    r[0].kind = WASMZ_VAL_I32;
    r[0].of.i32 = val;
    return 0;
}

static int shim_sys_heap_free(void *hd, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *r, size_t rc)
{
    (void)hd; (void)vm; (void)p; (void)pc;
    uint32_t t = (uint32_t)(monotonic_us() / 500000ULL);
    int32_t wave = (int32_t)((t % 8U) * 3072U);
    return shim_sys_const_i32(226 * 1024 - wave, r, rc);
}
static int shim_sys_heap_total(void *hd, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *r, size_t rc)
{ (void)hd; (void)vm; (void)p; (void)pc; return shim_sys_const_i32(348 * 1024, r, rc); }
static int shim_sys_heap_min_free(void *hd, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *r, size_t rc)
{ (void)hd; (void)vm; (void)p; (void)pc; return shim_sys_const_i32(198 * 1024, r, rc); }

static int shim_sys_psram_free(void *hd, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *r, size_t rc)
{ (void)hd; (void)vm; (void)p; (void)pc; return shim_sys_const_i32(7244 * 1024, r, rc); }
static int shim_sys_psram_total(void *hd, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *r, size_t rc)
{ (void)hd; (void)vm; (void)p; (void)pc; return shim_sys_const_i32(8192 * 1024, r, rc); }
static int shim_sys_psram_min_free(void *hd, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *r, size_t rc)
{ (void)hd; (void)vm; (void)p; (void)pc; return shim_sys_const_i32(7200 * 1024, r, rc); }

static int shim_sys_task_count(void *hd, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *r, size_t rc)
{ (void)hd; (void)vm; (void)p; (void)pc; return shim_sys_const_i32(11, r, rc); }

static int shim_sys_cpu_temp_mc(void *hd, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *r, size_t rc)
{ (void)hd; (void)vm; (void)p; (void)pc; return shim_sys_const_i32(41200, r, rc); }

static int shim_sys_log(void *hd, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *r, size_t rc)
{
    (void)hd;
    if (pc != 3 || rc != 1) return -1;
    int32_t len = p[2].of.i32;
    if (len > 0 && len < 4096) {
        char *buf = (char *)malloc((size_t)len + 1U);
        if (buf && wasmz_context_read_memory(vm, (uint32_t)p[1].of.i32, (size_t)len, (uint8_t *)buf) == 0) {
            buf[len] = '\0';
            printf("[sim-log %d] %s\n", p[0].of.i32, buf);
        }
        free(buf);
    }
    r[0].kind = WASMZ_VAL_I32; r[0].of.i32 = 0;
    return 0;
}

static void register_shims(wasmz_linker_t *linker)
{
    static const wasmz_val_kind_t k_i32[4] = { WASMZ_VAL_I32, WASMZ_VAL_I32, WASMZ_VAL_I32, WASMZ_VAL_I32 };
    static const wasmz_val_kind_t k_clk[3] = { WASMZ_VAL_I32, WASMZ_VAL_I64, WASMZ_VAL_I32 };
    static const wasmz_val_kind_t k_i64[1] = { WASMZ_VAL_I64 };

    wasmz_linker_define_func(linker, "wasi_snapshot_preview1", "fd_write", k_i32, 4, k_i32, 1, shim_wasi_fd_write, NULL);
    wasmz_linker_define_func(linker, "wasi_snapshot_preview1", "clock_time_get", k_clk, 3, k_i32, 1, shim_wasi_clock_time_get, NULL);
    wasmz_linker_define_func(linker, "wasi_snapshot_preview1", "random_get", k_i32, 2, k_i32, 1, shim_wasi_random_get, NULL);
    wasmz_linker_define_func(linker, "wasi_snapshot_preview1", "proc_exit", k_i32, 1, NULL, 0, shim_wasi_proc_exit, NULL);

    wasmz_linker_define_func(linker, "esp_sys", "sleep_ms", k_i32, 1, k_i32, 1, shim_sys_sleep_ms, NULL);
    wasmz_linker_define_func(linker, "esp_sys", "uptime_us", NULL, 0, k_i64, 1, shim_sys_uptime_us, NULL);
    wasmz_linker_define_func(linker, "esp_sys", "random_u32", NULL, 0, k_i32, 1, shim_sys_random_u32, NULL);
    wasmz_linker_define_func(linker, "esp_sys", "heap_free", NULL, 0, k_i32, 1, shim_sys_heap_free, NULL);
    wasmz_linker_define_func(linker, "esp_sys", "heap_total", NULL, 0, k_i32, 1, shim_sys_heap_total, NULL);
    wasmz_linker_define_func(linker, "esp_sys", "heap_min_free", NULL, 0, k_i32, 1, shim_sys_heap_min_free, NULL);
    wasmz_linker_define_func(linker, "esp_sys", "psram_free", NULL, 0, k_i32, 1, shim_sys_psram_free, NULL);
    wasmz_linker_define_func(linker, "esp_sys", "psram_total", NULL, 0, k_i32, 1, shim_sys_psram_total, NULL);
    wasmz_linker_define_func(linker, "esp_sys", "psram_min_free", NULL, 0, k_i32, 1, shim_sys_psram_min_free, NULL);
    wasmz_linker_define_func(linker, "esp_sys", "task_count", NULL, 0, k_i32, 1, shim_sys_task_count, NULL);
    wasmz_linker_define_func(linker, "esp_sys", "cpu_temp_mc", NULL, 0, k_i32, 1, shim_sys_cpu_temp_mc, NULL);
    wasmz_linker_define_func(linker, "esp_sys", "log", k_i32, 3, k_i32, 1, shim_sys_log, NULL);
}

/* ── Wasm Reactor Worker Thread (macOS Main Thread runs SDL2 + LVGL) ── */

typedef struct {
    const uint8_t *wasm_bytes;
    size_t wasm_len;
    lv_display_t *disp;
    volatile bool quit;
    int exit_status;
    uint32_t events_dispatched;
} sim_worker_args_t;

static void *wasm_worker_thread(void *arg)
{
    sim_worker_args_t *w = (sim_worker_args_t *)arg;

    wasmz_engine_t *engine = wasmz_engine_new();
    wasmz_store_t *store = wasmz_store_new(engine);
    wasmz_linker_t *linker = wasmz_linker_new();
    wasmz_module_t *mod = NULL;
    wasmz_instance_t *inst = NULL;

    wasmkit_lvgl_ctx_t lv;
    wasmkit_lvgl_ctx_init(&lv, true, w->disp);
    register_shims(linker);
    wasmz_error_t *err = wasmkit_register_lvgl(linker, &lv);
    if (err) {
        fprintf(stderr, "register_lvgl failed: %s\n", wasmz_error_message(err));
        wasmz_error_delete(err);
        w->exit_status = 1;
        goto cleanup;
    }

    if ((err = wasmz_module_new(engine, w->wasm_bytes, w->wasm_len, &mod)) != NULL ||
        (err = wasmz_instance_new_with_linker(store, mod, linker, &inst)) != NULL) {
        fprintf(stderr, "load failed: %s\n", wasmz_error_message(err));
        wasmz_error_delete(err);
        w->exit_status = 1;
        goto cleanup;
    }

    wasmz_val_t init_res = wasmz_val_i32(0);
    err = wasmz_instance_call(inst, "on_init", NULL, 0, &init_res, 1);
    if (err) {
        fprintf(stderr, "on_init failed: %s\n", wasmz_error_message(err));
        wasmz_error_delete(err);
        w->exit_status = 1;
        goto cleanup;
    }
    if (init_res.of.i32 != 0) {
        fprintf(stderr, "on_init() returned %d\n", init_res.of.i32);
        w->exit_status = 1;
        goto cleanup;
    }

    while (!w->quit) {
        int32_t n = 0;
        err = wasmkit_lvgl_pump_reactor(inst, &lv, 25, &n);
        if (err) {
            fprintf(stderr, "on_event trapped: %s\n", wasmz_error_message(err));
            wasmz_error_delete(err);
            w->exit_status = 1;
            break;
        }
        w->events_dispatched += (uint32_t)n;
    }

cleanup:
    wasmkit_lvgl_ctx_cleanup(&lv);
    wasmz_instance_delete(inst);
    wasmz_module_delete(mod);
    wasmz_linker_delete(linker);
    wasmz_store_delete(store);
    wasmz_engine_delete(engine);
    return NULL;
}

static uint8_t *read_entire_file(const char *path, size_t *out_len)
{
    FILE *f = fopen(path, "rb");
    if (!f) return NULL;
    fseek(f, 0, SEEK_END);
    long sz = ftell(f);
    fseek(f, 0, SEEK_SET);
    if (sz <= 0) {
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
    return buf;
}

int main(int argc, char **argv)
{
    if (argc < 2) {
        fprintf(stderr, "Usage: %s <app.wasm> [--duration-ms N]\n", argv[0]);
        return 2;
    }

    const char *wasm_path = argv[1];
    int duration_ms = 0;
    for (int i = 2; i < argc; i++) {
        if (strcmp(argv[i], "--duration-ms") == 0 && i + 1 < argc) {
            duration_ms = atoi(argv[++i]);
        }
    }

    size_t wasm_len = 0;
    uint8_t *wasm_bytes = read_entire_file(wasm_path, &wasm_len);
    if (!wasm_bytes) {
        fprintf(stderr, "Failed to read Wasm file: %s\n", wasm_path);
        return 1;
    }

    init_recursive_mux();
    lv_init();
    lv_tick_set_cb(sim_tick_ms);
    lv_display_t *disp = lv_sdl_window_create(240, 240);
    lv_sdl_window_set_title(disp, "wasmz ESP32-S3 Simulator (240x240)");
    lv_indev_t *mouse = lv_sdl_mouse_create();
    lv_indev_t *kbd = lv_sdl_keyboard_create();
    (void)mouse;
    (void)kbd;

    sim_worker_args_t worker = {
        .wasm_bytes = wasm_bytes,
        .wasm_len = wasm_len,
        .disp = disp,
        .quit = false,
        .exit_status = 0,
        .events_dispatched = 0,
    };

    pthread_t tid;
    pthread_attr_t tattr;
    pthread_attr_init(&tattr);
    pthread_attr_setstacksize(&tattr, 8U * 1024U * 1024U);
    int rc = pthread_create(&tid, &tattr, wasm_worker_thread, &worker);
    pthread_attr_destroy(&tattr);
    if (rc != 0) {
        fprintf(stderr, "Failed to spawn Wasm worker thread\n");
        free(wasm_bytes);
        return 1;
    }

    uint64_t start_us = monotonic_us();
    while (!worker.quit) {
        wasmkit_lvgl_port_lock();
        uint32_t next_ms = lv_timer_handler();
        lv_display_t *active = lv_display_get_next(NULL);
        wasmkit_lvgl_port_unlock();

        if (!active) {
            worker.quit = true;
            break;
        }
        if (duration_ms > 0 && (monotonic_us() - start_us) >= (uint64_t)duration_ms * 1000ULL) {
            worker.quit = true;
            break;
        }
        if (next_ms < 5) next_ms = 5;
        if (next_ms > 20) next_ms = 20;
        usleep(next_ms * 1000U);
    }

    pthread_join(tid, NULL);
    free(wasm_bytes);
    printf("wasmz-lvgl-sim exited cleanly (status=%d, reactor_events=%u)\n",
           worker.exit_status, worker.events_dispatched);
    return worker.exit_status;
}
