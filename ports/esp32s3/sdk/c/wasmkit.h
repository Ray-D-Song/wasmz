#ifndef WASMKIT_GUEST_H
#define WASMKIT_GUEST_H

#include <stdint.h>

#define WASMKIT_IMPORT(mod, name) \
    __attribute__((import_module(mod), import_name(name)))

enum {
    WASMKIT_OK              = 0,
    WASMKIT_ERR_INVALID_ARG = -1,
    WASMKIT_ERR_DENIED      = -2,
    WASMKIT_ERR_NO_HANDLE   = -3,
    WASMKIT_ERR_TIMEOUT     = -4,
    WASMKIT_ERR_IO          = -5,
    WASMKIT_ERR_MEM_OOB     = -6,
    WASMKIT_ERR_UNSUPPORTED = -7,
    WASMKIT_ERR_NOT_FOUND   = -8,
};

enum {
    ESP_GPIO_DISABLE      = 0,
    ESP_GPIO_INPUT        = 1,
    ESP_GPIO_OUTPUT       = 2,
    ESP_GPIO_INPUT_OUTPUT = 3,
    ESP_GPIO_OUTPUT_OD    = 4,
};

enum {
    ESP_GPIO_PULL_NONE = 0,
    ESP_GPIO_PULL_UP   = 1,
    ESP_GPIO_PULL_DOWN = 2,
};

enum {
    ESP_ADC_ATTEN_0DB   = 0,
    ESP_ADC_ATTEN_2_5DB = 1,
    ESP_ADC_ATTEN_6DB   = 2,
    ESP_ADC_ATTEN_12DB  = 3,
};

/* esp_sys */
WASMKIT_IMPORT("esp_sys", "sleep_ms")     int32_t esp_sys_sleep_ms(int32_t ms);
WASMKIT_IMPORT("esp_sys", "uptime_us")    int64_t esp_sys_uptime_us(void);
WASMKIT_IMPORT("esp_sys", "random_u32")   int32_t esp_sys_random_u32(void);
WASMKIT_IMPORT("esp_sys", "random_bytes") int32_t esp_sys_random_bytes(void *ptr, int32_t len);
WASMKIT_IMPORT("esp_sys", "heap_free")      int32_t esp_sys_heap_free(void);
WASMKIT_IMPORT("esp_sys", "heap_total")     int32_t esp_sys_heap_total(void);
WASMKIT_IMPORT("esp_sys", "heap_min_free")  int32_t esp_sys_heap_min_free(void);
WASMKIT_IMPORT("esp_sys", "psram_free")     int32_t esp_sys_psram_free(void);
WASMKIT_IMPORT("esp_sys", "psram_total")    int32_t esp_sys_psram_total(void);
WASMKIT_IMPORT("esp_sys", "psram_min_free") int32_t esp_sys_psram_min_free(void);
WASMKIT_IMPORT("esp_sys", "task_count")     int32_t esp_sys_task_count(void);
WASMKIT_IMPORT("esp_sys", "cpu_temp_mc")    int32_t esp_sys_cpu_temp_mc(void);
WASMKIT_IMPORT("esp_sys", "log")          int32_t esp_sys_log(int32_t level, const char *ptr, int32_t len);

/* esp_gpio */
WASMKIT_IMPORT("esp_gpio", "config")      int32_t esp_gpio_config(int32_t pin, int32_t mode, int32_t pull);
WASMKIT_IMPORT("esp_gpio", "write")       int32_t esp_gpio_write(int32_t pin, int32_t level);
WASMKIT_IMPORT("esp_gpio", "read")        int32_t esp_gpio_read(int32_t pin);
WASMKIT_IMPORT("esp_gpio", "irq_enable")  int32_t esp_gpio_irq_enable(int32_t pin, int32_t intr_type);
WASMKIT_IMPORT("esp_gpio", "irq_disable") int32_t esp_gpio_irq_disable(int32_t pin);
WASMKIT_IMPORT("esp_gpio", "wait_event")  int32_t esp_gpio_wait_event(int32_t *out_pin, int32_t *out_level, int32_t timeout_ms);

/* esp_pwm */
WASMKIT_IMPORT("esp_pwm", "open")         int32_t esp_pwm_open(int32_t pin, int32_t freq_hz, int32_t res_bits);
WASMKIT_IMPORT("esp_pwm", "set_duty")     int32_t esp_pwm_set_duty(int32_t handle, int32_t duty);
WASMKIT_IMPORT("esp_pwm", "set_freq")     int32_t esp_pwm_set_freq(int32_t handle, int32_t freq_hz);
WASMKIT_IMPORT("esp_pwm", "close")        int32_t esp_pwm_close(int32_t handle);

/* esp_adc */
WASMKIT_IMPORT("esp_adc", "open")         int32_t esp_adc_open(int32_t unit, int32_t channel, int32_t atten);
WASMKIT_IMPORT("esp_adc", "read_raw")     int32_t esp_adc_read_raw(int32_t handle);
WASMKIT_IMPORT("esp_adc", "read_mv")      int32_t esp_adc_read_mv(int32_t handle);
WASMKIT_IMPORT("esp_adc", "close")        int32_t esp_adc_close(int32_t handle);

