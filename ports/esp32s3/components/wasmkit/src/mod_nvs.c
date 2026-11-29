#include <stdlib.h>
#include "nvs.h"
#include "nvs_flash.h"
#include "wasmkit_priv.h"

#define NVS_MAX_NAME_LEN 15
#define NVS_MAX_BLOB_LEN 4096

static bool s_nvs_inited = false;

static int ensure_nvs_flash(void)
{
    if (s_nvs_inited) {
        return WASMKIT_OK;
    }
    esp_err_t err = nvs_flash_init();
    if (err == ESP_ERR_NVS_NO_FREE_PAGES || err == ESP_ERR_NVS_NEW_VERSION_FOUND) {
        if (nvs_flash_erase() != ESP_OK) {
            return WASMKIT_ERR_IO;
        }
        err = nvs_flash_init();
    }
    if (err != ESP_OK) {
        return WASMKIT_ERR_IO;
    }
    s_nvs_inited = true;
    return WASMKIT_OK;
}

static wasmkit_nvs_slot_t *get_nvs_slot(wasmkit_ctx_t *ctx, int32_t handle)
{
    if (!ctx || handle < 1 || handle > WASMKIT_MAX_NVS_HANDLES) {
        return NULL;
    }
    wasmkit_nvs_slot_t *s = &ctx->nvs[handle - 1];
    return s->in_use ? s : NULL;
}

static int read_guest_name(void *vm_ctx, uint32_t ptr, int32_t len, char out[NVS_MAX_NAME_LEN + 1])
{
    if (len <= 0 || len > NVS_MAX_NAME_LEN) {
        return WASMKIT_ERR_INVALID_ARG;
    }
    if (wasmz_context_read_memory(vm_ctx, ptr, (size_t)len, (uint8_t *)out) != 0) {
        return WASMKIT_ERR_MEM_OOB;
    }
    out[len] = '\0';
    return WASMKIT_OK;
}

static int host_nvs_open(void *host_data, void *vm_ctx, const wasmz_val_t *params,
                         size_t param_count, wasmz_val_t *results, size_t result_count)
{
    wasmkit_ctx_t *ctx = (wasmkit_ctx_t *)host_data;
    if (!ctx || param_count != 3 || result_count != 1) {
        WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    }

    char ns[NVS_MAX_NAME_LEN + 1];
    int rc = read_guest_name(vm_ctx, (uint32_t)params[0].of.i32, params[1].of.i32, ns);
    if (rc != WASMKIT_OK) {
        WASMKIT_RET_I32(rc);
    }
    int32_t ro = params[2].of.i32;

    if (ensure_nvs_flash() != WASMKIT_OK) {
        WASMKIT_RET_I32(WASMKIT_ERR_IO);
    }

    int idx = -1;
    for (int i = 0; i < WASMKIT_MAX_NVS_HANDLES; i++) {
        if (!ctx->nvs[i].in_use) {
            idx = i;
            break;
        }
    }
    if (idx < 0) {
        WASMKIT_RET_I32(WASMKIT_ERR_NO_HANDLE);
    }

    nvs_handle_t h = 0;
    esp_err_t err = nvs_open(ns, ro ? NVS_READONLY : NVS_READWRITE, &h);
    if (err == ESP_ERR_NVS_NOT_FOUND) WASMKIT_RET_I32(WASMKIT_ERR_NOT_FOUND);
    if (err != ESP_OK) WASMKIT_RET_I32(WASMKIT_ERR_IO);

    ctx->nvs[idx].in_use = true;
    ctx->nvs[idx].handle = h;
    WASMKIT_RET_I32(idx + 1);
}

static int host_nvs_get_i32(void *host_data, void *vm_ctx, const wasmz_val_t *params,
                            size_t param_count, wasmz_val_t *results, size_t result_count)
{
    wasmkit_ctx_t *ctx = (wasmkit_ctx_t *)host_data;
    if (param_count != 4 || result_count != 1) {
        WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    }
    wasmkit_nvs_slot_t *s = get_nvs_slot(ctx, params[0].of.i32);
    if (!s) WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);

    char key[NVS_MAX_NAME_LEN + 1];
    int rc = read_guest_name(vm_ctx, (uint32_t)params[1].of.i32, params[2].of.i32, key);
    if (rc != WASMKIT_OK) WASMKIT_RET_I32(rc);

    int32_t val = 0;
    esp_err_t err = nvs_get_i32(s->handle, key, &val);
    if (err == ESP_ERR_NVS_NOT_FOUND) WASMKIT_RET_I32(WASMKIT_ERR_NOT_FOUND);
    if (err != ESP_OK) WASMKIT_RET_I32(WASMKIT_ERR_IO);

    if (wasmkit_write_i32(vm_ctx, (uint32_t)params[3].of.i32, val) != 0) {
        WASMKIT_RET_I32(WASMKIT_ERR_MEM_OOB);
    }
    WASMKIT_RET_I32(WASMKIT_OK);
}

