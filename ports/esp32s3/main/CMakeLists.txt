idf_component_register(
    SRCS "main.c"
    INCLUDE_DIRS "."
    REQUIRES wasmz esp_timer spi_flash
)
