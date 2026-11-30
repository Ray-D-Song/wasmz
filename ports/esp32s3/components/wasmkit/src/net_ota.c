#include <ctype.h>
#include <dirent.h>
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#include "esp_chip_info.h"
#include "esp_event.h"
#include "esp_heap_caps.h"
#include "esp_http_server.h"
#include "esp_log.h"
#include "esp_mac.h"
#include "esp_netif.h"
#include "esp_spiffs.h"
#include "esp_system.h"
#include "esp_timer.h"
#include "esp_wifi.h"
#include "freertos/FreeRTOS.h"
#include "freertos/event_groups.h"
#include "freertos/semphr.h"
#include "freertos/task.h"
#include "lwip/inet.h"
#include "lwip/sockets.h"
#include "nvs.h"
#include "nvs_flash.h"
#include "wasmkit_net.h"
#include "wasmkit_priv.h"

static const char *TAG = "wasmkit_net";
static const char *NVS_NS = "wasmz_cfg";
static const char *SPIFFS_MOUNT = "/wasm";

#define MAX_WASM_UPLOAD_BYTES (512U * 1024U)
#define LOG_RING_BYTES        4096U

static wasmkit_net_hooks_t s_hooks;
static bool s_storage_ready = false;
static bool s_wifi_started = false;
static EventGroupHandle_t s_wifi_ev = NULL;
static esp_netif_t *s_sta_netif = NULL;
static esp_netif_t *s_ap_netif = NULL;

static SemaphoreHandle_t s_cfg_mux = NULL;
static char s_wifi_ssid[33] = {0};
static char s_wifi_pass[65] = {0};
static char s_dev_name[32] = {0};
static char s_api_token[65] = {0};
static char s_device_id[32] = {0};
static char s_ip_str[32] = "0.0.0.0";
static bool s_is_ap_mode = false;
static int s_sta_retries = 0;

static SemaphoreHandle_t s_log_mux = NULL;
static char s_log_ring[LOG_RING_BYTES];
static size_t s_log_head = 0;
static size_t s_log_len = 0;

#define WIFI_CONNECTED_BIT BIT0
#define WIFI_FAILED_BIT    BIT1

/* ── Log Ringbuffer ── */

void wasmkit_net_log_append(const char *msg, size_t len)
{
    if (!msg || len == 0) return;
    if (s_log_mux) xSemaphoreTake(s_log_mux, portMAX_DELAY);
    for (size_t i = 0; i < len; i++) {
        size_t pos = (s_log_head + s_log_len) % LOG_RING_BYTES;
        if (s_log_len == LOG_RING_BYTES) {
            s_log_ring[s_log_head] = msg[i];
            s_log_head = (s_log_head + 1U) % LOG_RING_BYTES;
        } else {
            s_log_ring[pos] = msg[i];
            s_log_len++;
        }
    }
    if (s_log_mux) xSemaphoreGive(s_log_mux);
}

static size_t log_snapshot(char *out, size_t cap)
{
    if (!out || cap == 0) return 0;
    if (s_log_mux) xSemaphoreTake(s_log_mux, portMAX_DELAY);
    size_t n = s_log_len;
    if (n >= cap) n = cap - 1;
    size_t start = (s_log_head + (s_log_len - n)) % LOG_RING_BYTES;
    for (size_t i = 0; i < n; i++) {
        out[i] = s_log_ring[(start + i) % LOG_RING_BYTES];
    }
    out[n] = '\0';
    if (s_log_mux) xSemaphoreGive(s_log_mux);
    return n;
}

/* ── NVS Config Helpers ── */

static void nvs_ensure_ready(void)
{
    esp_err_t err = nvs_flash_init();
    if (err == ESP_ERR_NVS_NO_FREE_PAGES || err == ESP_ERR_NVS_NEW_VERSION_FOUND) {
        nvs_flash_erase();
        nvs_flash_init();
    }
}

static void nvs_read_str(const char *key, char *out, size_t cap)
{
    out[0] = '\0';
    nvs_handle_t h;
    if (nvs_open(NVS_NS, NVS_READONLY, &h) == ESP_OK) {
        size_t len = cap;
        if (nvs_get_str(h, key, out, &len) != ESP_OK) {
            out[0] = '\0';
        }
        nvs_close(h);
    }
}

static bool nvs_write_str(const char *key, const char *val)
{
    nvs_handle_t h;
    if (nvs_open(NVS_NS, NVS_READWRITE, &h) != ESP_OK) return false;
    esp_err_t err = (val && val[0]) ? nvs_set_str(h, key, val) : nvs_erase_key(h, key);
    if (err == ESP_ERR_NVS_NOT_FOUND) err = ESP_OK;
    if (err == ESP_OK) err = nvs_commit(h);
    nvs_close(h);
    return err == ESP_OK;
}

