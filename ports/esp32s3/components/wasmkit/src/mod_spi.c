#include <string.h>
#include "driver/spi_master.h"
#include "esp_heap_caps.h"
#include "wasmkit_priv.h"

#define SPI_BUS_MIN_XFER 4096
#define SPI_BUS_MAX_XFER 32768

static wasmkit_spi_bus_t *get_spi_bus(wasmkit_ctx_t *ctx, int32_t handle)
{
    if (!ctx || handle < 1 || handle > WASMKIT_MAX_SPI_BUSES) {
        return NULL;
    }
    wasmkit_spi_bus_t *b = &ctx->spi_buses[handle - 1];
    return b->in_use ? b : NULL;
}

static wasmkit_spi_dev_t *get_spi_dev(wasmkit_ctx_t *ctx, int32_t handle)
{
    if (!ctx || handle < 1 || handle > WASMKIT_MAX_SPI_DEVS) {
        return NULL;
    }
    wasmkit_spi_dev_t *d = &ctx->spi_devs[handle - 1];
    return d->in_use ? d : NULL;
}

static void close_spi_dev_slot(wasmkit_ctx_t *ctx, wasmkit_spi_dev_t *d)
{
    if (!d->in_use) {
        return;
    }
    if (d->handle) {
        spi_bus_remove_device(d->handle);
        d->handle = NULL;
    }
    if (d->bus_idx >= 0 && d->bus_idx < WASMKIT_MAX_SPI_BUSES &&
        ctx->spi_buses[d->bus_idx].dev_refs > 0) {
        ctx->spi_buses[d->bus_idx].dev_refs--;
    }
    d->in_use = false;
}

static void close_spi_bus_slot(wasmkit_spi_bus_t *b)
{
    if (!b->in_use) {
        return;
    }
    spi_bus_free(b->host);
    heap_caps_free(b->dma_tx_buf);
    heap_caps_free(b->dma_rx_buf);
    b->dma_tx_buf = NULL;
    b->dma_rx_buf = NULL;
    b->dev_refs = 0;
    b->in_use = false;
}

static int host_spi_bus_open(void *host_data, void *vm_ctx, const wasmz_val_t *params,
                             size_t param_count, wasmz_val_t *results, size_t result_count)
{
    (void)vm_ctx;
    wasmkit_ctx_t *ctx = (wasmkit_ctx_t *)host_data;
    if (!ctx || param_count != 5 || result_count != 1) {
        WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    }

    int32_t host_num = params[0].of.i32;
    int32_t sclk = params[1].of.i32;
    int32_t mosi = params[2].of.i32;
    int32_t miso = params[3].of.i32;
    int32_t max_xfer = params[4].of.i32;

    spi_host_device_t host;
    if (host_num == 2) host = SPI2_HOST;
    else if (host_num == 3) host = SPI3_HOST;
    else WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);

    if (!wasmkit_pin_allowed(ctx, sclk) ||
        (mosi != -1 && !wasmkit_pin_allowed(ctx, mosi)) ||
        (miso != -1 && !wasmkit_pin_allowed(ctx, miso))) {
        WASMKIT_RET_I32(WASMKIT_ERR_DENIED);
    }

    if (max_xfer <= 0) max_xfer = SPI_BUS_MIN_XFER;
    if (max_xfer < SPI_BUS_MIN_XFER) max_xfer = SPI_BUS_MIN_XFER;
    if (max_xfer > SPI_BUS_MAX_XFER) max_xfer = SPI_BUS_MAX_XFER;

    int idx = -1;
    for (int i = 0; i < WASMKIT_MAX_SPI_BUSES; i++) {
        if (!ctx->spi_buses[i].in_use) {
            idx = i;
            break;
        }
    }
    if (idx < 0) {
        WASMKIT_RET_I32(WASMKIT_ERR_NO_HANDLE);
    }

    uint8_t *tx_dma = (uint8_t *)heap_caps_malloc((size_t)max_xfer, MALLOC_CAP_DMA | MALLOC_CAP_INTERNAL);
    if (!tx_dma) {
        WASMKIT_RET_I32(WASMKIT_ERR_IO);
    }

    spi_bus_config_t bcfg = {
        .mosi_io_num = mosi,
        .miso_io_num = miso,
        .sclk_io_num = sclk,
        .quadwp_io_num = -1,
        .quadhd_io_num = -1,
        .max_transfer_sz = max_xfer,
    };
    if (spi_bus_initialize(host, &bcfg, SPI_DMA_CH_AUTO) != ESP_OK) {
        heap_caps_free(tx_dma);
        WASMKIT_RET_I32(WASMKIT_ERR_IO);
    }

    ctx->spi_buses[idx].in_use = true;
    ctx->spi_buses[idx].host = host;
    ctx->spi_buses[idx].max_xfer_sz = max_xfer;
    ctx->spi_buses[idx].dev_refs = 0;
    ctx->spi_buses[idx].dma_tx_buf = tx_dma;
    ctx->spi_buses[idx].dma_rx_buf = NULL;
    WASMKIT_RET_I32(idx + 1);
}

