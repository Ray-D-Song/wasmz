#include <inttypes.h>
#include <math.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

#include "esp_chip_info.h"
#include "esp_flash.h"
#include "esp_heap_caps.h"
#include "esp_system.h"
#include "esp_timer.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"
#include "wasmkit.h"
#include "wasmz.h"

extern const uint8_t _binary_hw_demo_wasm_start[] asm("_binary_hw_demo_wasm_start");
extern const uint8_t _binary_hw_demo_wasm_end[] asm("_binary_hw_demo_wasm_end");
extern const uint8_t _binary_lvgl_demo_wasm_start[] asm("_binary_lvgl_demo_wasm_start");
extern const uint8_t _binary_lvgl_demo_wasm_end[] asm("_binary_lvgl_demo_wasm_end");
extern const uint8_t _binary_sysmon_rust_wasm_start[] asm("_binary_sysmon_rust_wasm_start");
extern const uint8_t _binary_sysmon_rust_wasm_end[] asm("_binary_sysmon_rust_wasm_end");

void wasm_supervisor_run(lv_display_t *disp, void (*run_tests_cb)(void));
bool wasm_supervisor_test_spiffs_hotswap(lv_display_t *disp);

static int failures = 0;

#define CHECK(cond, fmt, ...)                                      \
    do {                                                           \
        if (!(cond)) {                                             \
            failures++;                                            \
            printf("FAIL %s:%d: " fmt "\n", __FILE__, __LINE__, ##__VA_ARGS__); \
        }                                                          \
    } while (0)

static int check_ok(wasmz_error_t *err, const char *what)
{
    if (err == NULL) {
        return 0;
    }
    failures++;
    printf("FAIL %s: %s\n", what, wasmz_error_message(err));
    wasmz_error_delete(err);
    return 1;
}

/* ── Embedded Wasm test modules (kept in Flash .rodata) ────────────────── */

/* fib(n: i32) -> i32 (recursive) */
static const uint8_t FIB_WASM[] = {
    0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00, 0x01, 0x06, 0x01, 0x60,
    0x01, 0x7f, 0x01, 0x7f, 0x03, 0x02, 0x01, 0x00, 0x07, 0x07, 0x01, 0x03,
    0x66, 0x69, 0x62, 0x00, 0x00, 0x0a, 0x1e, 0x01, 0x1c, 0x00, 0x20, 0x00,
    0x41, 0x02, 0x48, 0x04, 0x7f, 0x20, 0x00, 0x05, 0x20, 0x00, 0x41, 0x01,
    0x6b, 0x10, 0x00, 0x20, 0x00, 0x41, 0x02, 0x6b, 0x10, 0x00, 0x6a, 0x0b,
    0x0b
};

/* counter-global: run(n: i32) -> i32 */
static const uint8_t COUNTER_GLOBAL_WASM[] = {
    0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00, 0x01, 0x06, 0x01, 0x60,
    0x01, 0x7f, 0x01, 0x7f, 0x03, 0x02, 0x01, 0x00, 0x06, 0x06, 0x01, 0x7f,
    0x01, 0x41, 0x00, 0x0b, 0x07, 0x07, 0x01, 0x03, 0x72, 0x75, 0x6e, 0x00,
    0x00, 0x0a, 0x18, 0x01, 0x16, 0x00, 0x20, 0x00, 0x24, 0x00, 0x03, 0x40,
    0x23, 0x00, 0x41, 0x01, 0x6b, 0x24, 0x00, 0x23, 0x00, 0x0d, 0x00, 0x0b,
    0x23, 0x00, 0x0b,
};

/* Host imports module from tests/capi/main.c */
static const uint8_t HOST_IMPORTS_WASM[] = {
    0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00, 0x01, 0x29, 0x07, 0x60,
    0x09, 0x7f, 0x7f, 0x7f, 0x7f, 0x7f, 0x7e, 0x7e, 0x7f, 0x7f, 0x01, 0x7f,
    0x60, 0x04, 0x7f, 0x7e, 0x7d, 0x7c, 0x01, 0x7e, 0x60, 0x01, 0x7f, 0x00,
    0x60, 0x00, 0x01, 0x7f, 0x60, 0x00, 0x01, 0x7e, 0x60, 0x00, 0x00, 0x60,
    0x00, 0x01, 0x7d, 0x02, 0x44, 0x04, 0x16, 0x77, 0x61, 0x73, 0x69, 0x5f,
    0x73, 0x6e, 0x61, 0x70, 0x73, 0x68, 0x6f, 0x74, 0x5f, 0x70, 0x72, 0x65,
    0x76, 0x69, 0x65, 0x77, 0x31, 0x09, 0x70, 0x61, 0x74, 0x68, 0x5f, 0x6f,
    0x70, 0x65, 0x6e, 0x00, 0x00, 0x03, 0x65, 0x6e, 0x76, 0x03, 0x6d, 0x69,
    0x78, 0x00, 0x01, 0x03, 0x65, 0x6e, 0x76, 0x04, 0x73, 0x69, 0x6e, 0x6b,
    0x00, 0x02, 0x03, 0x65, 0x6e, 0x76, 0x04, 0x62, 0x6f, 0x6f, 0x6d, 0x00,
    0x03, 0x03, 0x06, 0x05, 0x03, 0x04, 0x05, 0x06, 0x03, 0x07, 0x3f, 0x05,
    0x0e, 0x63, 0x61, 0x6c, 0x6c, 0x5f, 0x70, 0x61, 0x74, 0x68, 0x5f, 0x6f,
    0x70, 0x65, 0x6e, 0x00, 0x04, 0x08, 0x63, 0x61, 0x6c, 0x6c, 0x5f, 0x6d,
    0x69, 0x78, 0x00, 0x05, 0x09, 0x63, 0x61, 0x6c, 0x6c, 0x5f, 0x73, 0x69,
    0x6e, 0x6b, 0x00, 0x06, 0x07, 0x67, 0x65, 0x74, 0x5f, 0x66, 0x33, 0x32,
    0x00, 0x07, 0x09, 0x63, 0x61, 0x6c, 0x6c, 0x5f, 0x62, 0x6f, 0x6f, 0x6d,
    0x00, 0x08, 0x0a, 0x5d, 0x05, 0x27, 0x00, 0x41, 0x0b, 0x41, 0x16, 0x41,
    0x21, 0x41, 0x2c, 0x41, 0x37, 0x42, 0x88, 0xef, 0x99, 0xab, 0xc5, 0xe8,
    0x8c, 0x91, 0x11, 0x42, 0x89, 0xb3, 0xaa, 0xdd, 0xcb, 0xb9, 0xb7, 0x77,
    0x41, 0xd8, 0x00, 0x41, 0xe3, 0x00, 0x10, 0x00, 0x0b, 0x1e, 0x00, 0x41,
    0x07, 0x42, 0xef, 0x9b, 0xaf, 0xcd, 0xf8, 0xac, 0xd1, 0x91, 0x01, 0x43,
    0x00, 0x00, 0xc0, 0x3f, 0x44, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x02,
    0x40, 0x10, 0x01, 0x0b, 0x07, 0x00, 0x41, 0xd2, 0x09, 0x10, 0x02, 0x0b,
    0x07, 0x00, 0x43, 0x00, 0x00, 0x60, 0x40, 0x0b, 0x04, 0x00, 0x10, 0x03,
    0x0b,
};

/* memory (min 1 page): store32(addr, val), load32(addr)->i32, grow(pages)->i32 */
static const uint8_t MEM_GROW_WASM[] = {
    0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00, 0x01, 0x0b, 0x02, 0x60,
    0x02, 0x7f, 0x7f, 0x00, 0x60, 0x01, 0x7f, 0x01, 0x7f, 0x03, 0x04, 0x03,
    0x00, 0x01, 0x01, 0x05, 0x03, 0x01, 0x00, 0x01, 0x07, 0x21, 0x04, 0x03,
    0x6d, 0x65, 0x6d, 0x02, 0x00, 0x07, 0x73, 0x74, 0x6f, 0x72, 0x65, 0x33,
    0x32, 0x00, 0x00, 0x06, 0x6c, 0x6f, 0x61, 0x64, 0x33, 0x32, 0x00, 0x01,
    0x04, 0x67, 0x72, 0x6f, 0x77, 0x00, 0x02, 0x0a, 0x1a, 0x03, 0x09, 0x00,
    0x20, 0x00, 0x20, 0x01, 0x36, 0x02, 0x00, 0x0b, 0x07, 0x00, 0x20, 0x00,
    0x28, 0x02, 0x00, 0x0b, 0x06, 0x00, 0x20, 0x00, 0x40, 0x00, 0x0b
};

/* div(a: i32, b: i32) -> i32 */
static const uint8_t TRAP_DIV0_WASM[] = {
    0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00, 0x01, 0x07, 0x01, 0x60,
    0x02, 0x7f, 0x7f, 0x01, 0x7f, 0x03, 0x02, 0x01, 0x00, 0x07, 0x07, 0x01,
    0x03, 0x64, 0x69, 0x76, 0x00, 0x00, 0x0a, 0x09, 0x01, 0x07, 0x00, 0x20,
    0x00, 0x20, 0x01, 0x6d, 0x0b
};

/* ── Host callbacks ─────────────────────────────────────────────────────── */

#define PATH_OPEN_DIRFLAGS 0x1122334455667788LL
#define PATH_OPEN_OFLAGS   (-0x0011223344556677LL)
#define MIX_I64            0x0123456789abcdefLL

static const int PATH_OPEN_TAG = 0xA1;
static const int MIX_TAG = 0xB2;
static const int SINK_TAG = 0xC3;
static int sink_seen = 0;

static int host_path_open(void *host_data, void *ctx, const wasmz_val_t *params,
                          size_t param_count, wasmz_val_t *results, size_t result_count)
{
    (void)ctx;
    CHECK(host_data == &PATH_OPEN_TAG, "path_open: wrong host_data");
    CHECK(param_count == 9, "path_open: param_count = %zu", param_count);
    CHECK(result_count == 1, "path_open: result_count = %zu", result_count);

    const int32_t expected_i32[5] = { 11, 22, 33, 44, 55 };
    for (size_t i = 0; i < 5; i++) {
        CHECK(params[i].kind == WASMZ_VAL_I32 && params[i].of.i32 == expected_i32[i],
              "path_open param %zu mismatch", i);
    }
    CHECK(params[5].kind == WASMZ_VAL_I64 && params[5].of.i64 == PATH_OPEN_DIRFLAGS,
          "path_open param 5 mismatch");
    CHECK(params[6].kind == WASMZ_VAL_I64 && params[6].of.i64 == PATH_OPEN_OFLAGS,
          "path_open param 6 mismatch");
    CHECK(params[7].of.i32 == 88 && params[8].of.i32 == 99,
          "path_open param 7/8 mismatch");

    results[0].kind = WASMZ_VAL_I32;
    results[0].of.i32 = 4242;
    return 0;
}

static int host_mix(void *host_data, void *ctx, const wasmz_val_t *params,
                    size_t param_count, wasmz_val_t *results, size_t result_count)
{
    (void)ctx;
    CHECK(host_data == &MIX_TAG, "mix: wrong host_data");
    CHECK(param_count == 4 && result_count == 1, "mix arity mismatch");
    CHECK(params[0].kind == WASMZ_VAL_I32 && params[0].of.i32 == 7, "mix p0");
    CHECK(params[1].kind == WASMZ_VAL_I64 && params[1].of.i64 == MIX_I64, "mix p1");
    CHECK(params[2].kind == WASMZ_VAL_F32 && params[2].of.f32 == 1.5f, "mix p2");
    CHECK(params[3].kind == WASMZ_VAL_F64 && params[3].of.f64 == 2.25, "mix p3");

    results[0].kind = WASMZ_VAL_I64;
    results[0].of.i64 = 0x7fedcba987654321LL;
    return 0;
}

static int host_sink(void *host_data, void *ctx, const wasmz_val_t *params,
                     size_t param_count, wasmz_val_t *results, size_t result_count)
{
    (void)ctx;
    (void)results;
    CHECK(host_data == &SINK_TAG, "sink: wrong host_data");
    CHECK(param_count == 1 && result_count == 0, "sink arity");
    CHECK(params[0].of.i32 == 1234, "sink param = %" PRId32, params[0].of.i32);
    sink_seen++;
    return 0;
}

static int host_boom(void *host_data, void *ctx, const wasmz_val_t *params,
                     size_t param_count, wasmz_val_t *results, size_t result_count)
{
    (void)host_data;
    (void)params;
    (void)param_count;
    (void)results;
    (void)result_count;
    wasmz_context_trap(ctx, "boom from host");
    return 1;
}

/* ── Test suites ────────────────────────────────────────────────────────── */

static void test_fib(void)
{
    printf("[1/5] Running recursive fib(20)...\n");
    wasmz_engine_t *engine = wasmz_engine_new();
    wasmz_store_t *store = wasmz_store_new(engine);
    wasmz_module_t *mod = NULL;
    wasmz_instance_t *inst = NULL;

    CHECK(engine && store, "fib: engine/store init");
    if (!check_ok(wasmz_module_new(engine, FIB_WASM, sizeof(FIB_WASM), &mod), "fib compile") &&
        !check_ok(wasmz_instance_new(store, mod, &inst), "fib instantiate")) {
        wasmz_val_t arg = wasmz_val_i32(20);
        wasmz_val_t res = wasmz_val_i32(-1);
        int64_t t0 = esp_timer_get_time();
        wasmz_error_t *err = wasmz_instance_call(inst, "fib", &arg, 1, &res, 1);
        int64_t t1 = esp_timer_get_time();
        if (!check_ok(err, "fib(20) call")) {
            CHECK(res.of.i32 == 6765, "fib(20) = %" PRId32 ", want 6765", res.of.i32);
            printf("      fib(20) = %" PRId32 " in %" PRId64 " us\n", res.of.i32, (t1 - t0));
        }
    }

    wasmz_instance_delete(inst);
    wasmz_module_delete(mod);
    wasmz_store_delete(store);
    wasmz_engine_delete(engine);
}

static void test_capi_and_host_imports(void)
{
    printf("[2/5] Running C API ABI, globals, host imports, and teardown order...\n");
    CHECK(sizeof(wasmz_val_t) == 24, "sizeof(wasmz_val_t) = %zu", sizeof(wasmz_val_t));
    CHECK(offsetof(wasmz_val_t, kind) == 0, "offsetof(kind) = %zu", offsetof(wasmz_val_t, kind));
    CHECK(offsetof(wasmz_val_t, of) == 8, "offsetof(of) = %zu", offsetof(wasmz_val_t, of));

    static const wasmz_val_kind_t path_open_params[9] = {
        WASMZ_VAL_I32, WASMZ_VAL_I32, WASMZ_VAL_I32, WASMZ_VAL_I32, WASMZ_VAL_I32,
        WASMZ_VAL_I64, WASMZ_VAL_I64, WASMZ_VAL_I32, WASMZ_VAL_I32,
    };
    static const wasmz_val_kind_t mix_params[4] = {
        WASMZ_VAL_I32, WASMZ_VAL_I64, WASMZ_VAL_F32, WASMZ_VAL_F64,
    };
    static const wasmz_val_kind_t one_i32[1] = { WASMZ_VAL_I32 };
    static const wasmz_val_kind_t one_i64[1] = { WASMZ_VAL_I64 };

    wasmz_engine_t *engine = wasmz_engine_new();
    wasmz_store_t *store = wasmz_store_new(engine);
    wasmz_module_t *mod = NULL;
    wasmz_instance_t *inst = NULL;
    wasmz_linker_t *linker = wasmz_linker_new();

    CHECK(linker != NULL, "linker alloc");
    check_ok(wasmz_linker_define_func(linker, "wasi_snapshot_preview1", "path_open",
                                      path_open_params, 9, one_i32, 1,
                                      host_path_open, (void *)&PATH_OPEN_TAG), "def path_open");
    check_ok(wasmz_linker_define_func(linker, "env", "mix",
                                      mix_params, 4, one_i64, 1,
                                      host_mix, (void *)&MIX_TAG), "def mix");
    check_ok(wasmz_linker_define_func(linker, "env", "sink",
                                      one_i32, 1, NULL, 0,
                                      host_sink, (void *)&SINK_TAG), "def sink");
    check_ok(wasmz_linker_define_func(linker, "env", "boom",
                                      NULL, 0, one_i32, 1,
                                      host_boom, NULL), "def boom");

    if (!check_ok(wasmz_module_new(engine, HOST_IMPORTS_WASM, sizeof(HOST_IMPORTS_WASM), &mod), "host mod") &&
        !check_ok(wasmz_instance_new_with_linker(store, mod, linker, &inst), "host inst")) {
        wasmz_val_t r = wasmz_val_i32(0);
        if (!check_ok(wasmz_instance_call(inst, "call_path_open", NULL, 0, &r, 1), "call_path_open")) {
            CHECK(r.of.i32 == 4242, "call_path_open = %" PRId32, r.of.i32);
        }
        r = wasmz_val_i64(0);
        if (!check_ok(wasmz_instance_call(inst, "call_mix", NULL, 0, &r, 1), "call_mix")) {
            CHECK(r.of.i64 == 0x7fedcba987654321LL, "call_mix mismatch");
        }
        sink_seen = 0;
        check_ok(wasmz_instance_call(inst, "call_sink", NULL, 0, NULL, 0), "call_sink");
        CHECK(sink_seen == 1, "sink_seen = %d", sink_seen);

        r = wasmz_val_f32(0.0f);
        if (!check_ok(wasmz_instance_call(inst, "get_f32", NULL, 0, &r, 1), "get_f32")) {
            CHECK(r.kind == WASMZ_VAL_F32 && r.of.f32 == 3.5f, "get_f32 mismatch");
        }

        r = wasmz_val_i32(0);
        wasmz_error_t *trap = wasmz_instance_call(inst, "call_boom", NULL, 0, &r, 1);
        CHECK(trap != NULL, "call_boom should trap");
        if (trap) {
            wasmz_error_delete(trap);
        }
    }

    wasmz_instance_delete(inst);
    wasmz_module_delete(mod);
    wasmz_linker_delete(linker);
    wasmz_store_delete(store);

    /* Counter global loop + store-deleted-before-instance refcount test */
    store = wasmz_store_new(engine);
    mod = NULL;
    inst = NULL;
    if (!check_ok(wasmz_module_new(engine, COUNTER_GLOBAL_WASM, sizeof(COUNTER_GLOBAL_WASM), &mod), "counter mod") &&
        !check_ok(wasmz_instance_new(store, mod, &inst), "counter inst")) {
        wasmz_val_t arg = wasmz_val_i32(1000);
        wasmz_val_t res = wasmz_val_i32(-1);
        if (!check_ok(wasmz_instance_call(inst, "run", &arg, 1, &res, 1), "counter run(1000)")) {
            CHECK(res.of.i32 == 0, "counter run(1000) = %" PRId32, res.of.i32);
        }
    }
    wasmz_store_delete(store);
    wasmz_module_delete(mod);
    wasmz_instance_delete(inst);
    wasmz_engine_delete(engine);
}

static void test_linear_memory_and_limit(void)
{
    printf("[3/5] Running linear memory R/W, grow, and mem_limit_bytes...\n");
    wasmz_engine_t *engine = wasmz_engine_new();
    wasmz_store_t *store = wasmz_store_new(engine);
    wasmz_module_t *mod = NULL;
    wasmz_instance_t *inst = NULL;

    if (!check_ok(wasmz_module_new(engine, MEM_GROW_WASM, sizeof(MEM_GROW_WASM), &mod), "mem compile") &&
        !check_ok(wasmz_instance_new(store, mod, &inst), "mem inst")) {
        CHECK(wasmz_instance_memory_size(inst) == 65536, "initial mem size = %zu",
              wasmz_instance_memory_size(inst));

        wasmz_val_t sargs[2] = { wasmz_val_i32(1024), wasmz_val_i32(0x12345678) };
        check_ok(wasmz_instance_call(inst, "store32", sargs, 2, NULL, 0), "store32");

        uint8_t *mem = wasmz_instance_memory(inst);
        CHECK(mem != NULL, "mem ptr null");
        if (mem) {
            uint32_t v = 0;
            memcpy(&v, mem + 1024, sizeof(v));
            CHECK(v == 0x12345678u, "host mem read = 0x%08" PRIx32, v);
        }

        wasmz_val_t garg = wasmz_val_i32(1);
        wasmz_val_t gres = wasmz_val_i32(-1);
        if (!check_ok(wasmz_instance_call(inst, "grow", &garg, 1, &gres, 1), "grow(1)")) {
            CHECK(gres.of.i32 == 1, "grow(1) returned %" PRId32, gres.of.i32);
        }
        CHECK(wasmz_instance_memory_size(inst) == 131072, "grown mem size = %zu",
              wasmz_instance_memory_size(inst));

        wasmz_val_t larg = wasmz_val_i32(1024);
        wasmz_val_t lres = wasmz_val_i32(0);
        if (!check_ok(wasmz_instance_call(inst, "load32", &larg, 1, &lres, 1), "load32 after grow")) {
            CHECK(lres.of.i32 == 0x12345678, "preserved val = 0x%08" PRIx32, (uint32_t)lres.of.i32);
        }
    }

    wasmz_instance_delete(inst);
    wasmz_module_delete(mod);
    wasmz_store_delete(store);
    wasmz_engine_delete(engine);

    /* Enforce 64 KiB budget limit */
    wasmz_engine_t *limited = wasmz_engine_new_with_limit(65536);
    store = wasmz_store_new(limited);
    mod = NULL;
    inst = NULL;
    if (!check_ok(wasmz_module_new(limited, MEM_GROW_WASM, sizeof(MEM_GROW_WASM), &mod), "limit compile") &&
        !check_ok(wasmz_instance_new(store, mod, &inst), "limit inst")) {
        wasmz_val_t garg = wasmz_val_i32(1);
        wasmz_val_t gres = wasmz_val_i32(0);
        if (!check_ok(wasmz_instance_call(inst, "grow", &garg, 1, &gres, 1), "limit grow")) {
            CHECK(gres.of.i32 == -1, "limited grow(1) = %" PRId32 ", want -1", gres.of.i32);
        }
        CHECK(wasmz_instance_memory_size(inst) == 65536, "limited mem size = %zu",
              wasmz_instance_memory_size(inst));
    }
    wasmz_instance_delete(inst);
    wasmz_module_delete(mod);
    wasmz_store_delete(store);
    wasmz_engine_delete(limited);
}

static void test_psram_large_memory(void)
{
    size_t psram_total = heap_caps_get_total_size(MALLOC_CAP_SPIRAM);
    if (psram_total < 2 * 1024 * 1024) {
        printf("[4/5] PSRAM not detected (%zu bytes); skipping 1 MiB PSRAM memory test.\n", psram_total);
        return;
    }
    printf("[4/5] Running 1 MiB PSRAM-backed linear memory test (total PSRAM = %zu bytes)...\n", psram_total);
    wasmz_engine_t *engine = wasmz_engine_new();
    wasmz_store_t *store = wasmz_store_new(engine);
    wasmz_module_t *mod = NULL;
    wasmz_instance_t *inst = NULL;

    if (!check_ok(wasmz_module_new(engine, MEM_GROW_WASM, sizeof(MEM_GROW_WASM), &mod), "psram compile") &&
        !check_ok(wasmz_instance_new(store, mod, &inst), "psram inst")) {
        wasmz_val_t garg = wasmz_val_i32(15); /* 1 + 15 = 16 pages = 1 MiB */
        wasmz_val_t gres = wasmz_val_i32(-1);
        if (!check_ok(wasmz_instance_call(inst, "grow", &garg, 1, &gres, 1), "psram grow(15)")) {
            CHECK(gres.of.i32 == 1, "psram grow returned %" PRId32, gres.of.i32);
        }
        CHECK(wasmz_instance_memory_size(inst) == 16 * 65536, "psram mem size = %zu",
              wasmz_instance_memory_size(inst));

        int32_t high_off = 15 * 65536 + 64;
        wasmz_val_t sargs[2] = { wasmz_val_i32(high_off), wasmz_val_i32((int32_t)0xCAFEBABE) };
        check_ok(wasmz_instance_call(inst, "store32", sargs, 2, NULL, 0), "psram store32");
        wasmz_val_t larg = wasmz_val_i32(high_off);
        wasmz_val_t lres = wasmz_val_i32(0);
        if (!check_ok(wasmz_instance_call(inst, "load32", &larg, 1, &lres, 1), "psram load32")) {
            CHECK((uint32_t)lres.of.i32 == 0xCAFEBABEu, "psram read = 0x%08" PRIx32, (uint32_t)lres.of.i32);
        }
    }

    wasmz_instance_delete(inst);
    wasmz_module_delete(mod);
    wasmz_store_delete(store);
    wasmz_engine_delete(engine);
}

static void test_trap_and_validation(void)
{
    printf("[5/5] Running div-by-zero trap and invalid module rejection...\n");
    wasmz_engine_t *engine = wasmz_engine_new();
    wasmz_store_t *store = wasmz_store_new(engine);
    wasmz_module_t *mod = NULL;
    wasmz_instance_t *inst = NULL;

    if (!check_ok(wasmz_module_new(engine, TRAP_DIV0_WASM, sizeof(TRAP_DIV0_WASM), &mod), "div compile") &&
        !check_ok(wasmz_instance_new(store, mod, &inst), "div inst")) {
        wasmz_val_t ok_args[2] = { wasmz_val_i32(42), wasmz_val_i32(6) };
        wasmz_val_t res = wasmz_val_i32(0);
        if (!check_ok(wasmz_instance_call(inst, "div", ok_args, 2, &res, 1), "div(42, 6)")) {
            CHECK(res.of.i32 == 7, "42 / 6 = %" PRId32, res.of.i32);
        }

        wasmz_val_t bad_args[2] = { wasmz_val_i32(10), wasmz_val_i32(0) };
        wasmz_error_t *trap = wasmz_instance_call(inst, "div", bad_args, 2, &res, 1);
        CHECK(trap != NULL, "div(10, 0) should trap");
        if (trap) {
            printf("      trap caught cleanly: %s\n", wasmz_error_message(trap));
            wasmz_error_delete(trap);
        }
    }
    wasmz_instance_delete(inst);
    wasmz_module_delete(mod);

    static const uint8_t BAD_WASM[] = { 0x00, 0x61, 0x73, 0x6d, 0x99, 0x00, 0x00, 0x00 };
    wasmz_module_t *bad_mod = NULL;
    wasmz_error_t *verr = wasmz_module_new(engine, BAD_WASM, sizeof(BAD_WASM), &bad_mod);
    CHECK(verr != NULL && bad_mod == NULL, "corrupt module must fail compilation");
    if (verr) {
        printf("      invalid module rejected: %s\n", wasmz_error_message(verr));
        wasmz_error_delete(verr);
    }

    wasmz_store_delete(store);
    wasmz_engine_delete(engine);
}

static void test_wasmkit_hw_demo(void)
{
    const uint8_t *wasm_bytes = _binary_hw_demo_wasm_start;
    size_t wasm_len = (size_t)(_binary_hw_demo_wasm_end - _binary_hw_demo_wasm_start);
    printf("[6/7] Running Zig->Wasm hardware demo (hw_demo.wasm = %zu bytes)...\n", wasm_len);

    wasmz_engine_t *engine = wasmz_engine_new();
    wasmz_store_t *store = wasmz_store_new(engine);
    wasmz_linker_t *linker = wasmz_linker_new();
    wasmz_module_t *mod = NULL;
    wasmz_instance_t *inst = NULL;

    wasmkit_ctx_t wk;
    wasmkit_policy_t pol = wasmkit_policy_default_esp32s3();
    wasmkit_ctx_init(&wk, &pol);

    CHECK(!check_ok(wasmkit_register_all(linker, &wk), "wasmkit_register_all"), "register_all");
    if (!check_ok(wasmz_module_new(engine, wasm_bytes, wasm_len, &mod), "hw_demo compile") &&
        !check_ok(wasmz_instance_new_with_linker(store, mod, linker, &inst), "hw_demo inst")) {
        wasmz_val_t res = wasmz_val_i32(-1);
        if (!check_ok(wasmz_instance_call(inst, "run_hw_demo", NULL, 0, &res, 1), "run_hw_demo")) {
            CHECK(res.of.i32 == 0, "run_hw_demo() returned %" PRId32, res.of.i32);
        }
    }

    wasmkit_ctx_cleanup(&wk);
    wasmz_instance_delete(inst);
    wasmz_module_delete(mod);
    wasmz_linker_delete(linker);
    wasmz_store_delete(store);
    wasmz_engine_delete(engine);
}

static void test_wasmkit_trap_cleanup(void)
{
    const uint8_t *wasm_bytes = _binary_hw_demo_wasm_start;
    size_t wasm_len = (size_t)(_binary_hw_demo_wasm_end - _binary_hw_demo_wasm_start);
    printf("[7/7] Running wasmkit trap + automatic resource reclaim...\n");

    wasmz_engine_t *engine = wasmz_engine_new();
    wasmz_store_t *store = wasmz_store_new(engine);
    wasmz_linker_t *linker = wasmz_linker_new();
    wasmz_module_t *mod = NULL;
    wasmz_instance_t *inst = NULL;

    wasmkit_ctx_t wk;
    wasmkit_policy_t pol = wasmkit_policy_default_esp32s3();
    wasmkit_ctx_init(&wk, &pol);

    check_ok(wasmkit_register_all(linker, &wk), "trap cleanup register_all");
    if (!check_ok(wasmz_module_new(engine, wasm_bytes, wasm_len, &mod), "trap cleanup compile") &&
        !check_ok(wasmz_instance_new_with_linker(store, mod, linker, &inst), "trap cleanup inst")) {
        wasmz_error_t *trap = wasmz_instance_call(inst, "leak_and_trap", NULL, 0, NULL, 0);
        CHECK(trap != NULL, "leak_and_trap should trap");
        if (trap) {
            printf("      trapped as expected: %s\n", wasmz_error_message(trap));
            wasmz_error_delete(trap);
        }
        CHECK(wk.pwm[0].in_use, "pwm handle should be active before cleanup");
        CHECK(wk.rgb[0].in_use, "rgb handle should be active before cleanup");
        CHECK(wk.nvs[0].in_use, "nvs handle should be active before cleanup");
        CHECK(wk.i2c_buses[0].in_use, "i2c bus should be active before cleanup");
        CHECK(wk.spi_buses[0].in_use, "spi bus should be active before cleanup");
        CHECK(wk.uarts[0].in_use, "uart handle should be active before cleanup");
        wasmkit_ctx_cleanup(&wk);
        CHECK(!wk.pwm[0].in_use, "pwm handle reclaimed by cleanup");
        CHECK(!wk.rgb[0].in_use, "rgb handle reclaimed by cleanup");
        CHECK(!wk.nvs[0].in_use, "nvs handle reclaimed by cleanup");
        CHECK(!wk.i2c_buses[0].in_use, "i2c bus reclaimed by cleanup");
        CHECK(!wk.spi_buses[0].in_use, "spi bus reclaimed by cleanup");
        CHECK(!wk.uarts[0].in_use, "uart handle reclaimed by cleanup");
    }

    wasmz_instance_delete(inst);
    wasmz_module_delete(mod);
    wasmz_linker_delete(linker);
    wasmz_store_delete(store);
    wasmz_engine_delete(engine);
}

static void test_wasmkit_lvgl_trap_cleanup(lv_display_t *disp)
{
    const uint8_t *wasm_bytes = _binary_lvgl_demo_wasm_start;
    size_t wasm_len = (size_t)(_binary_lvgl_demo_wasm_end - _binary_lvgl_demo_wasm_start);
    printf("[8/9] Running LVGL trap + automatic resource reclaim...\n");

    wasmz_engine_t *engine = wasmz_engine_new();
    wasmz_store_t *store = wasmz_store_new(engine);
    wasmz_linker_t *linker = wasmz_linker_new();
    wasmz_module_t *mod = NULL;
    wasmz_instance_t *inst = NULL;

    wasmkit_ctx_t wk;
    wasmkit_policy_t pol = wasmkit_policy_default_esp32s3();
    wasmkit_ctx_init(&wk, &pol);
    wasmkit_ctx_attach_lvgl(&wk, disp);

    check_ok(wasmkit_register_all(linker, &wk), "lvgl trap register_all");
    if (!check_ok(wasmz_module_new(engine, wasm_bytes, wasm_len, &mod), "lvgl trap compile") &&
        !check_ok(wasmz_instance_new_with_linker(store, mod, linker, &inst), "lvgl trap inst")) {
        wasmz_error_t *trap = wasmz_instance_call(inst, "leak_lvgl_and_trap", NULL, 0, NULL, 0);
        CHECK(trap != NULL, "leak_lvgl_and_trap should trap");
        if (trap) {
            printf("      LVGL trapped cleanly: %s\n", wasmz_error_message(trap));
            wasmz_error_delete(trap);
        }
        CHECK(wk.lvgl.styles[0].in_use, "lvgl style should be active before cleanup");
        CHECK(wk.lvgl.objs[0].in_use, "lvgl obj should be active before cleanup");
        CHECK(wk.lvgl.timers[0].in_use, "lvgl timer should be active before cleanup");
        wasmkit_ctx_cleanup(&wk);
        CHECK(!wk.lvgl.styles[0].in_use, "lvgl style reclaimed by cleanup");
        CHECK(!wk.lvgl.objs[0].in_use, "lvgl obj reclaimed by cleanup");
        CHECK(!wk.lvgl.timers[0].in_use, "lvgl timer reclaimed by cleanup");
    }

    wasmz_instance_delete(inst);
    wasmz_module_delete(mod);
    wasmz_linker_delete(linker);
    wasmz_store_delete(store);
    wasmz_engine_delete(engine);
}

static lv_display_t *s_boot_disp = NULL;

static void run_verification_suite(void)
{
    lv_display_t *disp = s_boot_disp;
    failures = 0;

    test_fib();
    test_capi_and_host_imports();
    test_linear_memory_and_limit();
    test_psram_large_memory();
    test_trap_and_validation();
    test_wasmkit_hw_demo();
    test_wasmkit_trap_cleanup();
    test_wasmkit_lvgl_trap_cleanup(disp);

    /* [9/10] Launch live Rust LVGL Reactor system monitor (sysmon_rust.wasm) */
    const uint8_t *lv_bytes = _binary_sysmon_rust_wasm_start;
    size_t lv_len = (size_t)(_binary_sysmon_rust_wasm_end - _binary_sysmon_rust_wasm_start);
    printf("[9/10] Running Rust LVGL Resource Monitor (sysmon_rust.wasm = %zu bytes)...\n", lv_len);

    wasmz_engine_t *engine = wasmz_engine_new();
    wasmz_store_t *store = wasmz_store_new(engine);
    wasmz_linker_t *linker = wasmz_linker_new();
    wasmz_module_t *mod = NULL;
    wasmz_instance_t *inst = NULL;

    wasmkit_ctx_t wk;
    wasmkit_policy_t pol = wasmkit_policy_default_esp32s3();
    wasmkit_ctx_init(&wk, &pol);
    wasmkit_ctx_attach_lvgl(&wk, disp);
    CHECK(!check_ok(wasmkit_register_all(linker, &wk), "lvgl reactor register_all"), "lvgl reactor register_all");

    if (!check_ok(wasmz_module_new(engine, lv_bytes, lv_len, &mod), "lvgl compile") &&
        !check_ok(wasmz_instance_new_with_linker(store, mod, linker, &inst), "lvgl inst")) {
        wasmz_val_t init_res = wasmz_val_i32(-1);
        if (!check_ok(wasmz_instance_call(inst, "on_init", NULL, 0, &init_res, 1), "lvgl on_init")) {
            CHECK(init_res.of.i32 == 0, "lvgl on_init() returned %" PRId32, init_res.of.i32);
        }
        if (init_res.of.i32 == 0) {
            int32_t total_events = 0;
            int64_t t_end = esp_timer_get_time() + 1600000LL;
            while (esp_timer_get_time() < t_end && total_events < 2) {
                int32_t n = 0;
                if (check_ok(wasmkit_lvgl_pump_reactor(inst, &wk.lvgl, 50, &n), "lvgl pump")) {
                    break;
                }
                total_events += n;
            }
            printf("      [lvgl-reactor] dispatched %" PRId32 " events\n", total_events);
            CHECK(total_events >= 2, "expected >=2 reactor timer events, got %" PRId32, total_events);
        }
    }

    wasmkit_ctx_cleanup(&wk);
    wasmz_instance_delete(inst);
    wasmz_module_delete(mod);
    wasmz_linker_delete(linker);
    wasmz_store_delete(store);
    wasmz_engine_delete(engine);

    printf("[10/10] Running SPIFFS /wasm store + hot-swap supervisor test...\n");
    CHECK(wasm_supervisor_test_spiffs_hotswap(disp), "SPIFFS hot-swap test should pass");

    printf("[11/11] Checking esp_http host registration + policy gating...\n");
    {
        wasmz_linker_t *hl = wasmz_linker_new();
        wasmkit_ctx_t hctx;
        wasmkit_policy_t hpol = wasmkit_policy_default_esp32s3();
        CHECK(hpol.allow_http == true, "allow_http default true");
        wasmkit_ctx_init(&hctx, &hpol);
        CHECK(!check_ok(wasmkit_register_all(hl, &hctx), "register_all with esp_http"), "register_all with esp_http");
        wasmkit_ctx_cleanup(&hctx);
        wasmz_linker_delete(hl);
    }

    printf("Heap after : internal_free=%zu (min=%zu), spiram_free=%zu (min=%zu)\n",
           heap_caps_get_free_size(MALLOC_CAP_INTERNAL),
           heap_caps_get_minimum_free_size(MALLOC_CAP_INTERNAL),
           heap_caps_get_free_size(MALLOC_CAP_SPIRAM),
           heap_caps_get_minimum_free_size(MALLOC_CAP_SPIRAM));
    printf("Main task stack high-water mark: %lu bytes free\n",
           (unsigned long)uxTaskGetStackHighWaterMark(NULL));

    if (failures == 0) {
        printf("=== WASMZ ESP32-S3 ALL TESTS PASSED ===\n");
    } else {
        printf("=== WASMZ ESP32-S3 TESTS FAILED (%d) ===\n", failures);
    }
    fflush(stdout);
}

void app_main(void)
{
    esp_chip_info_t chip_info;
    esp_chip_info(&chip_info);
    uint32_t flash_size = 0;
    esp_flash_get_size(NULL, &flash_size);

    printf("\n=== esp32-wasm-runtime (wasmz ESP32-S3) ===\n");
    printf("Chip: %s, cores=%d, rev=%d, flash=%" PRIu32 "MB\n",
           CONFIG_IDF_TARGET, chip_info.cores, chip_info.revision,
           flash_size / (1024 * 1024));
    printf("Heap before: internal_free=%zu, spiram_total=%zu, spiram_free=%zu\n",
           heap_caps_get_free_size(MALLOC_CAP_INTERNAL),
           heap_caps_get_total_size(MALLOC_CAP_SPIRAM),
           heap_caps_get_free_size(MALLOC_CAP_SPIRAM));

    /* Start host-native LVGL 9 + esp_lcd ST7789 DMA driver once at boot */
    wasmkit_lvgl_esp32_cfg_t lcd_cfg = {
        .spi_host = SPI2_HOST,
        .sclk_pin = 12,
        .mosi_pin = 11,
        .cs_pin = 10,
        .dc_pin = 16,
        .res_pin = 17,
        .bl_pin = -1,
        .clock_hz = 20000000,
        .width = 240,
        .height = 240,
    };
    s_boot_disp = wasmkit_lvgl_esp32s3_start(&lcd_cfg);
    CHECK(s_boot_disp != NULL, "wasmkit_lvgl_esp32s3_start should succeed");

    CHECK(wasmkit_net_storage_init(), "SPIFFS /wasm storage init should succeed");

    if (wasmkit_is_qemu()) {
        run_verification_suite();
        return;
    }

    /* Real hardware: enter persistent Wasm Supervisor + Wi-Fi LAN OTA runtime */
    wasm_supervisor_run(s_boot_disp, run_verification_suite);
}