bool wasmkit_net_get_active_app(char *out, size_t cap)
{
    if (!out || cap == 0) return false;
    nvs_read_str("active_app", out, cap);
    return out[0] != '\0';
}

bool wasmkit_net_set_active_app(const char *app_name)
{
    if (!app_name) return false;
    return nvs_write_str("active_app", app_name);
}

void wasmkit_net_get_ip(char *out, size_t cap)
{
    if (!out || cap == 0) return;
    if (s_cfg_mux) xSemaphoreTake(s_cfg_mux, portMAX_DELAY);
    snprintf(out, cap, "%s", s_ip_str);
    if (s_cfg_mux) xSemaphoreGive(s_cfg_mux);
}

bool wasmkit_net_storage_init(void)
{
    if (s_storage_ready) return true;
    nvs_ensure_ready();
    if (!s_cfg_mux) s_cfg_mux = xSemaphoreCreateMutex();
    if (!s_log_mux) s_log_mux = xSemaphoreCreateMutex();

    uint8_t mac[6] = {0};
    esp_efuse_mac_get_default(mac);
    snprintf(s_device_id, sizeof(s_device_id), "esp32s3-%02x%02x%02x%02x%02x%02x",
             mac[0], mac[1], mac[2], mac[3], mac[4], mac[5]);

    nvs_read_str("wifi_ssid", s_wifi_ssid, sizeof(s_wifi_ssid));
    nvs_read_str("wifi_pass", s_wifi_pass, sizeof(s_wifi_pass));
    nvs_read_str("dev_name", s_dev_name, sizeof(s_dev_name));
    nvs_read_str("api_token", s_api_token, sizeof(s_api_token));
    if (s_dev_name[0] == '\0') {
        snprintf(s_dev_name, sizeof(s_dev_name), "Wasmz-S3-%02X%02X", mac[4], mac[5]);
    }

    esp_vfs_spiffs_conf_t conf = {
        .base_path = SPIFFS_MOUNT,
        .partition_label = "wasm_store",
        .max_files = 8,
        .format_if_mount_failed = true,
    };
    esp_err_t err = esp_vfs_spiffs_register(&conf);
    if (err != ESP_OK) {
        ESP_LOGE(TAG, "SPIFFS mount failed: %s", esp_err_to_name(err));
        return false;
    }
    size_t total = 0, used = 0;
    esp_spiffs_info("wasm_store", &total, &used);
    ESP_LOGI(TAG, "SPIFFS /wasm mounted (%zu / %zu bytes used)", used, total);
    s_storage_ready = true;
    return true;
}

/* ── App Name Sanitization ── */

static bool valid_spiffs_app_name(const char *name)
{
    if (!name || !name[0] || name[0] == '@' || name[0] == '.') return false;
    size_t len = strlen(name);
    if (len < 6 || len >= WASMKIT_APP_NAME_MAX) return false;
    if (strcmp(name + len - 5, ".wasm") != 0) return false;
    for (size_t i = 0; i < len; i++) {
        char c = name[i];
        if (!(isalnum((unsigned char)c) || c == '.' || c == '_' || c == '-')) return false;
    }
    return true;
}

static bool valid_switch_target(const char *name)
{
    if (!name || !name[0]) return false;
    if (strcmp(name, "@sysmon_rust.wasm") == 0 || strcmp(name, "@lvgl_demo.wasm") == 0) {
        return true;
    }
    if (!valid_spiffs_app_name(name)) return false;
    char path[64];
    snprintf(path, sizeof(path), "%s/%s", SPIFFS_MOUNT, name);
    struct stat st;
    return stat(path, &st) == 0 && st.st_size > 0;
}

/* ── Auth & JSON Helpers ── */

static bool is_auth_required(void)
{
    return s_api_token[0] != '\0';
}

static bool check_http_auth(httpd_req_t *req)
{
    if (!is_auth_required()) return true;

    char hdr[128] = {0};
    if (httpd_req_get_hdr_value_str(req, "X-Wasmz-Token", hdr, sizeof(hdr)) == ESP_OK) {
        if (strcmp(hdr, s_api_token) == 0) return true;
    }
    if (httpd_req_get_hdr_value_str(req, "Authorization", hdr, sizeof(hdr)) == ESP_OK) {
        if (strncmp(hdr, "Bearer ", 7) == 0 && strcmp(hdr + 7, s_api_token) == 0) return true;
    }

    httpd_resp_set_status(req, "401 Unauthorized");
    httpd_resp_set_type(req, "application/json");
    httpd_resp_sendstr(req, "{\"ok\":false,\"error\":\"unauthorized\"}");
    return false;
}

