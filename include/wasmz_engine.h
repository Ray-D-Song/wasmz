/**
 * wasmz C API
 *
 * A minimal C API for embedding the wasmz WebAssembly interpreter.
 *
 * Lifecycle
 * ---------
 *   wasmz_engine_t  *engine   = wasmz_engine_new();
 *   wasmz_store_t   *store    = wasmz_store_new(engine);
 *   wasmz_module_t  *module   = wasmz_module_new(engine, bytes, len);
 *   wasmz_instance_t *inst    = wasmz_instance_new(store, module);
 *
 *   // Command model (_start):
 *   wasmz_instance_call_start(inst);
 *
 *   // Reactor model (_initialize + arbitrary calls):
 *   wasmz_instance_initialize(inst);
 *   wasmz_val_t args[2] = { wasmz_val_i32(3), wasmz_val_i32(4) };
 *   wasmz_val_t result;
 *   wasmz_instance_call(inst, "add", args, 2, &result, 1);
 *
 *   wasmz_instance_delete(inst);
 *   wasmz_module_delete(module);
 *   wasmz_store_delete(store);
 *   wasmz_engine_delete(engine);
 *
 * Error handling
 * --------------
 * Most functions that can fail return a `wasmz_error_t *`.
 * A NULL return value means success.
 * A non-NULL return value is a heap-allocated error that must be freed
 * with `wasmz_error_delete`.
 *
 * Thread safety
 * -------------
 * Engine, Store, Module, and Instance are NOT thread-safe.
 * Use separate engine/store/instance per thread.
 */

