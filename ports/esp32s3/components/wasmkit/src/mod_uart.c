#include "driver/uart.h"
#include "wasmkit_priv.h"

static wasmkit_uart_slot_t *get_uart_slot(wasmkit_ctx_t *ctx, int32_t handle)
{
    if (!ctx || handle < 1 || handle > WASMKIT_MAX_UART_HANDLES) {
        return NULL;
    }
    wasmkit_uart_slot_t *u = &ctx->uarts[handle - 1];
    return u->in_use ? u : NULL;
}

static void close_uart_slot(wasmkit_uart_slot_t *u)
{
    if (!u->in_use) {
        return;
    }
    if (uart_is_driver_installed(u->port)) {
        uart_driver_delete(u->port);
    }
    u->in_use = false;
}

static int host_uart_open(void *host_data, void *vm_ctx, const wasmz_val_t *params,
                          size_t param_count, wasmz_val_t *results, size_t result_count)
{
    (void)vm_ctx;
    wasmkit_ctx_t *ctx = (wasmkit_ctx_t *)host_data;
    if (!ctx || param_count != 4 || result_count != 1) {
        WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    }

    int32_t port = params[0].of.i32;
    int32_t tx = params[1].of.i32;
    int32_t rx = params[2].of.i32;
    int32_t baud = params[3].of.i32;

    if (port == 0) {
        WASMKIT_RET_I32(WASMKIT_ERR_DENIED); /* UART0 is reserved for console */
    }
    if (port < 1 || port > 2 || baud <= 0) {
        WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    }
    if ((tx != -1 && !wasmkit_pin_allowed(ctx, tx)) ||
        (rx != -1 && !wasmkit_pin_allowed(ctx, rx))) {
        WASMKIT_RET_I32(WASMKIT_ERR_DENIED);
    }

    int idx = -1;
    for (int i = 0; i < WASMKIT_MAX_UART_HANDLES; i++) {
        if (!ctx->uarts[i].in_use) {
            idx = i;
            break;
        }
    }
    if (idx < 0) {
        WASMKIT_RET_I32(WASMKIT_ERR_NO_HANDLE);
    }

    uart_port_t up = (uart_port_t)port;
    uart_config_t ucfg = {
        .baud_rate = baud,
        .data_bits = UART_DATA_8_BITS,
        .parity = UART_PARITY_DISABLE,
        .stop_bits = UART_STOP_BITS_1,
        .flow_ctrl = UART_HW_FLOWCTRL_DISABLE,
        .source_clk = UART_SCLK_DEFAULT,
    };
    if (uart_driver_install(up, 1024, 0, 0, NULL, 0) != ESP_OK) {
        WASMKIT_RET_I32(WASMKIT_ERR_IO);
    }
    if (uart_param_config(up, &ucfg) != ESP_OK ||
        uart_set_pin(up, tx, rx, UART_PIN_NO_CHANGE, UART_PIN_NO_CHANGE) != ESP_OK) {
        uart_driver_delete(up);
        WASMKIT_RET_I32(WASMKIT_ERR_IO);
    }

    ctx->uarts[idx].in_use = true;
    ctx->uarts[idx].port = up;
    WASMKIT_RET_I32(idx + 1);
}

static int host_uart_write(void *host_data, void *vm_ctx, const wasmz_val_t *params,
                           size_t param_count, wasmz_val_t *results, size_t result_count)
{
    wasmkit_ctx_t *ctx = (wasmkit_ctx_t *)host_data;
    if (param_count != 3 || result_count != 1) {
        WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    }
    wasmkit_uart_slot_t *u = get_uart_slot(ctx, params[0].of.i32);
    uint32_t ptr = (uint32_t)params[1].of.i32;
    int32_t len_i = params[2].of.i32;
    if (!u || len_i < 0) {
        WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    }

    uint8_t chunk[256];
    uint32_t total = (uint32_t)len_i;
    uint32_t off = 0;
    while (off < total) {
        uint32_t n = total - off;
        if (n > sizeof(chunk)) n = sizeof(chunk);
        if (wasmz_context_read_memory(vm_ctx, ptr + off, n, chunk) != 0) {
            WASMKIT_RET_I32(WASMKIT_ERR_MEM_OOB);
        }
        int wrote = uart_write_bytes(u->port, chunk, n);
        if (wrote < 0) {
            WASMKIT_RET_I32(WASMKIT_ERR_IO);
        }
        off += (uint32_t)wrote;
        if ((uint32_t)wrote < n) break;
    }
    WASMKIT_RET_I32((int32_t)off);
}