static void json_escape(const char *src, char *dst, size_t cap)
{
    size_t j = 0;
    for (size_t i = 0; src && src[i] && j + 2 < cap; i++) {
        unsigned char c = (unsigned char)src[i];
        if (c == '"' || c == '\\') {
            if (j + 2 >= cap) break;
            dst[j++] = '\\';
            dst[j++] = (char)c;
        } else if (c == '\n') {
            if (j + 2 >= cap) break;
            dst[j++] = '\\';
            dst[j++] = 'n';
        } else if (c == '\r' || c == '\t') {
            dst[j++] = ' ';
        } else if (c >= 0x20) {
            dst[j++] = (char)c;
        }
    }
    dst[j] = '\0';
}

static void build_info_json(char *buf, size_t cap)
{
    wasmkit_runtime_status_t st;
    memset(&st, 0, sizeof(st));
    if (s_hooks.get_status) {
        s_hooks.get_status(&st);
    } else {
        st.heap_free = heap_caps_get_free_size(MALLOC_CAP_INTERNAL);
        st.psram_free = heap_caps_get_free_size(MALLOC_CAP_SPIRAM);
        st.uptime_s = esp_timer_get_time() / 1000000LL;
    }
    char esc_name[64], esc_app[64], esc_err[256];
    json_escape(s_dev_name, esc_name, sizeof(esc_name));
    json_escape(st.active_app, esc_app, sizeof(esc_app));
    json_escape(st.last_error, esc_err, sizeof(esc_err));

    char ip[32];
    wasmkit_net_get_ip(ip, sizeof(ip));
    snprintf(buf, cap,
             "{\"proto\":\"wasmz-runtime/1\",\"id\":\"%s\",\"name\":\"%s\","
             "\"chip\":\"esp32s3\",\"ip\":\"%s\",\"ap_mode\":%s,"
             "\"http_port\":%d,\"auth_required\":%s,"
             "\"active_app\":\"%s\",\"running\":%s,"
             "\"heap_free\":%zu,\"psram_free\":%zu,\"uptime_s\":%lld,"
             "\"last_error\":\"%s\",\"runtime_ver\":\"0.2.0\"}",
             s_device_id, esc_name, ip, s_is_ap_mode ? "true" : "false",
             WASMKIT_NET_HTTP_PORT, is_auth_required() ? "true" : "false",
             esc_app, st.app_running ? "true" : "false",
             st.heap_free, st.psram_free, (long long)st.uptime_s, esc_err);
}

static bool url_query_param(httpd_req_t *req, const char *key, char *out, size_t cap)
{
    out[0] = '\0';
    size_t qlen = httpd_req_get_url_query_len(req);
    if (qlen == 0 || qlen >= 256) return false;
    char qbuf[256];
    if (httpd_req_get_url_query_str(req, qbuf, sizeof(qbuf)) != ESP_OK) return false;
    return httpd_query_key_value(qbuf, key, out, cap) == ESP_OK;
}

/* ── HTTP Server Endpoints ── */

static esp_err_t http_get_info(httpd_req_t *req)
{
    char buf[768];
    build_info_json(buf, sizeof(buf));
    httpd_resp_set_type(req, "application/json");
    return httpd_resp_sendstr(req, buf);
}

static esp_err_t http_get_apps(httpd_req_t *req)
{
    if (!check_http_auth(req)) return ESP_OK;

    wasmkit_runtime_status_t st;
    memset(&st, 0, sizeof(st));
    if (s_hooks.get_status) s_hooks.get_status(&st);

    char *resp = (char *)malloc(4096);
    if (!resp) {
        httpd_resp_send_500(req);
        return ESP_OK;
    }

    size_t off = 0;
    off += (size_t)snprintf(resp + off, 4096 - off, "{\"active\":\"%s\",\"apps\":[", st.active_app);
    off += (size_t)snprintf(resp + off, 4096 - off,
                            "{\"name\":\"@sysmon_rust.wasm\",\"builtin\":true,\"size\":0,\"active\":%s},"
                            "{\"name\":\"@lvgl_demo.wasm\",\"builtin\":true,\"size\":0,\"active\":%s}",
                            strcmp(st.active_app, "@sysmon_rust.wasm") == 0 ? "true" : "false",
                            strcmp(st.active_app, "@lvgl_demo.wasm") == 0 ? "true" : "false");

    DIR *dir = opendir(SPIFFS_MOUNT);
    if (dir) {
        struct dirent *ent;
        while ((ent = readdir(dir)) != NULL && off + 160 < 4096) {
            if (!valid_spiffs_app_name(ent->d_name)) continue;
            char full[300];
            snprintf(full, sizeof(full), "%s/%s", SPIFFS_MOUNT, ent->d_name);
            struct stat fst;
            long sz = (stat(full, &fst) == 0) ? (long)fst.st_size : 0;
            off += (size_t)snprintf(resp + off, 4096 - off,
                                    ",{\"name\":\"%s\",\"builtin\":false,\"size\":%ld,\"active\":%s}",
                                    ent->d_name, sz,
                                    strcmp(st.active_app, ent->d_name) == 0 ? "true" : "false");
        }
        closedir(dir);
    }
    snprintf(resp + off, 4096 - off, "]}");
    httpd_resp_set_type(req, "application/json");
    esp_err_t res = httpd_resp_sendstr(req, resp);
    free(resp);
    return res;
}

