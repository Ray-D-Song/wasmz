#include <stdlib.h>
#include <string.h>
#include "esp_crt_bundle.h"
#include "esp_http_client.h"
#include "esp_log.h"
#include "wasmkit_priv.h"

static const char *TAG = "wasmkit_http";

typedef struct {
    uint8_t *buf;
    size_t len;
    size_t cap;
    bool truncated;
} http_rx_acc_t;

static esp_err_t http_event_cb(esp_http_client_event_t *evt)
{
    if (!evt || !evt->user_data) {
        return ESP_OK;
    }
    http_rx_acc_t *acc = (http_rx_acc_t *)evt->user_data;
    if (evt->event_id == HTTP_EVENT_ON_DATA && evt->data && evt->data_len > 0) {
        if (acc->len >= WASMKIT_HTTP_MAX_BODY) {
            acc->truncated = true;
            return ESP_OK;
        }
        size_t chunk = (size_t)evt->data_len;
        if (acc->len + chunk > WASMKIT_HTTP_MAX_BODY) {
            chunk = WASMKIT_HTTP_MAX_BODY - acc->len;
            acc->truncated = true;
        }
        if (acc->len + chunk > acc->cap) {
            size_t new_cap = acc->cap ? acc->cap * 2U : 2048U;
            while (new_cap < acc->len + chunk) {
                new_cap *= 2U;
            }
            if (new_cap > WASMKIT_HTTP_MAX_BODY) {
                new_cap = WASMKIT_HTTP_MAX_BODY;
            }
            uint8_t *nb = (uint8_t *)realloc(acc->buf, new_cap);
            if (!nb) {
                return ESP_ERR_NO_MEM;
            }
            acc->buf = nb;
            acc->cap = new_cap;
        }
        memcpy(acc->buf + acc->len, evt->data, chunk);
        acc->len += chunk;
    }
    return ESP_OK;
}

static wasmkit_http_slot_t *resolve_http(wasmkit_ctx_t *ctx, int32_t handle)
{
    if (!ctx || handle < 1 || handle > WASMKIT_MAX_HTTP_HANDLES) {
        return NULL;
    }
    wasmkit_http_slot_t *s = &ctx->http[handle - 1];
    return s->in_use ? s : NULL;
}

void wasmkit_http_cleanup(wasmkit_ctx_t *ctx)
{
    if (!ctx) {
        return;
    }
    for (int i = 0; i < WASMKIT_MAX_HTTP_HANDLES; i++) {
        if (ctx->http[i].in_use) {
            free(ctx->http[i].body);
            ctx->http[i].body = NULL;
            ctx->http[i].body_len = 0;
            ctx->http[i].status_code = 0;
            ctx->http[i].in_use = false;
        }
    }
}

