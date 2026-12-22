#ifndef WASMZ_WASI_H
#define WASMZ_WASI_H
#include "wasmz_engine.h"
#ifndef WASMZ_WASI_API
#if defined(_WIN32) && defined(WASMZ_SHARED)
#define WASMZ_WASI_API __declspec(dllimport)
#else
#define WASMZ_WASI_API
#endif
#endif
#ifdef __cplusplus
extern "C" {
#endif
typedef struct wasmz_wasi_host wasmz_wasi_host_t;
/* ── WASI Preview 1 ──────────────────────────────────────────────────────── */

WASMZ_WASI_API wasmz_wasi_host_t *wasmz_wasi_host_new(void);
WASMZ_WASI_API void wasmz_wasi_host_delete(wasmz_wasi_host_t *wasi);
WASMZ_WASI_API wasmz_error_t *wasmz_wasi_host_set_args(wasmz_wasi_host_t *wasi, const char *const *args, size_t count);
WASMZ_WASI_API wasmz_error_t *wasmz_wasi_host_set_env(
    wasmz_wasi_host_t *wasi,
    const char *const *keys,
    const char *const *values,
    size_t             count
);
WASMZ_WASI_API wasmz_error_t *wasmz_wasi_host_add_preopen(
    wasmz_wasi_host_t *wasi,
    const char        *guest_path,
    const char        *host_path
);
WASMZ_WASI_API void wasmz_wasi_host_set_stdio_fds(
    wasmz_wasi_host_t *wasi,
    int32_t            stdin_fd,
    int32_t            stdout_fd,
    int32_t            stderr_fd
);
WASMZ_WASI_API void wasmz_wasi_host_set_return_on_exit(wasmz_wasi_host_t *wasi, int return_on_exit);
WASMZ_WASI_API int wasmz_wasi_host_exit_code(const wasmz_wasi_host_t *wasi, uint32_t *out_code);
WASMZ_WASI_API wasmz_error_t *wasmz_linker_add_wasi(wasmz_linker_t *linker, wasmz_wasi_host_t *wasi);

/* Native WASI 0.2 components. Compilation copies the bytes. Instances retain
 * the component and copy the host configuration. The stdio table and context
 * are borrowed until all instances using them are deleted. Buffers last only
 * for the callback. Reads return bytes, 0 for EOF, or -1 for failure. Writes
 * consume the whole slice and return 0 for success. Do not re-enter an instance. */
typedef struct wasmz_wasi2_host wasmz_wasi2_host_t;
typedef int (*wasmz_wasi2_write_t)(void *, const uint8_t *, size_t);
typedef struct {
    void *ctx;
    ptrdiff_t (*read)(void *, uint8_t *, size_t);
    wasmz_wasi2_write_t stdout_write, stderr_write;
} wasmz_wasi2_stdio_t;
WASMZ_WASI_API wasmz_wasi2_host_t *wasmz_wasi2_host_new(void);
WASMZ_WASI_API void wasmz_wasi2_host_delete(wasmz_wasi2_host_t *);
WASMZ_WASI_API wasmz_error_t *wasmz_wasi2_set_args(wasmz_wasi2_host_t *, const char *const *, size_t);
WASMZ_WASI_API wasmz_error_t *wasmz_wasi2_set_env(wasmz_wasi2_host_t *, const char *const *, const char *const *, size_t);
WASMZ_WASI_API wasmz_error_t *wasmz_wasi2_set_cwd(wasmz_wasi2_host_t *, const char *);
WASMZ_WASI_API wasmz_error_t *wasmz_wasi2_preopen(wasmz_wasi2_host_t *, const char *host, const char *guest, int writable);
WASMZ_WASI_API wasmz_error_t *wasmz_wasi2_set_permissions(wasmz_wasi2_host_t *, int dns, int listen, int connect, int http);
WASMZ_WASI_API wasmz_error_t *wasmz_wasi2_set_stdio(wasmz_wasi2_host_t *, wasmz_wasi2_stdio_t *);
WASMZ_WASI_API wasmz_error_t *wasmz_component_instantiate(wasmz_component_t *, wasmz_wasi2_host_t *, wasmz_component_instance_t **);
WASMZ_WASI_API wasmz_error_t *wasmz_component_run_command(wasmz_component_instance_t *, uint8_t *status);

/* Borrowed only during wasmz_component_handle_http. Supply non-null
 * method, path, head, write and finish. Only read and authority are optional.
 * Header names and values are byte slices, not zero-terminated strings. */
typedef struct {
    const uint8_t *name; size_t name_len;
    const uint8_t *value; size_t value_len;
} wasmz_wasi2_field_t;
typedef struct {
    void *ctx;
    const char *method, *path, *authority;
    int https;
    const wasmz_wasi2_field_t *headers; size_t count;
    ptrdiff_t (*read)(void *, uint8_t *, size_t);
    int (*head)(void *, uint16_t, const wasmz_wasi2_field_t *, size_t);
    wasmz_wasi2_write_t write;
    int (*finish)(void *, const wasmz_wasi2_field_t *, size_t);
} wasmz_wasi2_http_t;
WASMZ_WASI_API wasmz_error_t *wasmz_component_handle_http(wasmz_component_instance_t *, wasmz_wasi2_http_t *);
WASMZ_WASI_API wasmz_error_t *wasmz_wasi2_set_ca_file(wasmz_wasi2_host_t *, const char *);
#ifdef __cplusplus
}
#endif
#endif