static esp_err_t http_post_upload(httpd_req_t *req)
{
    if (!check_http_auth(req)) return ESP_OK;

    char name[WASMKIT_APP_NAME_MAX] = {0};
    char act_str[8] = "1";
    url_query_param(req, "name", name, sizeof(name));
    url_query_param(req, "activate", act_str, sizeof(act_str));

    if (!valid_spiffs_app_name(name) || req->content_len <= 8 || req->content_len > (int)MAX_WASM_UPLOAD_BYTES) {
        httpd_resp_set_status(req, "400 Bad Request");
        httpd_resp_set_type(req, "application/json");
        return httpd_resp_sendstr(req, "{\"ok\":false,\"error\":\"invalid name or size (must be .wasm <= 512KB)\"}");
    }

    uint8_t *buf = (uint8_t *)malloc((size_t)req->content_len);
    if (!buf) {
        httpd_resp_send_500(req);
        return ESP_OK;
    }

    size_t recvd = 0;
    while (recvd < (size_t)req->content_len) {
        int r = httpd_req_recv(req, (char *)(buf + recvd), (size_t)req->content_len - recvd);
        if (r <= 0) {
            if (r == HTTPD_SOCK_ERR_TIMEOUT) continue;
            free(buf);
            httpd_resp_set_status(req, "408 Request Timeout");
            return httpd_resp_sendstr(req, "{\"ok\":false,\"error\":\"recv failed\"}");
        }
        recvd += (size_t)r;
    }

    static const uint8_t wasm_magic[4] = {0x00, 'a', 's', 'm'};
    if (memcmp(buf, wasm_magic, 4) != 0) {
        free(buf);
        httpd_resp_set_status(req, "400 Bad Request");
        httpd_resp_set_type(req, "application/json");
        return httpd_resp_sendstr(req, "{\"ok\":false,\"error\":\"invalid wasm magic\"}");
    }

    if (s_hooks.validate_wasm) {
        char verr[128] = {0};
        if (!s_hooks.validate_wasm(buf, recvd, verr, sizeof(verr))) {
            free(buf);
            char esc[256], body[320];
            json_escape(verr, esc, sizeof(esc));
            snprintf(body, sizeof(body), "{\"ok\":false,\"error\":\"compile check failed: %s\"}", esc);
            httpd_resp_set_status(req, "400 Bad Request");
            httpd_resp_set_type(req, "application/json");
            return httpd_resp_sendstr(req, body);
        }
    }

    char tmp_path[64], final_path[64];
    snprintf(tmp_path, sizeof(tmp_path), "%s/upload.tmp", SPIFFS_MOUNT);
    snprintf(final_path, sizeof(final_path), "%s/%s", SPIFFS_MOUNT, name);
    unlink(tmp_path);

    FILE *f = fopen(tmp_path, "wb");
    if (!f) {
        free(buf);
        httpd_resp_send_500(req);
        return ESP_OK;
    }
    size_t written = fwrite(buf, 1, recvd, f);
    fclose(f);
    free(buf);

    if (written != recvd) {
        unlink(tmp_path);
        httpd_resp_send_500(req);
        return ESP_OK;
    }
    unlink(final_path);
    if (rename(tmp_path, final_path) != 0) {
        unlink(tmp_path);
        httpd_resp_send_500(req);
        return ESP_OK;
    }

    bool activate = (act_str[0] != '0');
    if (activate) {
        wasmkit_net_set_active_app(name);
        if (s_hooks.request_switch) s_hooks.request_switch(name);
    }

    char ok_body[160];
    snprintf(ok_body, sizeof(ok_body),
             "{\"ok\":true,\"name\":\"%s\",\"size\":%zu,\"activated\":%s}",
             name, recvd, activate ? "true" : "false");
    httpd_resp_set_type(req, "application/json");
    return httpd_resp_sendstr(req, ok_body);
}