/* esp_http.request(method, url_ptr, url_len, body_ptr, body_len, timeout_ms) -> handle (>0) or <0 */
static int host_http_request(void *hd, void *vm, const wasmz_val_t *p, size_t pc,
                             wasmz_val_t *results, size_t rc)
{
    wasmkit_ctx_t *ctx = (wasmkit_ctx_t *)hd;
    if (!ctx || pc != 6 || rc != 1) {
        WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    }
    if (!ctx->policy.allow_http) {
        WASMKIT_RET_I32(WASMKIT_ERR_DENIED);
    }

    int32_t method_i = p[0].of.i32;
    uint32_t url_ptr = (uint32_t)p[1].of.i32;
    int32_t url_len_i = p[2].of.i32;
    uint32_t req_ptr = (uint32_t)p[3].of.i32;
    int32_t req_len_i = p[4].of.i32;
    int32_t timeout_ms = p[5].of.i32;

    if (url_len_i <= 8 || url_len_i > 1024 || req_len_i < 0 || req_len_i > 16384) {
        WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    }

    esp_http_client_method_t method = HTTP_METHOD_GET;
    switch (method_i) {
        case 0: method = HTTP_METHOD_GET; break;
        case 1: method = HTTP_METHOD_POST; break;
        case 2: method = HTTP_METHOD_PUT; break;
        case 3: method = HTTP_METHOD_DELETE; break;
        default: WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    }

    char *url = (char *)malloc((size_t)url_len_i + 1U);
    if (!url) {
        WASMKIT_RET_I32(WASMKIT_ERR_IO);
    }
    if (wasmz_context_read_memory(vm, url_ptr, (size_t)url_len_i, (uint8_t *)url) != 0) {
        free(url);
        WASMKIT_RET_I32(WASMKIT_ERR_MEM_OOB);
    }
    url[url_len_i] = '\0';

    if (strncmp(url, "http://", 7) != 0 && strncmp(url, "https://", 8) != 0) {
        free(url);
        WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    }

    if (wasmkit_is_qemu()) {
        free(url);
        WASMKIT_RET_I32(WASMKIT_ERR_UNSUPPORTED);
    }

    char *req_body = NULL;
    if (req_len_i > 0) {
        req_body = (char *)malloc((size_t)req_len_i);
        if (!req_body) {
            free(url);
            WASMKIT_RET_I32(WASMKIT_ERR_IO);
        }
        if (wasmz_context_read_memory(vm, req_ptr, (size_t)req_len_i, (uint8_t *)req_body) != 0) {
            free(req_body);
            free(url);
            WASMKIT_RET_I32(WASMKIT_ERR_MEM_OOB);
        }
    }

    int slot_idx = -1;
    for (int i = 0; i < WASMKIT_MAX_HTTP_HANDLES; i++) {
        if (!ctx->http[i].in_use) {
            slot_idx = i;
            break;
        }
    }
    if (slot_idx < 0) {
        free(req_body);
        free(url);
        WASMKIT_RET_I32(WASMKIT_ERR_NO_HANDLE);
    }

    if (timeout_ms <= 0) {
        timeout_ms = 10000;
    } else if (timeout_ms < 500) {
        timeout_ms = 500;
    } else if (timeout_ms > 30000) {
        timeout_ms = 30000;
    }

    http_rx_acc_t acc = {0};
    esp_http_client_config_t cfg = {
        .url = url,
        .method = method,
        .timeout_ms = timeout_ms,
        .event_handler = http_event_cb,
        .user_data = &acc,
        .crt_bundle_attach = esp_crt_bundle_attach,
        .buffer_size = 2048,
        .buffer_size_tx = 1024,
    };

    esp_http_client_handle_t client = esp_http_client_init(&cfg);
    if (!client) {
        free(req_body);
        free(url);
        WASMKIT_RET_I32(WASMKIT_ERR_IO);
    }

    esp_http_client_set_header(client, "User-Agent", "wasmz-esp32/1.0");
    if (req_body && req_len_i > 0) {
        esp_http_client_set_post_field(client, req_body, req_len_i);
    }

    esp_err_t err = esp_http_client_perform(client);
    int status = esp_http_client_get_status_code(client);
    esp_http_client_cleanup(client);
    free(req_body);
    free(url);

    if (err != ESP_OK) {
        ESP_LOGW(TAG, "http perform failed: %s", esp_err_to_name(err));
        free(acc.buf);
        WASMKIT_RET_I32(err == ESP_ERR_TIMEOUT ? WASMKIT_ERR_TIMEOUT : WASMKIT_ERR_IO);
    }

    ctx->http[slot_idx].in_use = true;
    ctx->http[slot_idx].status_code = status;
    ctx->http[slot_idx].body = acc.buf;
    ctx->http[slot_idx].body_len = acc.len;
    WASMKIT_RET_I32(slot_idx + 1);
}