static int host_nvs_set_i32(void *host_data, void *vm_ctx, const wasmz_val_t *params,
                            size_t param_count, wasmz_val_t *results, size_t result_count)
{
    wasmkit_ctx_t *ctx = (wasmkit_ctx_t *)host_data;
    if (param_count != 4 || result_count != 1) {
        WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    }
    wasmkit_nvs_slot_t *s = get_nvs_slot(ctx, params[0].of.i32);
    if (!s) WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);

    char key[NVS_MAX_NAME_LEN + 1];
    int rc = read_guest_name(vm_ctx, (uint32_t)params[1].of.i32, params[2].of.i32, key);
    if (rc != WASMKIT_OK) WASMKIT_RET_I32(rc);

    if (nvs_set_i32(s->handle, key, params[3].of.i32) != ESP_OK) {
        WASMKIT_RET_I32(WASMKIT_ERR_IO);
    }
    WASMKIT_RET_I32(WASMKIT_OK);
}

static int host_nvs_get_blob(void *host_data, void *vm_ctx, const wasmz_val_t *params,
                             size_t param_count, wasmz_val_t *results, size_t result_count)
{
    wasmkit_ctx_t *ctx = (wasmkit_ctx_t *)host_data;
    if (param_count != 5 || result_count != 1) {
        WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    }
    wasmkit_nvs_slot_t *s = get_nvs_slot(ctx, params[0].of.i32);
    uint32_t out_ptr = (uint32_t)params[3].of.i32;
    int32_t cap = params[4].of.i32;
    if (!s || cap <= 0 || cap > NVS_MAX_BLOB_LEN) {
        WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    }

    char key[NVS_MAX_NAME_LEN + 1];
    int rc = read_guest_name(vm_ctx, (uint32_t)params[1].of.i32, params[2].of.i32, key);
    if (rc != WASMKIT_OK) WASMKIT_RET_I32(rc);

    uint8_t stack_buf[128];
    uint8_t *buf = ((size_t)cap <= sizeof(stack_buf)) ? stack_buf : (uint8_t *)malloc((size_t)cap);
    if (!buf) WASMKIT_RET_I32(WASMKIT_ERR_IO);

    size_t len = (size_t)cap;
    esp_err_t err = nvs_get_blob(s->handle, key, buf, &len);
    int ret = WASMKIT_OK;
    if (err == ESP_ERR_NVS_NOT_FOUND) ret = WASMKIT_ERR_NOT_FOUND;
    else if (err != ESP_OK) ret = WASMKIT_ERR_IO;
    else if (wasmz_context_write_memory(vm_ctx, out_ptr, buf, len) != 0) ret = WASMKIT_ERR_MEM_OOB;
    else ret = (int32_t)len;

    if (buf != stack_buf) free(buf);
    WASMKIT_RET_I32(ret);
}

static int host_nvs_set_blob(void *host_data, void *vm_ctx, const wasmz_val_t *params,
                             size_t param_count, wasmz_val_t *results, size_t result_count)
{
    wasmkit_ctx_t *ctx = (wasmkit_ctx_t *)host_data;
    if (param_count != 5 || result_count != 1) {
        WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    }
    wasmkit_nvs_slot_t *s = get_nvs_slot(ctx, params[0].of.i32);
    uint32_t ptr = (uint32_t)params[3].of.i32;
    int32_t len = params[4].of.i32;
    if (!s || len <= 0 || len > NVS_MAX_BLOB_LEN) {
        WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    }

    char key[NVS_MAX_NAME_LEN + 1];
    int rc = read_guest_name(vm_ctx, (uint32_t)params[1].of.i32, params[2].of.i32, key);
    if (rc != WASMKIT_OK) WASMKIT_RET_I32(rc);

    uint8_t stack_buf[128];
    uint8_t *buf = ((size_t)len <= sizeof(stack_buf)) ? stack_buf : (uint8_t *)malloc((size_t)len);
    if (!buf) WASMKIT_RET_I32(WASMKIT_ERR_IO);

    int ret = WASMKIT_OK;
    if (wasmz_context_read_memory(vm_ctx, ptr, (size_t)len, buf) != 0) {
        ret = WASMKIT_ERR_MEM_OOB;
    } else if (nvs_set_blob(s->handle, key, buf, (size_t)len) != ESP_OK) {
        ret = WASMKIT_ERR_IO;
    }
    if (buf != stack_buf) free(buf);
    WASMKIT_RET_I32(ret);
}