static esp_err_t http_post_switch(httpd_req_t *req)
{
    if (!check_http_auth(req)) return ESP_OK;

    char name[WASMKIT_APP_NAME_MAX] = {0};
    url_query_param(req, "name", name, sizeof(name));
    if (!valid_switch_target(name)) {
        httpd_resp_set_status(req, "404 Not Found");
        httpd_resp_set_type(req, "application/json");
        return httpd_resp_sendstr(req, "{\"ok\":false,\"error\":\"app not found\"}");
    }

    wasmkit_net_set_active_app(name);
    if (s_hooks.request_switch) s_hooks.request_switch(name);

    char body[128];
    snprintf(body, sizeof(body), "{\"ok\":true,\"active_app\":\"%s\"}", name);
    httpd_resp_set_type(req, "application/json");
    return httpd_resp_sendstr(req, body);
}

static esp_err_t http_delete_app(httpd_req_t *req)
{
    if (!check_http_auth(req)) return ESP_OK;

    char name[WASMKIT_APP_NAME_MAX] = {0};
    url_query_param(req, "name", name, sizeof(name));
    if (!valid_spiffs_app_name(name)) {
        httpd_resp_set_status(req, "400 Bad Request");
        httpd_resp_set_type(req, "application/json");
        return httpd_resp_sendstr(req, "{\"ok\":false,\"error\":\"cannot delete builtin or invalid app\"}");
    }

    char path[64];
    snprintf(path, sizeof(path), "%s/%s", SPIFFS_MOUNT, name);
    if (unlink(path) != 0) {
        httpd_resp_set_status(req, "404 Not Found");
        httpd_resp_set_type(req, "application/json");
        return httpd_resp_sendstr(req, "{\"ok\":false,\"error\":\"app not found\"}");
    }

    wasmkit_runtime_status_t st;
    memset(&st, 0, sizeof(st));
    if (s_hooks.get_status) s_hooks.get_status(&st);
    if (strcmp(st.active_app, name) == 0) {
        wasmkit_net_set_active_app("@sysmon_rust.wasm");
        if (s_hooks.request_switch) s_hooks.request_switch("@sysmon_rust.wasm");
    }

    httpd_resp_set_type(req, "application/json");
    return httpd_resp_sendstr(req, "{\"ok\":true}");
}

static esp_err_t http_post_stop(httpd_req_t *req)
{
    if (!check_http_auth(req)) return ESP_OK;
    if (s_hooks.request_stop) s_hooks.request_stop();
    httpd_resp_set_type(req, "application/json");
    return httpd_resp_sendstr(req, "{\"ok\":true}");
}

static esp_err_t http_get_logs(httpd_req_t *req)
{
    if (!check_http_auth(req)) return ESP_OK;
    char *snap = (char *)malloc(LOG_RING_BYTES);
    if (!snap) {
        httpd_resp_send_500(req);
        return ESP_OK;
    }
    size_t n = log_snapshot(snap, LOG_RING_BYTES);
    httpd_resp_set_type(req, "text/plain");
    esp_err_t res = httpd_resp_send(req, snap, (ssize_t)n);
    free(snap);
    return res;
}

static void start_http_server(void)
{
    httpd_config_t cfg = HTTPD_DEFAULT_CONFIG();
    cfg.server_port = WASMKIT_NET_HTTP_PORT;
    cfg.max_uri_handlers = 10;
    cfg.stack_size = 8192;

    httpd_handle_t srv = NULL;
    if (httpd_start(&srv, &cfg) != ESP_OK) {
        ESP_LOGE(TAG, "httpd_start failed");
        return;
    }

    static const httpd_uri_t uris[] = {
        { .uri = "/api/info",        .method = HTTP_GET,    .handler = http_get_info },
        { .uri = "/api/apps",        .method = HTTP_GET,    .handler = http_get_apps },
        { .uri = "/api/apps/upload", .method = HTTP_POST,   .handler = http_post_upload },
        { .uri = "/api/apps/switch", .method = HTTP_POST,   .handler = http_post_switch },
        { .uri = "/api/apps",        .method = HTTP_DELETE, .handler = http_delete_app },
        { .uri = "/api/stop",        .method = HTTP_POST,   .handler = http_post_stop },
        { .uri = "/api/logs",        .method = HTTP_GET,    .handler = http_get_logs },
    };
    for (size_t i = 0; i < sizeof(uris) / sizeof(uris[0]); i++) {
        httpd_register_uri_handler(srv, &uris[i]);
    }
    ESP_LOGI(TAG, "HTTP OTA server listening on port %d", WASMKIT_NET_HTTP_PORT);
}