static int host_spi_dev_add(void *host_data, void *vm_ctx, const wasmz_val_t *params,
                            size_t param_count, wasmz_val_t *results, size_t result_count)
{
    (void)vm_ctx;
    wasmkit_ctx_t *ctx = (wasmkit_ctx_t *)host_data;
    if (param_count != 4 || result_count != 1) {
        WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    }
    int32_t bus_h = params[0].of.i32;
    wasmkit_spi_bus_t *b = get_spi_bus(ctx, bus_h);
    int32_t cs_pin = params[1].of.i32;
    int32_t clock_hz = params[2].of.i32;
    int32_t mode = params[3].of.i32;
    if (!b || clock_hz <= 0 || mode < 0 || mode > 3) {
        WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    }
    if (cs_pin != -1 && !wasmkit_pin_allowed(ctx, cs_pin)) {
        WASMKIT_RET_I32(WASMKIT_ERR_DENIED);
    }

    int idx = -1;
    for (int i = 0; i < WASMKIT_MAX_SPI_DEVS; i++) {
        if (!ctx->spi_devs[i].in_use) {
            idx = i;
            break;
        }
    }
    if (idx < 0) {
        WASMKIT_RET_I32(WASMKIT_ERR_NO_HANDLE);
    }

    spi_device_interface_config_t dcfg = {
        .clock_speed_hz = clock_hz,
        .mode = (uint8_t)mode,
        .spics_io_num = cs_pin,
        .queue_size = 1,
    };
    spi_device_handle_t dh = NULL;
    if (spi_bus_add_device(b->host, &dcfg, &dh) != ESP_OK) {
        WASMKIT_RET_I32(WASMKIT_ERR_IO);
    }

    ctx->spi_devs[idx].in_use = true;
    ctx->spi_devs[idx].bus_idx = bus_h - 1;
    ctx->spi_devs[idx].cs_pin = cs_pin;
    ctx->spi_devs[idx].handle = dh;
    b->dev_refs++;
    WASMKIT_RET_I32(idx + 1);
}

static int host_spi_transfer(void *host_data, void *vm_ctx, const wasmz_val_t *params,
                             size_t param_count, wasmz_val_t *results, size_t result_count)
{
    wasmkit_ctx_t *ctx = (wasmkit_ctx_t *)host_data;
    if (param_count != 4 || result_count != 1) {
        WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    }
    wasmkit_spi_dev_t *d = get_spi_dev(ctx, params[0].of.i32);
    uint32_t tx_ptr = (uint32_t)params[1].of.i32;
    uint32_t rx_ptr = (uint32_t)params[2].of.i32;
    int32_t len_i = params[3].of.i32;
    if (!d || len_i < 0 || (len_i > 0 && tx_ptr == 0 && rx_ptr == 0)) {
        WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    }
    if (len_i == 0) {
        WASMKIT_RET_I32(WASMKIT_OK);
    }

    wasmkit_spi_bus_t *b = &ctx->spi_buses[d->bus_idx];
    if (rx_ptr != 0 && !b->dma_rx_buf) {
        b->dma_rx_buf = (uint8_t *)heap_caps_malloc((size_t)b->max_xfer_sz, MALLOC_CAP_DMA | MALLOC_CAP_INTERNAL);
        if (!b->dma_rx_buf) {
            WASMKIT_RET_I32(WASMKIT_ERR_IO);
        }
    }

    uint32_t total = (uint32_t)len_i;
    uint32_t off = 0;
    while (off < total) {
        uint32_t chunk = total - off;
        if (chunk > (uint32_t)b->max_xfer_sz) {
            chunk = (uint32_t)b->max_xfer_sz;
        }
        if (tx_ptr != 0 &&
            wasmz_context_read_memory(vm_ctx, tx_ptr + off, chunk, b->dma_tx_buf) != 0) {
            WASMKIT_RET_I32(WASMKIT_ERR_MEM_OOB);
        }

        /* QEMU -M esp32s3 does not complete GPSPI2/3 DMA/polling transactions. */
        if (wasmkit_is_qemu()) {
            WASMKIT_RET_I32(WASMKIT_ERR_UNSUPPORTED);
        }

        spi_transaction_t t;
        memset(&t, 0, sizeof(t));
        t.length = (size_t)chunk * 8U;
        t.tx_buffer = (tx_ptr != 0) ? b->dma_tx_buf : NULL;
        t.rx_buffer = (rx_ptr != 0) ? b->dma_rx_buf : NULL;

        esp_err_t err = (chunk <= 64U)
            ? spi_device_polling_transmit(d->handle, &t)
            : spi_device_transmit(d->handle, &t);
        if (err != ESP_OK) {
            WASMKIT_RET_I32(WASMKIT_ERR_IO);
        }

        if (rx_ptr != 0 &&
            wasmz_context_write_memory(vm_ctx, rx_ptr + off, b->dma_rx_buf, chunk) != 0) {
            WASMKIT_RET_I32(WASMKIT_ERR_MEM_OOB);
        }
        off += chunk;
    }

    WASMKIT_RET_I32(WASMKIT_OK);
}