static int host_http_status_code(void *hd, void *vm, const wasmz_val_t *p, size_t pc,
                                 wasmz_val_t *results, size_t rc)
{
    (void)vm;
    wasmkit_ctx_t *ctx = (wasmkit_ctx_t *)hd;
    if (!ctx || pc != 1 || rc != 1) WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    wasmkit_http_slot_t *s = resolve_http(ctx, p[0].of.i32);
    if (!s) WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    WASMKIT_RET_I32(s->status_code);
}

static int host_http_body_len(void *hd, void *vm, const wasmz_val_t *p, size_t pc,
                              wasmz_val_t *results, size_t rc)
{
    (void)vm;
    wasmkit_ctx_t *ctx = (wasmkit_ctx_t *)hd;
    if (!ctx || pc != 1 || rc != 1) WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    wasmkit_http_slot_t *s = resolve_http(ctx, p[0].of.i32);
    if (!s) WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    WASMKIT_RET_I32((int32_t)s->body_len);
}

static int host_http_body_read(void *hd, void *vm, const wasmz_val_t *p, size_t pc,
                               wasmz_val_t *results, size_t rc)
{
    wasmkit_ctx_t *ctx = (wasmkit_ctx_t *)hd;
    if (!ctx || pc != 4 || rc != 1) WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    wasmkit_http_slot_t *s = resolve_http(ctx, p[0].of.i32);
    if (!s) WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);

    int32_t off_i = p[1].of.i32;
    uint32_t dst_ptr = (uint32_t)p[2].of.i32;
    int32_t cap_i = p[3].of.i32;
    if (off_i < 0 || cap_i < 0) WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);

    size_t off = (size_t)off_i;
    if (off >= s->body_len || cap_i == 0 || !s->body) {
        WASMKIT_RET_I32(0);
    }
    size_t n = s->body_len - off;
    if (n > (size_t)cap_i) {
        n = (size_t)cap_i;
    }
    if (wasmz_context_write_memory(vm, dst_ptr, s->body + off, n) != 0) {
        WASMKIT_RET_I32(WASMKIT_ERR_MEM_OOB);
    }
    WASMKIT_RET_I32((int32_t)n);
}

static int host_http_close(void *hd, void *vm, const wasmz_val_t *p, size_t pc,
                           wasmz_val_t *results, size_t rc)
{
    (void)vm;
    wasmkit_ctx_t *ctx = (wasmkit_ctx_t *)hd;
    if (!ctx || pc != 1 || rc != 1) WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    wasmkit_http_slot_t *s = resolve_http(ctx, p[0].of.i32);
    if (!s) WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    free(s->body);
    s->body = NULL;
    s->body_len = 0;
    s->status_code = 0;
    s->in_use = false;
    WASMKIT_RET_I32(WASMKIT_OK);
}

wasmz_error_t *wasmkit_register_http(wasmz_linker_t *linker, wasmkit_ctx_t *ctx)
{
    static const char *MOD = "esp_http";
    static const wasmz_val_kind_t k_i32[6] = {
        WASMZ_VAL_I32, WASMZ_VAL_I32, WASMZ_VAL_I32,
        WASMZ_VAL_I32, WASMZ_VAL_I32, WASMZ_VAL_I32,
    };

    wasmz_error_t *err = NULL;
    if ((err = wasmz_linker_define_func(linker, MOD, "request",     k_i32, 6, k_i32, 1, host_http_request,     ctx)) != NULL) return err;
    if ((err = wasmz_linker_define_func(linker, MOD, "status_code", k_i32, 1, k_i32, 1, host_http_status_code, ctx)) != NULL) return err;
    if ((err = wasmz_linker_define_func(linker, MOD, "body_len",    k_i32, 1, k_i32, 1, host_http_body_len,    ctx)) != NULL) return err;
    if ((err = wasmz_linker_define_func(linker, MOD, "body_read",   k_i32, 4, k_i32, 1, host_http_body_read,   ctx)) != NULL) return err;
    if ((err = wasmz_linker_define_func(linker, MOD, "close",       k_i32, 1, k_i32, 1, host_http_close,       ctx)) != NULL) return err;
    return NULL;
}