/* ── UDP LAN Discovery Task (Port 37800) ── */

static void udp_discovery_task(void *arg)
{
    (void)arg;
    int sock = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP);
    if (sock < 0) {
        ESP_LOGE(TAG, "UDP socket create failed");
        vTaskDelete(NULL);
        return;
    }

    int opt = 1;
    setsockopt(sock, SOL_SOCKET, SO_REUSEADDR, &opt, sizeof(opt));
    setsockopt(sock, SOL_SOCKET, SO_BROADCAST, &opt, sizeof(opt));

    struct sockaddr_in bind_addr;
    memset(&bind_addr, 0, sizeof(bind_addr));
    bind_addr.sin_family = AF_INET;
    bind_addr.sin_port = htons(WASMKIT_NET_UDP_PORT);
    bind_addr.sin_addr.s_addr = htonl(INADDR_ANY);
    if (bind(sock, (struct sockaddr *)&bind_addr, sizeof(bind_addr)) < 0) {
        ESP_LOGE(TAG, "UDP bind(%d) failed: errno=%d", WASMKIT_NET_UDP_PORT, errno);
        close(sock);
        vTaskDelete(NULL);
        return;
    }

    struct ip_mreq mreq;
    memset(&mreq, 0, sizeof(mreq));
    mreq.imr_multiaddr.s_addr = inet_addr(WASMKIT_NET_MCAST_IP);
    mreq.imr_interface.s_addr = htonl(INADDR_ANY);
    setsockopt(sock, IPPROTO_IP, IP_ADD_MEMBERSHIP, &mreq, sizeof(mreq));

    struct timeval tv = { .tv_sec = 0, .tv_usec = 500000 };
    setsockopt(sock, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));

    struct sockaddr_in mcast_dst;
    memset(&mcast_dst, 0, sizeof(mcast_dst));
    mcast_dst.sin_family = AF_INET;
    mcast_dst.sin_port = htons(WASMKIT_NET_UDP_PORT);
    mcast_dst.sin_addr.s_addr = inet_addr(WASMKIT_NET_MCAST_IP);

    struct sockaddr_in bcast_dst = mcast_dst;
    bcast_dst.sin_addr.s_addr = htonl(INADDR_BROADCAST);

    int64_t last_beacon_us = 0;
    char rx[128];
    char payload[768];

    for (;;) {
        struct sockaddr_in peer;
        socklen_t plen = sizeof(peer);
        ssize_t n = recvfrom(sock, rx, sizeof(rx) - 1, 0, (struct sockaddr *)&peer, &plen);
        if (n > 0) {
            rx[n] = '\0';
            if (strncmp(rx, "WASMZ_DISCOVER", 14) == 0) {
                build_info_json(payload, sizeof(payload));
                sendto(sock, payload, strlen(payload), 0, (struct sockaddr *)&peer, plen);
            }
        }

        int64_t now = esp_timer_get_time();
        if (now - last_beacon_us >= 3000000LL) {
            last_beacon_us = now;
            build_info_json(payload, sizeof(payload));
            size_t len = strlen(payload);
            sendto(sock, payload, len, 0, (struct sockaddr *)&mcast_dst, sizeof(mcast_dst));
            sendto(sock, payload, len, 0, (struct sockaddr *)&bcast_dst, sizeof(bcast_dst));
        }
    }
}

/* ── Wi-Fi Connection & SoftAP Fallback ── */

static void start_softap(void)
{
    uint8_t mac[6] = {0};
    esp_efuse_mac_get_default(mac);

    wifi_config_t ap_cfg;
    memset(&ap_cfg, 0, sizeof(ap_cfg));
    snprintf((char *)ap_cfg.ap.ssid, sizeof(ap_cfg.ap.ssid), "WASMZ-S3-%02X%02X", mac[4], mac[5]);
    ap_cfg.ap.ssid_len = (uint8_t)strlen((const char *)ap_cfg.ap.ssid);
    ap_cfg.ap.channel = 6;
    ap_cfg.ap.max_connection = 4;
    ap_cfg.ap.authmode = WIFI_AUTH_OPEN;

    esp_wifi_stop();
    esp_wifi_set_mode(WIFI_MODE_AP);
    esp_wifi_set_config(WIFI_IF_AP, &ap_cfg);
    esp_wifi_start();

    if (s_cfg_mux) xSemaphoreTake(s_cfg_mux, portMAX_DELAY);
    snprintf(s_ip_str, sizeof(s_ip_str), "192.168.4.1");
    s_is_ap_mode = true;
    if (s_cfg_mux) xSemaphoreGive(s_cfg_mux);

    ESP_LOGI(TAG, "SoftAP active: SSID=%s IP=192.168.4.1", (const char *)ap_cfg.ap.ssid);
}