static int host_uart_read(void *host_data, void *vm_ctx, const wasmz_val_t *params,
                          size_t param_count, wasmz_val_t *results, size_t result_count)
{
    wasmkit_ctx_t *ctx = (wasmkit_ctx_t *)host_data;
    if (param_count != 4 || result_count != 1) {
        WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    }
    wasmkit_uart_slot_t *u = get_uart_slot(ctx, params[0].of.i32);
    uint32_t ptr = (uint32_t)params[1].of.i32;
    int32_t cap_i = params[2].of.i32;
    int32_t timeout_ms = params[3].of.i32;
    if (!u || cap_i < 0 || timeout_ms < 0) {
        WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    }
    if (cap_i == 0) {
        WASMKIT_RET_I32(0);
    }

    uint8_t chunk[256];
    uint32_t want = (uint32_t)cap_i;
    if (want > sizeof(chunk)) want = sizeof(chunk);
    int got = uart_read_bytes(u->port, chunk, want, pdMS_TO_TICKS((uint32_t)timeout_ms));
    if (got < 0) {
        WASMKIT_RET_I32(WASMKIT_ERR_IO);
    }
    if (got > 0 && wasmz_context_write_memory(vm_ctx, ptr, chunk, (size_t)got) != 0) {
        WASMKIT_RET_I32(WASMKIT_ERR_MEM_OOB);
    }
    WASMKIT_RET_I32(got);
}

static int host_uart_close(void *host_data, void *vm_ctx, const wasmz_val_t *params,
                           size_t param_count, wasmz_val_t *results, size_t result_count)
{
    (void)vm_ctx;
    wasmkit_ctx_t *ctx = (wasmkit_ctx_t *)host_data;
    if (param_count != 1 || result_count != 1) {
        WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    }
    wasmkit_uart_slot_t *u = get_uart_slot(ctx, params[0].of.i32);
    if (!u) {
        WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    }
    close_uart_slot(u);
    WASMKIT_RET_I32(WASMKIT_OK);
}

void wasmkit_uart_cleanup(wasmkit_ctx_t *ctx)
{
    for (int i = 0; i < WASMKIT_MAX_UART_HANDLES; i++) {
        close_uart_slot(&ctx->uarts[i]);
    }
}

wasmz_error_t *wasmkit_register_uart(wasmz_linker_t *linker, wasmkit_ctx_t *ctx)
{
    static const char *MOD = "esp_uart";
    static const wasmz_val_kind_t one_i32[1] = { WASMZ_VAL_I32 };
    static const wasmz_val_kind_t three_i32[3] = { WASMZ_VAL_I32, WASMZ_VAL_I32, WASMZ_VAL_I32 };
    static const wasmz_val_kind_t four_i32[4] = {
        WASMZ_VAL_I32, WASMZ_VAL_I32, WASMZ_VAL_I32, WASMZ_VAL_I32
    };

    wasmz_error_t *err = NULL;
    if ((err = wasmz_linker_define_func(linker, MOD, "open",  four_i32,  4, one_i32, 1, host_uart_open,  ctx)) != NULL) return err;
    if ((err = wasmz_linker_define_func(linker, MOD, "write", three_i32, 3, one_i32, 1, host_uart_write, ctx)) != NULL) return err;
    if ((err = wasmz_linker_define_func(linker, MOD, "read",  four_i32,  4, one_i32, 1, host_uart_read,  ctx)) != NULL) return err;
    if ((err = wasmz_linker_define_func(linker, MOD, "close", one_i32,   1, one_i32, 1, host_uart_close, ctx)) != NULL) return err;
    return NULL;
}
