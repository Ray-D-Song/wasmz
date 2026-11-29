#include <stdlib.h>
#include "driver/i2c_master.h"
#include "wasmkit_priv.h"

#define I2C_MAX_XFER 4096

static wasmkit_i2c_bus_t *get_i2c_bus(wasmkit_ctx_t *ctx, int32_t handle)
{
    if (!ctx || handle < 1 || handle > WASMKIT_MAX_I2C_BUSES) {
        return NULL;
    }
    wasmkit_i2c_bus_t *b = &ctx->i2c_buses[handle - 1];
    return b->in_use ? b : NULL;
}

static wasmkit_i2c_dev_t *get_i2c_dev(wasmkit_ctx_t *ctx, int32_t handle)
{
    if (!ctx || handle < 1 || handle > WASMKIT_MAX_I2C_DEVS) {
        return NULL;
    }
    wasmkit_i2c_dev_t *d = &ctx->i2c_devs[handle - 1];
    return d->in_use ? d : NULL;
}

static void close_i2c_dev_slot(wasmkit_ctx_t *ctx, wasmkit_i2c_dev_t *d)
{
    if (!d->in_use) {
        return;
    }
    if (d->handle) {
        i2c_master_bus_rm_device(d->handle);
        d->handle = NULL;
    }
    if (d->bus_idx >= 0 && d->bus_idx < WASMKIT_MAX_I2C_BUSES &&
        ctx->i2c_buses[d->bus_idx].dev_refs > 0) {
        ctx->i2c_buses[d->bus_idx].dev_refs--;
    }
    d->in_use = false;
}

static void close_i2c_bus_slot(wasmkit_i2c_bus_t *b)
{
    if (!b->in_use) {
        return;
    }
    if (b->handle) {
        i2c_del_master_bus(b->handle);
        b->handle = NULL;
    }
    b->dev_refs = 0;
    b->in_use = false;
}

static int host_i2c_bus_open(void *host_data, void *vm_ctx, const wasmz_val_t *params,
                             size_t param_count, wasmz_val_t *results, size_t result_count)
{
    (void)vm_ctx;
    wasmkit_ctx_t *ctx = (wasmkit_ctx_t *)host_data;
    if (!ctx || param_count != 4 || result_count != 1) {
        WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    }

    int32_t port = params[0].of.i32;
    int32_t sda = params[1].of.i32;
    int32_t scl = params[2].of.i32;
    int32_t glitch = params[3].of.i32;

    if (port < 0 || port >= WASMKIT_MAX_I2C_BUSES || sda == scl || glitch < 0 || glitch > 15) {
        WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    }
    if (!wasmkit_pin_allowed(ctx, sda) || !wasmkit_pin_allowed(ctx, scl)) {
        WASMKIT_RET_I32(WASMKIT_ERR_DENIED);
    }

    int idx = -1;
    for (int i = 0; i < WASMKIT_MAX_I2C_BUSES; i++) {
        if (!ctx->i2c_buses[i].in_use) {
            idx = i;
            break;
        }
    }
    if (idx < 0) {
        WASMKIT_RET_I32(WASMKIT_ERR_NO_HANDLE);
    }

    i2c_master_bus_config_t cfg = {
        .i2c_port = (i2c_port_num_t)port,
        .sda_io_num = (gpio_num_t)sda,
        .scl_io_num = (gpio_num_t)scl,
        .clk_source = I2C_CLK_SRC_DEFAULT,
        .glitch_ignore_cnt = (uint8_t)glitch,
        .flags = { .enable_internal_pullup = true },
    };
    i2c_master_bus_handle_t h = NULL;
    if (i2c_new_master_bus(&cfg, &h) != ESP_OK) {
        WASMKIT_RET_I32(WASMKIT_ERR_IO);
    }

    ctx->i2c_buses[idx].in_use = true;
    ctx->i2c_buses[idx].port = (i2c_port_num_t)port;
    ctx->i2c_buses[idx].handle = h;
    ctx->i2c_buses[idx].dev_refs = 0;
    WASMKIT_RET_I32(idx + 1);
}