static void wifi_event_handler(void *arg, esp_event_base_t base, int32_t id, void *data)
{
    (void)arg;
    if (base == WIFI_EVENT && id == WIFI_EVENT_STA_START) {
        s_sta_retries = 0;
        esp_wifi_connect();
    } else if (base == WIFI_EVENT && id == WIFI_EVENT_STA_DISCONNECTED) {
        if (s_sta_retries < 5) {
            s_sta_retries++;
            esp_wifi_connect();
        } else {
            xEventGroupSetBits(s_wifi_ev, WIFI_FAILED_BIT);
        }
    } else if (base == IP_EVENT && id == IP_EVENT_STA_GOT_IP) {
        ip_event_got_ip_t *ev = (ip_event_got_ip_t *)data;
        if (s_cfg_mux) xSemaphoreTake(s_cfg_mux, portMAX_DELAY);
        esp_ip4addr_ntoa(&ev->ip_info.ip, s_ip_str, sizeof(s_ip_str));
        s_is_ap_mode = false;
        if (s_cfg_mux) xSemaphoreGive(s_cfg_mux);
        s_sta_retries = 0;
        ESP_LOGI(TAG, "Wi-Fi STA connected, IP=%s", s_ip_str);
        xEventGroupSetBits(s_wifi_ev, WIFI_CONNECTED_BIT);
    }
}

static void connect_wifi_or_ap(void)
{
    if (!s_wifi_started) {
        esp_netif_init();
        esp_event_loop_create_default();
        s_sta_netif = esp_netif_create_default_wifi_sta();
        s_ap_netif = esp_netif_create_default_wifi_ap();
        (void)s_sta_netif;
        (void)s_ap_netif;
        s_wifi_ev = xEventGroupCreate();

        wifi_init_config_t cfg = WIFI_INIT_CONFIG_DEFAULT();
        esp_wifi_init(&cfg);
        esp_event_handler_instance_register(WIFI_EVENT, ESP_EVENT_ANY_ID, &wifi_event_handler, NULL, NULL);
        esp_event_handler_instance_register(IP_EVENT, IP_EVENT_STA_GOT_IP, &wifi_event_handler, NULL, NULL);
        s_wifi_started = true;
    }

    if (s_wifi_ssid[0] == '\0') {
        start_softap();
        return;
    }

    xEventGroupClearBits(s_wifi_ev, WIFI_CONNECTED_BIT | WIFI_FAILED_BIT);
    wifi_config_t sta_cfg;
    memset(&sta_cfg, 0, sizeof(sta_cfg));
    strncpy((char *)sta_cfg.sta.ssid, s_wifi_ssid, sizeof(sta_cfg.sta.ssid));
    strncpy((char *)sta_cfg.sta.password, s_wifi_pass, sizeof(sta_cfg.sta.password));
    sta_cfg.sta.threshold.authmode = (s_wifi_pass[0] == '\0') ? WIFI_AUTH_OPEN : WIFI_AUTH_WPA2_PSK;

    esp_wifi_stop();
    esp_wifi_set_mode(WIFI_MODE_STA);
    esp_wifi_set_config(WIFI_IF_STA, &sta_cfg);
    esp_wifi_start();

    EventBits_t bits = xEventGroupWaitBits(s_wifi_ev, WIFI_CONNECTED_BIT | WIFI_FAILED_BIT,
                                           pdFALSE, pdFALSE, pdMS_TO_TICKS(10000));
    if (!(bits & WIFI_CONNECTED_BIT)) {
        ESP_LOGW(TAG, "STA connect timeout for '%s', falling back to SoftAP", s_wifi_ssid);
        start_softap();
    }
}

/* ── Serial Provisioning Console Task ── */

static int parse_tokens(char *line, char *argv[], int max_args)
{
    int argc = 0;
    char *p = line;
    while (*p && argc < max_args) {
        while (*p && isspace((unsigned char)*p)) p++;
        if (!*p) break;
        if (*p == '"') {
            p++;
            argv[argc++] = p;
            while (*p && *p != '"') p++;
            if (*p == '"') *p++ = '\0';
        } else {
            argv[argc++] = p;
            while (*p && !isspace((unsigned char)*p)) p++;
            if (*p) *p++ = '\0';
        }
    }
    return argc;
}

