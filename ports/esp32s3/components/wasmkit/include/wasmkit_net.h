#ifndef WASMKIT_NET_H
#define WASMKIT_NET_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define WASMKIT_NET_UDP_PORT  37800
#define WASMKIT_NET_HTTP_PORT 8080
#define WASMKIT_NET_MCAST_IP  "239.255.77.88"
#define WASMKIT_APP_NAME_MAX  25

typedef struct {
    char active_app[WASMKIT_APP_NAME_MAX];
    char last_error[128];
    bool app_running;
    size_t heap_free;
    size_t psram_free;
    int64_t uptime_s;
} wasmkit_runtime_status_t;

typedef struct {
    bool (*validate_wasm)(const uint8_t *bytes, size_t len, char *err_buf, size_t err_cap);
    void (*request_switch)(const char *app_name);
    void (*request_stop)(void);
    void (*request_run_tests)(void);
    void (*get_status)(wasmkit_runtime_status_t *out);
} wasmkit_net_hooks_t;

/* Mounts SPIFFS (/wasm) and loads NVS network/runtime config (safe on QEMU too). */
bool wasmkit_net_storage_init(void);

/* Reads/writes active app name persisted in NVS ("wasmz_cfg" / "active_app"). */
bool wasmkit_net_get_active_app(char *out, size_t cap);
bool wasmkit_net_set_active_app(const char *app_name);

/* Appends a log line to the remote HTTP /api/logs ringbuffer. */
void wasmkit_net_log_append(const char *msg, size_t len);

/* Starts Wi-Fi (STA or SoftAP fallback), UDP discovery (:37800), HTTP OTA (:8080), and serial console task. */
void wasmkit_net_start(const wasmkit_net_hooks_t *hooks);

/* Returns current IPv4 string (STA IP or SoftAP 192.168.4.1), or "offline" on QEMU. */
void wasmkit_net_get_ip(char *out, size_t cap);

#ifdef __cplusplus
}
#endif

#endif /* WASMKIT_NET_H */