static int host_i2c_probe(void *host_data, void *vm_ctx, const wasmz_val_t *params,
                          size_t param_count, wasmz_val_t *results, size_t result_count)
{
    (void)vm_ctx;
    wasmkit_ctx_t *ctx = (wasmkit_ctx_t *)host_data;
    if (param_count != 3 || result_count != 1) {
        WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    }
    wasmkit_i2c_bus_t *b = get_i2c_bus(ctx, params[0].of.i32);
    int32_t addr = params[1].of.i32;
    int32_t timeout_ms = params[2].of.i32;
    if (!b || addr < 0 || addr > 0x7F || timeout_ms < 0) {
        WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    }

    esp_err_t err = i2c_master_probe(b->handle, (uint16_t)addr, timeout_ms);
    if (err == ESP_OK) WASMKIT_RET_I32(1);
    if (err == ESP_ERR_NOT_FOUND) WASMKIT_RET_I32(0);
    if (err == ESP_ERR_TIMEOUT) WASMKIT_RET_I32(WASMKIT_ERR_TIMEOUT);
    WASMKIT_RET_I32(WASMKIT_ERR_IO);
}

static int host_i2c_dev_add(void *host_data, void *vm_ctx, const wasmz_val_t *params,
                            size_t param_count, wasmz_val_t *results, size_t result_count)
{
    (void)vm_ctx;
    wasmkit_ctx_t *ctx = (wasmkit_ctx_t *)host_data;
    if (param_count != 3 || result_count != 1) {
        WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    }
    int32_t bus_h = params[0].of.i32;
    wasmkit_i2c_bus_t *b = get_i2c_bus(ctx, bus_h);
    int32_t addr = params[1].of.i32;
    int32_t freq_hz = params[2].of.i32;
    if (!b || addr < 0 || addr > 0x7F || freq_hz <= 0) {
        WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    }

    int idx = -1;
    for (int i = 0; i < WASMKIT_MAX_I2C_DEVS; i++) {
        if (!ctx->i2c_devs[i].in_use) {
            idx = i;
            break;
        }
    }
    if (idx < 0) {
        WASMKIT_RET_I32(WASMKIT_ERR_NO_HANDLE);
    }

    i2c_device_config_t dcfg = {
        .dev_addr_length = I2C_ADDR_BIT_LEN_7,
        .device_address = (uint16_t)addr,
        .scl_speed_hz = (uint32_t)freq_hz,
    };
    i2c_master_dev_handle_t dh = NULL;
    if (i2c_master_bus_add_device(b->handle, &dcfg, &dh) != ESP_OK) {
        WASMKIT_RET_I32(WASMKIT_ERR_IO);
    }

    ctx->i2c_devs[idx].in_use = true;
    ctx->i2c_devs[idx].bus_idx = bus_h - 1;
    ctx->i2c_devs[idx].handle = dh;
    b->dev_refs++;
    WASMKIT_RET_I32(idx + 1);
}

static int host_i2c_write(void *host_data, void *vm_ctx, const wasmz_val_t *params,
                          size_t param_count, wasmz_val_t *results, size_t result_count)
{
    wasmkit_ctx_t *ctx = (wasmkit_ctx_t *)host_data;
    if (param_count != 4 || result_count != 1) {
        WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    }
    wasmkit_i2c_dev_t *d = get_i2c_dev(ctx, params[0].of.i32);
    uint32_t ptr = (uint32_t)params[1].of.i32;
    int32_t len = params[2].of.i32;
    int32_t timeout_ms = params[3].of.i32;
    if (!d || len <= 0 || len > I2C_MAX_XFER || timeout_ms < 0) {
        WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    }

    uint8_t stack_buf[128];
    uint8_t *buf = ((size_t)len <= sizeof(stack_buf)) ? stack_buf : (uint8_t *)malloc((size_t)len);
    if (!buf) {
        WASMKIT_RET_I32(WASMKIT_ERR_IO);
    }
    int rc = WASMKIT_OK;
    if (wasmz_context_read_memory(vm_ctx, ptr, (size_t)len, buf) != 0) {
        rc = WASMKIT_ERR_MEM_OOB;
    } else {
        esp_err_t err = i2c_master_transmit(d->handle, buf, (size_t)len, timeout_ms);
        if (err == ESP_ERR_TIMEOUT) rc = WASMKIT_ERR_TIMEOUT;
        else if (err != ESP_OK) rc = WASMKIT_ERR_IO;
    }
    if (buf != stack_buf) free(buf);
    WASMKIT_RET_I32(rc);
}

