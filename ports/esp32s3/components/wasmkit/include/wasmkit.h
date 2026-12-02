#ifndef WASMKIT_H
#define WASMKIT_H

#include <stdbool.h>
#include <stdint.h>

#include "driver/i2c_master.h"
#include "driver/ledc.h"
#include "driver/rmt_encoder.h"
#include "driver/rmt_types.h"
#include "driver/spi_master.h"
#include "driver/uart.h"
#include "esp_adc/adc_cali.h"
#include "esp_adc/adc_oneshot.h"
#include "freertos/FreeRTOS.h"
#include "freertos/queue.h"
#include "nvs.h"
#include "wasmkit_lvgl.h"
#include "wasmkit_net.h"
#include "wasmz.h"

#ifdef __cplusplus
extern "C" {
#endif

/* ── Uniform status / error codes ──────────────────────────────────────── */

#define WASMKIT_OK              0
#define WASMKIT_ERR_INVALID_ARG (-1)
#define WASMKIT_ERR_DENIED      (-2)
#define WASMKIT_ERR_NO_HANDLE   (-3)
#define WASMKIT_ERR_TIMEOUT     (-4)
#define WASMKIT_ERR_IO          (-5)
#define WASMKIT_ERR_MEM_OOB     (-6)
#define WASMKIT_ERR_UNSUPPORTED (-7)
#define WASMKIT_ERR_NOT_FOUND   (-8)

/* ── Resource limits per wasmkit context ───────────────────────────────── */

#define WASMKIT_MAX_PWM_HANDLES  4
#define WASMKIT_MAX_ADC_HANDLES  4
#define WASMKIT_MAX_RGB_HANDLES  2
#define WASMKIT_MAX_RGB_LEDS     64
#define WASMKIT_MAX_I2C_BUSES    2
#define WASMKIT_MAX_I2C_DEVS     8
#define WASMKIT_MAX_SPI_BUSES    2
#define WASMKIT_MAX_SPI_DEVS     6
#define WASMKIT_MAX_UART_HANDLES 2
#define WASMKIT_MAX_NVS_HANDLES  4
#define WASMKIT_MAX_HTTP_HANDLES 8
#define WASMKIT_HTTP_MAX_BODY    (64U * 1024U)

/* ── Sandbox capability & pin policy ───────────────────────────────────── */

typedef struct {
    /** Bitmask of allowed GPIOs (bit i == GPIO i). */
    uint64_t gpio_allow_mask;
    bool allow_gpio;
    bool allow_pwm;
    bool allow_adc;
    bool allow_rgb;
    bool allow_i2c;
    bool allow_spi;
    bool allow_uart;
    bool allow_nvs;
    bool allow_lvgl;
    bool allow_http;
} wasmkit_policy_t;

/**
 * Default policy for ESP32-S3 (16MB Quad Flash + 8MB Octal PSRAM):
 * Allows GPIOs 0..48 EXCEPT GPIO26..37 (SPI Flash / Octal PSRAM) and
 * GPIO43..44 (UART0 TX/RX console).
 */
wasmkit_policy_t wasmkit_policy_default_esp32s3(void);

/* ── Runtime context (tracks handles for automatic trap cleanup) ───────── */

typedef struct {
    bool in_use;
    int pin;
    ledc_timer_t timer;
    ledc_channel_t channel;
    ledc_timer_bit_t duty_res;
    uint32_t max_duty;
} wasmkit_pwm_slot_t;

typedef struct {
    bool in_use;
    adc_unit_t unit;
    adc_channel_t channel;
    adc_atten_t atten;
    adc_cali_handle_t cali;
} wasmkit_adc_slot_t;

typedef struct {
    bool in_use;
    int pin;
    int num_leds;
    rmt_channel_handle_t channel;
    rmt_encoder_handle_t encoder;
    uint8_t *grb_buf;
} wasmkit_rgb_slot_t;

typedef struct {
    bool in_use;
    i2c_port_num_t port;
    i2c_master_bus_handle_t handle;
    int dev_refs;
} wasmkit_i2c_bus_t;

typedef struct {
    bool in_use;
    int bus_idx;
    i2c_master_dev_handle_t handle;
} wasmkit_i2c_dev_t;

typedef struct {
    bool in_use;
    spi_host_device_t host;
    int max_xfer_sz;
    int dev_refs;
    uint8_t *dma_tx_buf;
    uint8_t *dma_rx_buf;
} wasmkit_spi_bus_t;

typedef struct {
    bool in_use;
    int bus_idx;
    int cs_pin;
    spi_device_handle_t handle;
} wasmkit_spi_dev_t;

typedef struct {
    bool in_use;
    uart_port_t port;
} wasmkit_uart_slot_t;

typedef struct {
    bool in_use;
    nvs_handle_t handle;
} wasmkit_nvs_slot_t;

typedef struct {
    bool in_use;
    int status_code;
    uint8_t *body;
    size_t body_len;
} wasmkit_http_slot_t;

typedef struct {
    wasmkit_policy_t policy;

    /* WASI proc_exit tracking */
    bool exited;
    int32_t exit_code;

    /* GPIO state & IRQ queue */
    uint64_t gpio_used_mask;
    uint64_t gpio_irq_mask;
    QueueHandle_t gpio_evt_queue;

    /* Phase 1 peripheral tables */
    wasmkit_pwm_slot_t pwm[WASMKIT_MAX_PWM_HANDLES];
    wasmkit_adc_slot_t adc[WASMKIT_MAX_ADC_HANDLES];
    adc_oneshot_unit_handle_t adc_units[2];
    int adc_unit_refs[2];
    wasmkit_rgb_slot_t rgb[WASMKIT_MAX_RGB_HANDLES];

    /* Phase 2 bus & storage tables */
    wasmkit_i2c_bus_t i2c_buses[WASMKIT_MAX_I2C_BUSES];
    wasmkit_i2c_dev_t i2c_devs[WASMKIT_MAX_I2C_DEVS];
    wasmkit_spi_bus_t spi_buses[WASMKIT_MAX_SPI_BUSES];
    wasmkit_spi_dev_t spi_devs[WASMKIT_MAX_SPI_DEVS];
    wasmkit_uart_slot_t uarts[WASMKIT_MAX_UART_HANDLES];
    wasmkit_nvs_slot_t nvs[WASMKIT_MAX_NVS_HANDLES];
    wasmkit_http_slot_t http[WASMKIT_MAX_HTTP_HANDLES];

    /* LVGL UI runtime context */
    wasmkit_lvgl_ctx_t lvgl;
} wasmkit_ctx_t;

void wasmkit_ctx_init(wasmkit_ctx_t *ctx, const wasmkit_policy_t *policy);
void wasmkit_ctx_attach_lvgl(wasmkit_ctx_t *ctx, lv_display_t *disp);

/**
 * Release all open peripheral/bus/storage handles, detach GPIO IRQs, and reset
 * pins touched by the Wasm guest. Safe to call multiple times and after traps.
 */
void wasmkit_ctx_cleanup(wasmkit_ctx_t *ctx);

bool wasmkit_ctx_exited(const wasmkit_ctx_t *ctx, int32_t *out_code);
bool wasmkit_is_qemu(void);

/* ── Linker registration ───────────────────────────────────────────────── */

wasmz_error_t *wasmkit_register_all(wasmz_linker_t *linker, wasmkit_ctx_t *ctx);
wasmz_error_t *wasmkit_register_wasi(wasmz_linker_t *linker, wasmkit_ctx_t *ctx);
wasmz_error_t *wasmkit_register_sys(wasmz_linker_t *linker, wasmkit_ctx_t *ctx);
wasmz_error_t *wasmkit_register_gpio(wasmz_linker_t *linker, wasmkit_ctx_t *ctx);
wasmz_error_t *wasmkit_register_pwm(wasmz_linker_t *linker, wasmkit_ctx_t *ctx);
wasmz_error_t *wasmkit_register_adc(wasmz_linker_t *linker, wasmkit_ctx_t *ctx);
wasmz_error_t *wasmkit_register_rgb(wasmz_linker_t *linker, wasmkit_ctx_t *ctx);
wasmz_error_t *wasmkit_register_i2c(wasmz_linker_t *linker, wasmkit_ctx_t *ctx);
wasmz_error_t *wasmkit_register_spi(wasmz_linker_t *linker, wasmkit_ctx_t *ctx);
wasmz_error_t *wasmkit_register_uart(wasmz_linker_t *linker, wasmkit_ctx_t *ctx);
wasmz_error_t *wasmkit_register_nvs(wasmz_linker_t *linker, wasmkit_ctx_t *ctx);
wasmz_error_t *wasmkit_register_http(wasmz_linker_t *linker, wasmkit_ctx_t *ctx);

#ifdef __cplusplus
}
#endif

#endif /* WASMKIT_H */
