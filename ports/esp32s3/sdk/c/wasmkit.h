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
WASMKIT_IMPORT("esp_sys", "heap_free")    int32_t esp_sys_heap_free(void);
WASMKIT_IMPORT("esp_sys", "psram_free")   int32_t esp_sys_psram_free(void);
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

#endif /* WASMKIT_GUEST_H */