static void handle_console_line(char *line)
{
    char *argv[4] = {0};
    int argc = parse_tokens(line, argv, 4);
    if (argc == 0) return;

    if (strcmp(argv[0], "WIFI_SET") == 0 && argc >= 2) {
        const char *ssid = argv[1];
        const char *pass = (argc >= 3) ? argv[2] : "";
        snprintf(s_wifi_ssid, sizeof(s_wifi_ssid), "%s", ssid);
        snprintf(s_wifi_pass, sizeof(s_wifi_pass), "%s", pass);
        nvs_write_str("wifi_ssid", s_wifi_ssid);
        nvs_write_str("wifi_pass", s_wifi_pass);
        printf("CONSOLE_OK WIFI_SET ssid=%s\n", s_wifi_ssid);
        connect_wifi_or_ap();
        char ip[32];
        wasmkit_net_get_ip(ip, sizeof(ip));
        printf("CONSOLE_OK WIFI_STATUS ip=%s ap=%d\n", ip, s_is_ap_mode ? 1 : 0);
    } else if (strcmp(argv[0], "WIFI_CLEAR") == 0) {
        s_wifi_ssid[0] = '\0';
        s_wifi_pass[0] = '\0';
        nvs_write_str("wifi_ssid", "");
        nvs_write_str("wifi_pass", "");
        connect_wifi_or_ap();
        printf("CONSOLE_OK WIFI_CLEAR\n");
    } else if (strcmp(argv[0], "TOKEN_SET") == 0 && argc >= 2) {
        snprintf(s_api_token, sizeof(s_api_token), "%s", argv[1]);
        nvs_write_str("api_token", s_api_token);
        printf("CONSOLE_OK TOKEN_SET enabled=1\n");
    } else if (strcmp(argv[0], "TOKEN_CLEAR") == 0) {
        s_api_token[0] = '\0';
        nvs_write_str("api_token", "");
        printf("CONSOLE_OK TOKEN_CLEAR enabled=0\n");
    } else if (strcmp(argv[0], "NAME_SET") == 0 && argc >= 2) {
        snprintf(s_dev_name, sizeof(s_dev_name), "%s", argv[1]);
        nvs_write_str("dev_name", s_dev_name);
        printf("CONSOLE_OK NAME_SET name=%s\n", s_dev_name);
    } else if (strcmp(argv[0], "DEV_INFO") == 0 || strcmp(argv[0], "WIFI_STATUS") == 0) {
        char json[768];
        build_info_json(json, sizeof(json));
        printf("CONSOLE_INFO %s\n", json);
    } else if (strcmp(argv[0], "APP_SWITCH") == 0 && argc >= 2) {
        if (valid_switch_target(argv[1])) {
            wasmkit_net_set_active_app(argv[1]);
            if (s_hooks.request_switch) s_hooks.request_switch(argv[1]);
            printf("CONSOLE_OK APP_SWITCH %s\n", argv[1]);
        } else {
            printf("CONSOLE_ERR app_not_found\n");
        }
    } else if (strcmp(argv[0], "RUN_TESTS") == 0) {
        if (s_hooks.request_run_tests) {
            printf("CONSOLE_OK RUN_TESTS\n");
            s_hooks.request_run_tests();
        }
    }
    fflush(stdout);
}

static void console_rx_task(void *arg)
{
    (void)arg;
    char line[192];
    size_t pos = 0;

    for (;;) {
        int ch = getchar();
        if (ch == EOF) {
            vTaskDelay(pdMS_TO_TICKS(30));
            clearerr(stdin);
            continue;
        }
        if (ch == '\r' || ch == '\n') {
            if (pos > 0) {
                line[pos] = '\0';
                handle_console_line(line);
                pos = 0;
            }
        } else if (pos + 1 < sizeof(line) && ch >= 0x20) {
            line[pos++] = (char)ch;
        }
    }
}

void wasmkit_net_start(const wasmkit_net_hooks_t *hooks)
{
    if (hooks) s_hooks = *hooks;
    wasmkit_net_storage_init();

    xTaskCreate(console_rx_task, "wk_console", 4096, NULL, 3, NULL);

    if (wasmkit_is_qemu()) {
        snprintf(s_ip_str, sizeof(s_ip_str), "qemu-offline");
        ESP_LOGI(TAG, "QEMU detected: skipping Wi-Fi/HTTP startup");
        return;
    }

    connect_wifi_or_ap();
    start_http_server();
    xTaskCreate(udp_discovery_task, "wk_udp_disc", 4096, NULL, 4, NULL);
}
