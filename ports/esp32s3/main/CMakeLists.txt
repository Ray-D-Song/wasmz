idf_component_register(
    SRCS "main.c"
    INCLUDE_DIRS "."
    REQUIRES wasmz wasmkit esp_timer spi_flash
    EMBED_FILES "../../../zig-out/esp32s3/hw_demo.wasm"
)