/* esp_rgb */
WASMKIT_IMPORT("esp_rgb", "open")         int32_t esp_rgb_open(int32_t pin, int32_t num_leds);
WASMKIT_IMPORT("esp_rgb", "set_pixel")    int32_t esp_rgb_set_pixel(int32_t handle, int32_t index, int32_t r, int32_t g, int32_t b);
WASMKIT_IMPORT("esp_rgb", "show")         int32_t esp_rgb_show(int32_t handle);
WASMKIT_IMPORT("esp_rgb", "clear")        int32_t esp_rgb_clear(int32_t handle);
WASMKIT_IMPORT("esp_rgb", "close")        int32_t esp_rgb_close(int32_t handle);

/* ── esp_i2c ── */
WASMKIT_IMPORT("esp_i2c", "bus_open")     int32_t esp_i2c_bus_open(int32_t port, int32_t sda, int32_t scl, int32_t glitch_cnt);
WASMKIT_IMPORT("esp_i2c", "probe")        int32_t esp_i2c_probe(int32_t bus, int32_t addr, int32_t timeout_ms);
WASMKIT_IMPORT("esp_i2c", "dev_add")      int32_t esp_i2c_dev_add(int32_t bus, int32_t addr, int32_t freq_hz);
WASMKIT_IMPORT("esp_i2c", "write")        int32_t esp_i2c_write(int32_t dev, const void *ptr, int32_t len, int32_t timeout_ms);
WASMKIT_IMPORT("esp_i2c", "read")         int32_t esp_i2c_read(int32_t dev, void *ptr, int32_t len, int32_t timeout_ms);
WASMKIT_IMPORT("esp_i2c", "write_read")   int32_t esp_i2c_write_read(int32_t dev, const void *wptr, int32_t wlen, void *rptr, int32_t rlen, int32_t timeout_ms);
WASMKIT_IMPORT("esp_i2c", "dev_close")    int32_t esp_i2c_dev_close(int32_t dev);
WASMKIT_IMPORT("esp_i2c", "bus_close")    int32_t esp_i2c_bus_close(int32_t bus);

/* ── esp_spi ── */
WASMKIT_IMPORT("esp_spi", "bus_open")     int32_t esp_spi_bus_open(int32_t host, int32_t sclk, int32_t mosi, int32_t miso, int32_t max_xfer_sz);
WASMKIT_IMPORT("esp_spi", "dev_add")      int32_t esp_spi_dev_add(int32_t bus, int32_t cs_pin, int32_t clock_hz, int32_t mode);
WASMKIT_IMPORT("esp_spi", "transfer")     int32_t esp_spi_transfer(int32_t dev, const void *tx_ptr, void *rx_ptr, int32_t len);
WASMKIT_IMPORT("esp_spi", "dev_close")    int32_t esp_spi_dev_close(int32_t dev);
WASMKIT_IMPORT("esp_spi", "bus_close")    int32_t esp_spi_bus_close(int32_t bus);

/* ── esp_uart ── */
WASMKIT_IMPORT("esp_uart", "open")        int32_t esp_uart_open(int32_t port, int32_t tx, int32_t rx, int32_t baud);
WASMKIT_IMPORT("esp_uart", "write")       int32_t esp_uart_write(int32_t handle, const void *ptr, int32_t len);
WASMKIT_IMPORT("esp_uart", "read")        int32_t esp_uart_read(int32_t handle, void *ptr, int32_t max_len, int32_t timeout_ms);
WASMKIT_IMPORT("esp_uart", "close")       int32_t esp_uart_close(int32_t handle);

/* ── esp_nvs ── */
WASMKIT_IMPORT("esp_nvs", "open")         int32_t esp_nvs_open(const char *ns_ptr, int32_t ns_len, int32_t read_only);
WASMKIT_IMPORT("esp_nvs", "get_i32")      int32_t esp_nvs_get_i32(int32_t handle, const char *kptr, int32_t klen, int32_t *out_ptr);
WASMKIT_IMPORT("esp_nvs", "set_i32")      int32_t esp_nvs_set_i32(int32_t handle, const char *kptr, int32_t klen, int32_t val);
WASMKIT_IMPORT("esp_nvs", "get_blob")     int32_t esp_nvs_get_blob(int32_t handle, const char *kptr, int32_t klen, void *out_ptr, int32_t cap);
WASMKIT_IMPORT("esp_nvs", "set_blob")     int32_t esp_nvs_set_blob(int32_t handle, const char *kptr, int32_t klen, const void *ptr, int32_t len);
WASMKIT_IMPORT("esp_nvs", "erase_key")    int32_t esp_nvs_erase_key(int32_t handle, const char *kptr, int32_t klen);
WASMKIT_IMPORT("esp_nvs", "commit")       int32_t esp_nvs_commit(int32_t handle);
WASMKIT_IMPORT("esp_nvs", "close")        int32_t esp_nvs_close(int32_t handle);

#endif /* WASMKIT_GUEST_H */