static int host_spi_dev_close(void *host_data, void *vm_ctx, const wasmz_val_t *params,
                              size_t param_count, wasmz_val_t *results, size_t result_count)
{
    (void)vm_ctx;
    wasmkit_ctx_t *ctx = (wasmkit_ctx_t *)host_data;
    if (param_count != 1 || result_count != 1) {
        WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    }
    wasmkit_spi_dev_t *d = get_spi_dev(ctx, params[0].of.i32);
    if (!d) {
        WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    }
    close_spi_dev_slot(ctx, d);
    WASMKIT_RET_I32(WASMKIT_OK);
}

static int host_spi_bus_close(void *host_data, void *vm_ctx, const wasmz_val_t *params,
                              size_t param_count, wasmz_val_t *results, size_t result_count)
{
    (void)vm_ctx;
    wasmkit_ctx_t *ctx = (wasmkit_ctx_t *)host_data;
    if (param_count != 1 || result_count != 1) {
        WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    }
    wasmkit_spi_bus_t *b = get_spi_bus(ctx, params[0].of.i32);
    if (!b || b->dev_refs > 0) {
        WASMKIT_RET_I32(WASMKIT_ERR_INVALID_ARG);
    }
    close_spi_bus_slot(b);
    WASMKIT_RET_I32(WASMKIT_OK);
}

void wasmkit_spi_cleanup(wasmkit_ctx_t *ctx)
{
    for (int i = 0; i < WASMKIT_MAX_SPI_DEVS; i++) {
        close_spi_dev_slot(ctx, &ctx->spi_devs[i]);
    }
    for (int i = 0; i < WASMKIT_MAX_SPI_BUSES; i++) {
        close_spi_bus_slot(&ctx->spi_buses[i]);
    }
}

wasmz_error_t *wasmkit_register_spi(wasmz_linker_t *linker, wasmkit_ctx_t *ctx)
{
    static const char *MOD = "esp_spi";
    static const wasmz_val_kind_t one_i32[1] = { WASMZ_VAL_I32 };
    static const wasmz_val_kind_t four_i32[4] = {
        WASMZ_VAL_I32, WASMZ_VAL_I32, WASMZ_VAL_I32, WASMZ_VAL_I32
    };
    static const wasmz_val_kind_t five_i32[5] = {
        WASMZ_VAL_I32, WASMZ_VAL_I32, WASMZ_VAL_I32, WASMZ_VAL_I32, WASMZ_VAL_I32
    };

    wasmz_error_t *err = NULL;
    if ((err = wasmz_linker_define_func(linker, MOD, "bus_open",  five_i32, 5, one_i32, 1, host_spi_bus_open,  ctx)) != NULL) return err;
    if ((err = wasmz_linker_define_func(linker, MOD, "dev_add",   four_i32, 4, one_i32, 1, host_spi_dev_add,   ctx)) != NULL) return err;
    if ((err = wasmz_linker_define_func(linker, MOD, "transfer",  four_i32, 4, one_i32, 1, host_spi_transfer,  ctx)) != NULL) return err;
    if ((err = wasmz_linker_define_func(linker, MOD, "dev_close", one_i32,  1, one_i32, 1, host_spi_dev_close, ctx)) != NULL) return err;
    if ((err = wasmz_linker_define_func(linker, MOD, "bus_close", one_i32,  1, one_i32, 1, host_spi_bus_close, ctx)) != NULL) return err;
    return NULL;
}