#ifndef WASMZ_ENGINE_H
#define WASMZ_ENGINE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifndef WASMZ_ENGINE_API
#if defined(_WIN32) && defined(WASMZ_SHARED)
#define WASMZ_ENGINE_API __declspec(dllimport)
#else
#define WASMZ_ENGINE_API
#endif
#endif
#ifdef __cplusplus
extern "C" {
#endif

/* ── Opaque handle types ─────────────────────────────────────────────────── */

typedef struct wasmz_engine   wasmz_engine_t;
typedef struct wasmz_store    wasmz_store_t;
typedef struct wasmz_module   wasmz_module_t;
typedef struct wasmz_instance wasmz_instance_t;
typedef struct wasmz_memory   wasmz_memory_t;
typedef struct wasmz_table    wasmz_table_t;
typedef struct wasmz_global   wasmz_global_t;
typedef struct wasmz_table_host_func wasmz_table_host_func_t;

/* ── Error type ──────────────────────────────────────────────────────────── */

typedef enum {
    WASMZ_ERR_UNKNOWN   = 0,
    WASMZ_ERR_COMPILE   = 1,
    WASMZ_ERR_LINK      = 2,
    WASMZ_ERR_RUNTIME   = 3,
    WASMZ_ERR_HOST_TRAP = 4,
} wasmz_error_kind_t;

/**
 * An opaque error object.  NULL means no error (success).
 * Non-NULL must be freed with wasmz_error_delete().
 */
typedef struct wasmz_error wasmz_error_t;

/** Free an error object returned by a wasmz function. */
WASMZ_ENGINE_API void wasmz_error_delete(wasmz_error_t *error);

/**
 * Get the error message as a NUL-terminated UTF-8 string.
 * The returned pointer is valid until wasmz_error_delete() is called.
 * Returns "(null)" if error is NULL.
 */
WASMZ_ENGINE_API const char *wasmz_error_message(const wasmz_error_t *error);

/** Get the coarse category of an error returned by wasmz. */
WASMZ_ENGINE_API wasmz_error_kind_t wasmz_error_kind(const wasmz_error_t *error);

/* ── Value types ─────────────────────────────────────────────────────────── */

typedef enum {
    WASMZ_VAL_I32 = 0,
    WASMZ_VAL_I64 = 1,
    WASMZ_VAL_F32 = 2,
    WASMZ_VAL_F64 = 3,
    WASMZ_VAL_V128 = 4,
    WASMZ_VAL_REF_NULL = 5,
    WASMZ_VAL_REF_FUNC = 6,
    WASMZ_VAL_EXTERN_REF = 7,
} wasmz_val_kind_t;

/**
 * A WebAssembly value.  Supports i32/i64/f32/f64, V128, and reference types.
 */
typedef struct {
    wasmz_val_kind_t kind;
    uint8_t _pad[4];
    union {
        int32_t  i32;
        int64_t  i64;
        float    f32;
        double   f64;
        uint8_t v128[16];
        uint32_t func_ref;
        void *extern_ref;
    } of;
} wasmz_val_t;

/** Convenience constructors */
static inline wasmz_val_t wasmz_val_i32(int32_t v) {
    wasmz_val_t val;
    val.kind = WASMZ_VAL_I32;
    val.of.i32 = v;
    return val;
}
static inline wasmz_val_t wasmz_val_i64(int64_t v) {
    wasmz_val_t val;
    val.kind = WASMZ_VAL_I64;
    val.of.i64 = v;
    return val;
}
static inline wasmz_val_t wasmz_val_f32(float v) {
    wasmz_val_t val;
    val.kind = WASMZ_VAL_F32;
    val.of.f32 = v;
    return val;
}
static inline wasmz_val_t wasmz_val_f64(double v) {
    wasmz_val_t val;
    val.kind = WASMZ_VAL_F64;
    val.of.f64 = v;
    return val;
}

/* ── Engine ──────────────────────────────────────────────────────────────── */

/**
 * Create a new engine with default configuration.
 * Returns NULL on allocation failure.
 */
WASMZ_ENGINE_API wasmz_engine_t *wasmz_engine_new(void);

/**
 * Create a new engine with a memory limit (in bytes).
 * Pass 0 for mem_limit_bytes to use no limit.
 */
WASMZ_ENGINE_API wasmz_engine_t *wasmz_engine_new_with_limit(uint64_t mem_limit_bytes);

/** Destroy an engine. The engine must not be in use by any live store. */
WASMZ_ENGINE_API void wasmz_engine_delete(wasmz_engine_t *engine);

/* ── Store ───────────────────────────────────────────────────────────────── */

/**
 * Create a new store associated with the given engine.
 * Returns NULL on allocation failure.
 */
WASMZ_ENGINE_API wasmz_store_t *wasmz_store_new(wasmz_engine_t *engine);

/**
 * Destroy a store.
 *
 * The store is reference counted: instances created from it keep it alive, so
 * `wasmz_store_delete` may be called in any order relative to
 * `wasmz_instance_delete`.  The underlying resources are released once the
 * handle and every instance derived from it have been destroyed.
 */
WASMZ_ENGINE_API void wasmz_store_delete(wasmz_store_t *store);

/* ── Module ──────────────────────────────────────────────────────────────── */

/**
 * Compile a WebAssembly module from raw bytes.
 *
 * @param engine   The engine to use for compilation.
 * @param bytes    Pointer to the raw .wasm binary data.
 * @param len      Length of the binary data in bytes.
 * @param out_module  Set to the compiled module on success (must be freed with
 *                    wasmz_module_delete when no longer needed).
 * @return NULL on success, non-NULL error on failure.
 */
WASMZ_ENGINE_API wasmz_error_t *wasmz_module_new(
    wasmz_engine_t  *engine,
    const uint8_t   *bytes,
    size_t           len,
    wasmz_module_t **out_module
);

/** Validate raw WebAssembly module bytes against default engine config. */
WASMZ_ENGINE_API wasmz_error_t *wasmz_validate(const uint8_t *bytes, size_t len);

/** Validate raw WebAssembly module bytes using an existing engine. */
WASMZ_ENGINE_API wasmz_error_t *wasmz_validate_with_engine(wasmz_engine_t *engine, const uint8_t *bytes, size_t len);

/** Destroy a module.  Safe to call after all instances using it are destroyed. */
WASMZ_ENGINE_API void wasmz_module_delete(wasmz_module_t *module);

/* ── Instance ────────────────────────────────────────────────────────────── */

/**
 * Instantiate a module.
 *
 * This does NOT call `_start` or `_initialize` — call wasmz_instance_call_start()
 * or wasmz_instance_initialize() explicitly after instantiation.
 *
 * @param store       The store to create the instance in.
 * @param module      The compiled module.
 * @param out_instance  Set to the created instance on success.
 * @return NULL on success, non-NULL error on failure.
 */
WASMZ_ENGINE_API wasmz_error_t *wasmz_instance_new(
    wasmz_store_t    *store,
    wasmz_module_t   *module,
    wasmz_instance_t **out_instance
);

/** Destroy an instance and free its resources. */
WASMZ_ENGINE_API void wasmz_instance_delete(wasmz_instance_t *instance);

/**
 * Call the module's `_start` function (command model).
 *
 * @return NULL on success (including if `_start` is not exported),
 *         non-NULL on trap or error.
 */
WASMZ_ENGINE_API wasmz_error_t *wasmz_instance_call_start(wasmz_instance_t *instance);

/**
 * Call the module's `_initialize` function (reactor model).
 *
 * @return NULL on success (including if `_initialize` is not exported),
 *         non-NULL on trap or error.
 */
WASMZ_ENGINE_API wasmz_error_t *wasmz_instance_initialize(wasmz_instance_t *instance);

/**
 * Call an exported function by name.
 *
 * @param instance     The instance to call into.
 * @param func_name    NUL-terminated name of the exported function.
 * @param args         Array of input arguments (may be NULL if args_len == 0).
 * @param args_len     Number of arguments.
 * @param results      Array to receive return values (may be NULL if results_len == 0).
 *                     Each slot's `kind` must be set by the caller to the
 *                     expected result type; the value is written back in place.
 * @param results_len  Expected number of return values (must match the function
 *                     signature; 0, 1, or N multi-value results are supported).
 * @return NULL on success, non-NULL on trap, export-not-found, or error.
 */
WASMZ_ENGINE_API wasmz_error_t *wasmz_instance_call(
    wasmz_instance_t *instance,
    const char       *func_name,
    const wasmz_val_t *args,
    size_t             args_len,
    wasmz_val_t       *results,
    size_t             results_len
);

/** Execute ONLY the module's start section function (without `_start`). */
WASMZ_ENGINE_API wasmz_error_t *wasmz_instance_run_start(wasmz_instance_t *instance);

/** Call a function on an instance by its Wasm function index space slot. */
WASMZ_ENGINE_API wasmz_error_t *wasmz_instance_call_index(
    wasmz_instance_t  *instance,
    uint32_t           func_index,
    const wasmz_val_t *args,
    size_t             args_len,
    wasmz_val_t       *results,
    size_t             results_len
);

/** Unique non-zero runtime instance identifier. */
WASMZ_ENGINE_API uint64_t wasmz_instance_id(const wasmz_instance_t *instance);

/** Query exported function index and arity. Returns 0 on success, -1 if not an exported function. */
WASMZ_ENGINE_API int wasmz_instance_export_func_info(
    const wasmz_instance_t *instance,
    const char             *func_name,
    uint32_t               *out_func_index,
    size_t                 *out_param_count,
    size_t                 *out_result_count
);

/** Query signature kinds of any function by index in the instance's function index space. */
WASMZ_ENGINE_API int wasmz_instance_func_sig(
    const wasmz_instance_t *instance,
    uint32_t                func_index,
    wasmz_val_kind_t       *out_params,
    size_t                  param_cap,
    size_t                 *out_param_count,
    wasmz_val_kind_t       *out_results,
    size_t                  result_cap,
    size_t                 *out_result_count
);

/**
 * Returns 1 if the module exports `_start` (command model), 0 otherwise.
 */
WASMZ_ENGINE_API int wasmz_instance_is_command(const wasmz_instance_t *instance);

/**
 * Returns 1 if the module does NOT export `_start` (reactor / library model), 0 otherwise.
 */
WASMZ_ENGINE_API int wasmz_instance_is_reactor(const wasmz_instance_t *instance);

/* ── Memory ─────────────────────────────────────────────────────────────────── */

/**
 * Get the linear memory data pointer.
 *
 * Returns NULL if the instance has no linear memory.
 * The returned pointer is valid for the lifetime of the instance.
 */
WASMZ_ENGINE_API uint8_t *wasmz_instance_memory(wasmz_instance_t *instance);

/**
 * Get the size of the linear memory in bytes.
 * Returns 0 if the instance has no linear memory.
 */
WASMZ_ENGINE_API size_t wasmz_instance_memory_size(const wasmz_instance_t *instance);

/**
 * Grow the linear memory by the specified number of pages.
 *
 * @param instance  The instance to grow.
 * @param pages    Number of 64 KiB pages to add.
 * @return 0 on success, non-zero error code on failure (invalid page count or OOM).
 */
WASMZ_ENGINE_API int32_t wasmz_instance_memory_grow(wasmz_instance_t *instance, uint64_t pages);

/**
 * Returns 1 when the instance uses memory64 linear-memory addresses, else 0.
 */
WASMZ_ENGINE_API int32_t wasmz_instance_memory64(const wasmz_instance_t *instance);

/* ── Linker (host function registration) ─────────────────────────────────────── */

/**
 * A host function callback.
 *
 * @param host_data   Opaque user data provided to wasmz_linker_define.
 * @param ctx        Host context (use wasmz_context_* functions to access memory/globals).
 * @param params     Input parameters (array of length param_count).
 * @param results   Output results (array of length result_count).
 * @return 0 on success, non-zero to indicate a trap.
 */
typedef int (*wasmz_func_t)(
    void *host_data,
    void *ctx,
    const wasmz_val_t *params,
    size_t param_count,
    wasmz_val_t *results,
    size_t result_count
);

typedef struct wasmz_linker wasmz_linker_t;

/**
 * Create a new linker (empty, with no functions defined).
 */
WASMZ_ENGINE_API wasmz_linker_t *wasmz_linker_new(void);

/**
 * Destroy a linker and free its resources.
 */
WASMZ_ENGINE_API void wasmz_linker_delete(wasmz_linker_t *linker);

/**
 * Define a host function.
 *
 * @param linker       The linker to add the function to.
 * @param module_name Module name (e.g., "env", "wasi_snapshot_preview1").
 * @param func_name  Function name (e.g., "my_host_func").
 * @param param_kinds Array of value kinds for parameters (e.g., {WASMZ_VAL_I32, WASMZ_VAL_I64}).
 * @param param_count  Number of parameters.
 * @param result_kinds Array of value kinds for results.
 * @param result_count Number of results.
 * @param func       The host function callback.
 * @param host_data  Opaque user data passed to the callback.
 * @return NULL on success, non-NULL error on failure.
 */
WASMZ_ENGINE_API wasmz_error_t *wasmz_linker_define_func(
    wasmz_linker_t *linker,
    const char *module_name,
    const char *func_name,
    const wasmz_val_kind_t *param_kinds,
    size_t param_count,
    const wasmz_val_kind_t *result_kinds,
    size_t result_count,
    wasmz_func_t func,
    void *host_data
);

/**
 * Define a global import.
 *
 * @param linker       The linker to add the global to.
 * @param module_name Module name.
 * @param global_name Global name.
 * @param value      Initial value for the global.
 */
WASMZ_ENGINE_API wasmz_error_t *wasmz_linker_define_global(
    wasmz_linker_t *linker,
    const char *module_name,
    const char *global_name,
    wasmz_val_t value
);

/**
 * Instantiate a module with host imports from a linker.
 *
 * @param store       The store to create the instance in.
 * @param module     The compiled module.
 * @param linker     The linker providing host imports (may be NULL for no imports).
 * @param out_instance Set to the created instance on success.
 * @return NULL on success, non-NULL error on failure.
 */
WASMZ_ENGINE_API wasmz_error_t *wasmz_instance_new_with_linker(
    wasmz_store_t *store,
    wasmz_module_t *module,
    wasmz_linker_t *linker,
    wasmz_instance_t **out_instance
);

/* ── Host Context (for host functions) ─────────────────────────────────── */

/**
 * Get the linear memory from a host context.
 * Returns NULL if the instance has no linear memory.
 */
WASMZ_ENGINE_API uint8_t *wasmz_context_memory(void *ctx);

/**
 * Get the size of the linear memory in bytes.
 * Returns 0 if the instance has no linear memory.
 */
WASMZ_ENGINE_API size_t wasmz_context_memory_size(void *ctx);

/**
 * Read bytes from linear memory.
 *
 * @param ctx   Host context.
 * @param addr  Memory address.
 * @param len   Number of bytes to read.
 * @param out  Output buffer (must be at least len bytes).
 * @return 0 on success, non-zero on out-of-bounds.
 */
WASMZ_ENGINE_API int wasmz_context_read_memory(void *ctx, uint32_t addr, size_t len, uint8_t *out);

/**
 * Write bytes to linear memory.
 *
 * @param ctx   Host context.
 * @param addr  Memory address.
 * @param data Data to write.
 * @param len   Number of bytes to write.
 * @return 0 on success, non-zero on out-of-bounds.
 */
WASMZ_ENGINE_API int wasmz_context_write_memory(void *ctx, uint32_t addr, const uint8_t *data, size_t len);

/**
 * Read bytes from linear memory using a 64-bit guest address (memory64 modules).
 */
WASMZ_ENGINE_API int wasmz_context_read_memory64(void *ctx, uint64_t addr, size_t len, uint8_t *out);

/**
 * Write bytes to linear memory using a 64-bit guest address (memory64 modules).
 */
WASMZ_ENGINE_API int wasmz_context_write_memory64(void *ctx, uint64_t addr, const uint8_t *data, size_t len);

/**
 * Read a typed value from memory.
 *
 * @param ctx   Host context.
 * @param addr  Memory address.
 * @param out  Output value (must be large enough for the type).
 */
WASMZ_ENGINE_API int wasmz_context_read_value(void *ctx, uint32_t addr, void *out, size_t size);

/**
 * Write a typed value to memory.
 *
 * @param ctx   Host context.
 * @param addr  Memory address.
 * @param value Value to write.
 * @param size  Size of the value in bytes.
 */
WASMZ_ENGINE_API int wasmz_context_write_value(void *ctx, uint32_t addr, const void *value, size_t size);

/**
 * Raise a trap from a host function.
 *
 * @param ctx   Host context.
 * @param msg  Trap message (NUL-terminated).
 */
WASMZ_ENGINE_API void wasmz_context_trap(void *ctx, const char *msg);

/* ── Module introspection ─────────────────────────────────────────────── */

/**
 * Check if a module has a memory section.
 * Returns 1 if the module has memory, 0 otherwise.
 */
WASMZ_ENGINE_API int wasmz_module_has_memory(const wasmz_module_t *module);

/**
 * Get the module's memory minimum pages.
 * Returns 0 if the module has no memory.
 */
WASMZ_ENGINE_API uint32_t wasmz_module_memory_min(const wasmz_module_t *module);

/**
 * Get the module's memory minimum pages (full u64 range).
 */
WASMZ_ENGINE_API uint64_t wasmz_module_memory_min64(const wasmz_module_t *module);

/**
 * Get the module's memory maximum pages.
 * Returns 0xFFFFFFFF (UINT32_MAX) if unlimited.
 */
WASMZ_ENGINE_API uint32_t wasmz_module_memory_max(const wasmz_module_t *module);

/**
 * Get the module's memory maximum pages (full u64 range).
 * Returns UINT64_MAX if unlimited.
 */
WASMZ_ENGINE_API uint64_t wasmz_module_memory_max64(const wasmz_module_t *module);

/**
 * Get the number of exported functions.
 */
WASMZ_ENGINE_API size_t wasmz_module_export_count(const wasmz_module_t *module);

/**
 * Get an exported function's name.
 *
 * @param module   The module.
 * @param index   Index (0 to export_count-1).
 * @return NUL-terminated name, or NULL if index out of bounds.
 *         The returned pointer is valid for the lifetime of the module.
 */
WASMZ_ENGINE_API const char *wasmz_module_export_name(const wasmz_module_t *module, size_t index);

/* ── Store user data ────────────────────────────────────────────────── */

/**
 * Set user data on a store.
 */
WASMZ_ENGINE_API void wasmz_store_set_user_data(wasmz_store_t *store, void *user_data);

/**
 * Get user data from a store.
 */
WASMZ_ENGINE_API void *wasmz_store_get_user_data(wasmz_store_t *store);

/* ── VM statistics ─────────────────────────────────────────────────────── */

/**
 * Get VM memory statistics for an instance.
 */
typedef struct {
    size_t val_stack_bytes;
    size_t val_stack_slots;
    size_t call_stack_bytes;
    size_t call_stack_frames;
    size_t vm_alloc_count;
} wasmz_vm_stats_t;

WASMZ_ENGINE_API void wasmz_instance_vm_stats(const wasmz_instance_t *instance, wasmz_vm_stats_t *out_stats);

/* ── Shared Memory / Table / Global handles ─────────────────────────────── */

WASMZ_ENGINE_API wasmz_error_t *wasmz_memory_new(
    uint64_t         initial,
    uint64_t         max_pages,
    int              has_max,
    int              is_shared,
    int              is_64,
    wasmz_memory_t **out_mem
);
WASMZ_ENGINE_API wasmz_memory_t *wasmz_memory_clone(const wasmz_memory_t *mem);
WASMZ_ENGINE_API void wasmz_memory_delete(wasmz_memory_t *mem);
WASMZ_ENGINE_API wasmz_memory_t *wasmz_instance_export_memory(const wasmz_instance_t *instance, const char *name);
WASMZ_ENGINE_API uint8_t *wasmz_memory_data(wasmz_memory_t *mem);
WASMZ_ENGINE_API size_t wasmz_memory_data_len(const wasmz_memory_t *mem);
WASMZ_ENGINE_API uint64_t wasmz_memory_pages(const wasmz_memory_t *mem);
WASMZ_ENGINE_API uint64_t wasmz_memory_min(const wasmz_memory_t *mem);
WASMZ_ENGINE_API uint64_t wasmz_memory_max(const wasmz_memory_t *mem, int *out_has_max);
WASMZ_ENGINE_API int wasmz_memory_is_shared(const wasmz_memory_t *mem);
WASMZ_ENGINE_API int wasmz_memory_is_64(const wasmz_memory_t *mem);
WASMZ_ENGINE_API uint64_t wasmz_memory_grow_seq(const wasmz_memory_t *mem);
WASMZ_ENGINE_API uint64_t wasmz_memory_identity(const wasmz_memory_t *mem);
WASMZ_ENGINE_API int wasmz_memory_grow(wasmz_memory_t *mem, uint64_t delta, uint64_t *out_prev_pages);
WASMZ_ENGINE_API wasmz_error_t *wasmz_linker_define_memory(
    wasmz_linker_t *linker,
    const char     *module_name,
    const char     *field_name,
    wasmz_memory_t *mem
);

WASMZ_ENGINE_API wasmz_error_t *wasmz_global_new(
    wasmz_val_kind_t  kind,
    int               is_mutable,
    wasmz_val_t       initial,
    wasmz_global_t  **out_global
);
WASMZ_ENGINE_API wasmz_global_t *wasmz_global_clone(const wasmz_global_t *global);
WASMZ_ENGINE_API void wasmz_global_delete(wasmz_global_t *global);
WASMZ_ENGINE_API wasmz_global_t *wasmz_instance_export_global(const wasmz_instance_t *instance, const char *name);
WASMZ_ENGINE_API wasmz_val_kind_t wasmz_global_kind(const wasmz_global_t *global);
WASMZ_ENGINE_API int wasmz_global_is_mutable(const wasmz_global_t *global);
WASMZ_ENGINE_API wasmz_val_t wasmz_global_get(const wasmz_global_t *global);
WASMZ_ENGINE_API uint64_t wasmz_global_identity(const wasmz_global_t *global);
WASMZ_ENGINE_API wasmz_error_t *wasmz_global_set(wasmz_global_t *global, wasmz_val_t value);
WASMZ_ENGINE_API wasmz_error_t *wasmz_linker_define_global_handle(
    wasmz_linker_t *linker,
    const char     *module_name,
    const char     *global_name,
    wasmz_global_t *global
);

WASMZ_ENGINE_API wasmz_error_t *wasmz_table_new(
    wasmz_val_kind_t  elem_kind,
    uint32_t          initial,
    uint32_t          max_len,
    int               has_max,
    uint64_t          init_raw,
    const wasmz_instance_t *init_func_owner,
    uint32_t          init_func_idx,
    wasmz_table_t   **out_table
);
WASMZ_ENGINE_API wasmz_table_t *wasmz_table_clone(const wasmz_table_t *table);
WASMZ_ENGINE_API void wasmz_table_delete(wasmz_table_t *table);
WASMZ_ENGINE_API wasmz_table_t *wasmz_instance_export_table(const wasmz_instance_t *instance, const char *name);
WASMZ_ENGINE_API uint32_t wasmz_table_len(const wasmz_table_t *table);
WASMZ_ENGINE_API uint32_t wasmz_table_max(const wasmz_table_t *table, int *out_has_max);
WASMZ_ENGINE_API wasmz_val_kind_t wasmz_table_elem_kind(const wasmz_table_t *table);
WASMZ_ENGINE_API uint64_t wasmz_table_identity(const wasmz_table_t *table);
WASMZ_ENGINE_API int wasmz_table_get_entry(
    const wasmz_table_t *table,
    uint32_t             index,
    int                 *out_is_null,
    uint64_t            *out_owner_id,
    uint32_t            *out_func_idx,
    uint64_t            *out_raw
);
WASMZ_ENGINE_API int wasmz_table_set_null(wasmz_table_t *table, uint32_t index);
WASMZ_ENGINE_API int wasmz_table_set_externref(wasmz_table_t *table, uint32_t index, uint64_t raw_ref);
WASMZ_ENGINE_API int wasmz_table_set_instance_func(
    wasmz_table_t          *table,
    uint32_t                index,
    const wasmz_instance_t *owner_inst,
    uint32_t                func_idx
);
WASMZ_ENGINE_API int wasmz_table_grow(wasmz_table_t *table, uint32_t delta, uint64_t init_raw, uint32_t *out_prev_len);
WASMZ_ENGINE_API int wasmz_table_grow_instance_func(
    wasmz_table_t          *table,
    uint32_t                delta,
    const wasmz_instance_t *owner_inst,
    uint32_t                func_idx,
    uint32_t               *out_prev_len
);
WASMZ_ENGINE_API wasmz_error_t *wasmz_table_host_func_new(
    const wasmz_val_kind_t    *param_kinds,
    size_t                     param_count,
    const wasmz_val_kind_t    *result_kinds,
    size_t                     result_count,
    wasmz_func_t               func,
    void                      *host_data,
    uint64_t                   tag,
    wasmz_table_host_func_t  **out_func
);
WASMZ_ENGINE_API void wasmz_table_host_func_delete(wasmz_table_host_func_t *func);
WASMZ_ENGINE_API int wasmz_table_set_host_func(wasmz_table_t *table, uint32_t index, const wasmz_table_host_func_t *func);
WASMZ_ENGINE_API int wasmz_table_grow_host_func(
    wasmz_table_t                 *table,
    uint32_t                       delta,
    const wasmz_table_host_func_t *func,
    uint32_t                      *out_prev_len
);
WASMZ_ENGINE_API wasmz_error_t *wasmz_linker_define_table(
    wasmz_linker_t *linker,
    const char     *module_name,
    const char     *field_name,
    wasmz_table_t  *table
);

typedef struct wasmz_component wasmz_component_t;
typedef struct wasmz_component_instance wasmz_component_instance_t;
WASMZ_ENGINE_API wasmz_error_t *wasmz_component_new(wasmz_engine_t *, const uint8_t *, size_t, wasmz_component_t **);
WASMZ_ENGINE_API void wasmz_component_delete(wasmz_component_t *);
WASMZ_ENGINE_API void wasmz_component_instance_delete(wasmz_component_instance_t *);

/* Synchronous component API. Pass NULL for the provider on a pure component.
 * Byte views are length-delimited. Export names live until component deletion.
 * All values and nested buffers are borrowed for the duration of a callback.
 * The sink must copy retained data and return zero on success. */
typedef struct { const uint8_t *ptr; size_t len; } wasmz_bytes_t;
enum { WASMZ_UNIT, WASMZ_NUMBER, WASMZ_BYTES, WASMZ_ITEMS, WASMZ_TAGGED, WASMZ_HANDLE };
typedef struct wasmz_value {
    uint32_t kind, tag;
    uint64_t number;
    wasmz_bytes_t bytes;
    const struct wasmz_value *items;
    size_t count;
} wasmz_value_t;
typedef int (*wasmz_result_sink_t)(void *, const wasmz_value_t *);
/* Versioned provider bridge. All fields are required. The configuration context is borrowed during
 * instantiation. create returns per-instance state destroyed by destroy.
 * check receives interface, member and a structural signature. call returns
 * zero after delivering one result, one for explicit exit, negative on error. */
#define WASMZ_PROVIDER_ABI 1
typedef struct {
    uint32_t abi_version, struct_size;
    void *context;
    int (*check)(void *, wasmz_bytes_t, wasmz_bytes_t, wasmz_bytes_t, uint32_t *);
    void *(*create)(void *);
    void (*destroy)(void *);
    int (*call)(void *, uint32_t, const wasmz_value_t *, size_t, wasmz_result_sink_t, void *);
    int (*drop)(void *, wasmz_bytes_t, uint32_t, bool);
} wasmz_provider_t;
WASMZ_ENGINE_API wasmz_error_t *wasmz_component_instantiate_with(wasmz_component_t *, const wasmz_provider_t *, wasmz_component_instance_t **);
WASMZ_ENGINE_API bool wasmz_component_export_name(const wasmz_component_t *, size_t, wasmz_bytes_t *);
WASMZ_ENGINE_API wasmz_error_t *wasmz_component_call(wasmz_component_instance_t *, wasmz_bytes_t interface_name,
    wasmz_bytes_t name, const wasmz_value_t *, size_t, wasmz_result_sink_t, void *);
WASMZ_ENGINE_API bool wasmz_context_is_memory64(void *);
/* Exact byte limit, including zero. UINT64_MAX disables the limit. */
WASMZ_ENGINE_API wasmz_engine_t *wasmz_engine_new_config(uint64_t limit, bool legacy, bool eager, bool validate);
WASMZ_ENGINE_API bool wasmz_module_export_bytes(const wasmz_module_t *, size_t, wasmz_bytes_t *);
WASMZ_ENGINE_API void wasmz_instance_set_trace(wasmz_instance_t *, bool);
WASMZ_ENGINE_API void wasmz_instance_print_mem_stats(wasmz_instance_t *);
#ifdef __cplusplus
}
#endif
#endif