static int host_i2c_read(void *host_data, void *vm_ctx, const wasmz_val_t *params,
                         size_t param_count, wasmz_val_t *results, size_t result_count)
{
    wasmkit_ctx_t *ctx = (wasmkit_ctx_t *)host_data;
    if (param_count != 4 || result_count != 1) {
        WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    }
    wasmkit_i2c_dev_t *d = get_i2c_dev(ctx, params[0].of.i32);
    uint32_t ptr = (uint32_t)params[1].of.i32;
    int32_t len = params[2].of.i32;
    int32_t timeout_ms = params[3].of.i32;
    if (!d || len <= 0 || len > I2C_MAX_XFER || timeout_ms < 0) {
        WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    }

    uint8_t stack_buf[128];
    uint8_t *buf = ((size_t)len <= sizeof(stack_buf)) ? stack_buf : (uint8_t *)malloc((size_t)len);
    if (!buf) {
        WASMKIT_RET_I32(WASMKIT_ERR_IO);
    }
    int rc = WASMKIT_OK;
    esp_err_t err = i2c_master_receive(d->handle, buf, (size_t)len, timeout_ms);
    if (err == ESP_ERR_TIMEOUT) rc = WASMKIT_ERR_TIMEOUT;
    else if (err != ESP_OK) rc = WASMKIT_ERR_IO;
    else if (wasmz_context_write_memory(vm_ctx, ptr, buf, (size_t)len) != 0) rc = WASMKIT_ERR_MEM_OOB;
    if (buf != stack_buf) free(buf);
    WASMKIT_RET_I32(rc);
}

static int host_i2c_write_read(void *host_data, void *vm_ctx, const wasmz_val_t *params,
                               size_t param_count, wasmz_val_t *results, size_t result_count)
{
    wasmkit_ctx_t *ctx = (wasmkit_ctx_t *)host_data;
    if (param_count != 6 || result_count != 1) {
        WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    }
    wasmkit_i2c_dev_t *d = get_i2c_dev(ctx, params[0].of.i32);
    uint32_t wptr = (uint32_t)params[1].of.i32;
    int32_t wlen = params[2].of.i32;
    uint32_t rptr = (uint32_t)params[3].of.i32;
    int32_t rlen = params[4].of.i32;
    int32_t timeout_ms = params[5].of.i32;
    if (!d || wlen <= 0 || wlen > I2C_MAX_XFER || rlen <= 0 || rlen > I2C_MAX_XFER || timeout_ms < 0) {
        WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    }

    uint8_t wstack[64], rstack[64];
    uint8_t *wbuf = ((size_t)wlen <= sizeof(wstack)) ? wstack : (uint8_t *)malloc((size_t)wlen);
    uint8_t *rbuf = ((size_t)rlen <= sizeof(rstack)) ? rstack : (uint8_t *)malloc((size_t)rlen);
    if (!wbuf || !rbuf) {
        if (wbuf != wstack) free(wbuf);
        if (rbuf != rstack) free(rbuf);
        WASMKIT_RET_I32(WASMKIT_ERR_IO);
    }
    int rc = WASMKIT_OK;
    if (wasmz_context_read_memory(vm_ctx, wptr, (size_t)wlen, wbuf) != 0) {
        rc = WASMKIT_ERR_MEM_OOB;
    } else {
        esp_err_t err = i2c_master_transmit_receive(d->handle, wbuf, (size_t)wlen, rbuf, (size_t)rlen, timeout_ms);
        if (err == ESP_ERR_TIMEOUT) rc = WASMKIT_ERR_TIMEOUT;
        else if (err != ESP_OK) rc = WASMKIT_ERR_IO;
        else if (wasmz_context_write_memory(vm_ctx, rptr, rbuf, (size_t)rlen) != 0) rc = WASMKIT_ERR_MEM_OOB;
    }
    if (wbuf != wstack) free(wbuf);
    if (rbuf != rstack) free(rbuf);
    WASMKIT_RET_I32(rc);
}

