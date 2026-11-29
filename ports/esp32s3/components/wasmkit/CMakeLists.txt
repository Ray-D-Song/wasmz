idf_component_register(
    SRCS
        "src/wasmkit_ctx.c"
        "src/mod_wasi.c"
        "src/mod_sys.c"
        "src/mod_gpio.c"
        "src/mod_pwm.c"
        "src/mod_adc.c"
        "src/mod_rgb.c"
    INCLUDE_DIRS "include"
    PRIV_INCLUDE_DIRS "src"
    REQUIRES
        wasmz
        esp_timer
        esp_driver_gpio
        esp_driver_ledc
        esp_driver_rmt
        esp_adc
        esp_hw_support
        freertos
        log
)