static int host_nvs_erase_key(void *host_data, void *vm_ctx, const wasmz_val_t *params,
                              size_t param_count, wasmz_val_t *results, size_t result_count)
{
    wasmkit_ctx_t *ctx = (wasmkit_ctx_t *)host_data;
    if (param_count != 3 || result_count != 1) {
        WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    }
    wasmkit_nvs_slot_t *s = get_nvs_slot(ctx, params[0].of.i32);
    if (!s) WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);

    char key[NVS_MAX_NAME_LEN + 1];
    int rc = read_guest_name(vm_ctx, (uint32_t)params[1].of.i32, params[2].of.i32, key);
    if (rc != WASMKIT_OK) WASMKIT_RET_I32(rc);

    esp_err_t err = nvs_erase_key(s->handle, key);
    if (err == ESP_ERR_NVS_NOT_FOUND) WASMKIT_RET_I32(WASMKIT_ERR_NOT_FOUND);
    if (err != ESP_OK) WASMKIT_RET_I32(WASMKIT_ERR_IO);
    WASMKIT_RET_I32(WASMKIT_OK);
}

static int host_nvs_commit(void *host_data, void *vm_ctx, const wasmz_val_t *params,
                           size_t param_count, wasmz_val_t *results, size_t result_count)
{
    (void)vm_ctx;
    wasmkit_ctx_t *ctx = (wasmkit_ctx_t *)host_data;
    if (param_count != 1 || result_count != 1) {
        WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    }
    wasmkit_nvs_slot_t *s = get_nvs_slot(ctx, params[0].of.i32);
    if (!s) WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    WASMKIT_RET_I32((nvs_commit(s->handle) == ESP_OK) ? WASMKIT_OK : WASMKIT_ERR_IO);
}

static int host_nvs_close(void *host_data, void *vm_ctx, const wasmz_val_t *params,
                          size_t param_count, wasmz_val_t *results, size_t result_count)
{
    (void)vm_ctx;
    wasmkit_ctx_t *ctx = (wasmkit_ctx_t *)host_data;
    if (param_count != 1 || result_count != 1) {
        WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    }
    wasmkit_nvs_slot_t *s = get_nvs_slot(ctx, params[0].of.i32);
    if (!s) WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    nvs_close(s->handle);
    s->in_use = false;
    WASMKIT_RET_I32(WASMKIT_OK);
}

void wasmkit_nvs_cleanup(wasmkit_ctx_t *ctx)
{
    for (int i = 0; i < WASMKIT_MAX_NVS_HANDLES; i++) {
        if (ctx->nvs[i].in_use) {
            nvs_close(ctx->nvs[i].handle);
            ctx->nvs[i].in_use = false;
        }
    }
}

wasmz_error_t *wasmkit_register_nvs(wasmz_linker_t *linker, wasmkit_ctx_t *ctx)
{
    static const char *MOD = "esp_nvs";
    static const wasmz_val_kind_t one_i32[1]   = { WASMZ_VAL_I32 };
    static const wasmz_val_kind_t three_i32[3] = { WASMZ_VAL_I32, WASMZ_VAL_I32, WASMZ_VAL_I32 };
    static const wasmz_val_kind_t four_i32[4]  = { WASMZ_VAL_I32, WASMZ_VAL_I32, WASMZ_VAL_I32, WASMZ_VAL_I32 };
    static const wasmz_val_kind_t five_i32[5]  = {
        WASMZ_VAL_I32, WASMZ_VAL_I32, WASMZ_VAL_I32, WASMZ_VAL_I32, WASMZ_VAL_I32
    };

    wasmz_error_t *err = NULL;
    if ((err = wasmz_linker_define_func(linker, MOD, "open",      three_i32, 3, one_i32, 1, host_nvs_open,      ctx)) != NULL) return err;
    if ((err = wasmz_linker_define_func(linker, MOD, "get_i32",   four_i32,  4, one_i32, 1, host_nvs_get_i32,   ctx)) != NULL) return err;
    if ((err = wasmz_linker_define_func(linker, MOD, "set_i32",   four_i32,  4, one_i32, 1, host_nvs_set_i32,   ctx)) != NULL) return err;
    if ((err = wasmz_linker_define_func(linker, MOD, "get_blob",  five_i32,  5, one_i32, 1, host_nvs_get_blob,  ctx)) != NULL) return err;
    if ((err = wasmz_linker_define_func(linker, MOD, "set_blob",  five_i32,  5, one_i32, 1, host_nvs_set_blob,  ctx)) != NULL) return err;
    if ((err = wasmz_linker_define_func(linker, MOD, "erase_key", three_i32, 3, one_i32, 1, host_nvs_erase_key, ctx)) != NULL) return err;
    if ((err = wasmz_linker_define_func(linker, MOD, "commit",    one_i32,   1, one_i32, 1, host_nvs_commit,    ctx)) != NULL) return err;
    if ((err = wasmz_linker_define_func(linker, MOD, "close",     one_i32,   1, one_i32, 1, host_nvs_close,     ctx)) != NULL) return err;
    return NULL;
}