static int host_i2c_dev_close(void *host_data, void *vm_ctx, const wasmz_val_t *params,
                              size_t param_count, wasmz_val_t *results, size_t result_count)
{
    (void)vm_ctx;
    wasmkit_ctx_t *ctx = (wasmkit_ctx_t *)host_data;
    if (param_count != 1 || result_count != 1) {
        WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    }
    wasmkit_i2c_dev_t *d = get_i2c_dev(ctx, params[0].of.i32);
    if (!d) {
        WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    }
    close_i2c_dev_slot(ctx, d);
    WASMKIT_RET_I32(WASMKIT_OK);
}

static int host_i2c_bus_close(void *host_data, void *vm_ctx, const wasmz_val_t *params,
                              size_t param_count, wasmz_val_t *results, size_t result_count)
{
    (void)vm_ctx;
    wasmkit_ctx_t *ctx = (wasmkit_ctx_t *)host_data;
    if (param_count != 1 || result_count != 1) {
        WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    }
    wasmkit_i2c_bus_t *b = get_i2c_bus(ctx, params[0].of.i32);
    if (!b || b->dev_refs > 0) {
        WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    }
    close_i2c_bus_slot(b);
    WASMKIT_RET_I32(WASMKIT_OK);
}

void wasmkit_i2c_cleanup(wasmkit_ctx_t *ctx)
{
    for (int i = 0; i < WASMKIT_MAX_I2C_DEVS; i++) {
        close_i2c_dev_slot(ctx, &ctx->i2c_devs[i]);
    }
    for (int i = 0; i < WASMKIT_MAX_I2C_BUSES; i++) {
        close_i2c_bus_slot(&ctx->i2c_buses[i]);
    }
}

wasmz_error_t *wasmkit_register_i2c(wasmz_linker_t *linker, wasmkit_ctx_t *ctx)
{
    static const char *MOD = "esp_i2c";
    static const wasmz_val_kind_t one_i32[1] = { WASMZ_VAL_I32 };
    static const wasmz_val_kind_t three_i32[3] = { WASMZ_VAL_I32, WASMZ_VAL_I32, WASMZ_VAL_I32 };
    static const wasmz_val_kind_t four_i32[4] = { WASMZ_VAL_I32, WASMZ_VAL_I32, WASMZ_VAL_I32, WASMZ_VAL_I32 };
    static const wasmz_val_kind_t six_i32[6] = {
        WASMZ_VAL_I32, WASMZ_VAL_I32, WASMZ_VAL_I32, WASMZ_VAL_I32, WASMZ_VAL_I32, WASMZ_VAL_I32
    };

    wasmz_error_t *err = NULL;
    if ((err = wasmz_linker_define_func(linker, MOD, "bus_open",   four_i32,  4, one_i32, 1, host_i2c_bus_open,   ctx)) != NULL) return err;
    if ((err = wasmz_linker_define_func(linker, MOD, "probe",      three_i32, 3, one_i32, 1, host_i2c_probe,      ctx)) != NULL) return err;
    if ((err = wasmz_linker_define_func(linker, MOD, "dev_add",    three_i32, 3, one_i32, 1, host_i2c_dev_add,    ctx)) != NULL) return err;
    if ((err = wasmz_linker_define_func(linker, MOD, "write",      four_i32,  4, one_i32, 1, host_i2c_write,      ctx)) != NULL) return err;
    if ((err = wasmz_linker_define_func(linker, MOD, "read",       four_i32,  4, one_i32, 1, host_i2c_read,       ctx)) != NULL) return err;
    if ((err = wasmz_linker_define_func(linker, MOD, "write_read", six_i32,   6, one_i32, 1, host_i2c_write_read, ctx)) != NULL) return err;
    if ((err = wasmz_linker_define_func(linker, MOD, "dev_close",  one_i32,   1, one_i32, 1, host_i2c_dev_close,  ctx)) != NULL) return err;
    if ((err = wasmz_linker_define_func(linker, MOD, "bus_close",  one_i32,   1, one_i32, 1, host_i2c_bus_close,  ctx)) != NULL) return err;
    return NULL;
}
