set(WASMZ_OUT_DIR "${CMAKE_CURRENT_LIST_DIR}/../../../../zig-out/esp32s3")
set(WASMZ_C_SRC "${WASMZ_OUT_DIR}/src/wasmz.c")
set(WASMZ_INC_DIR "${WASMZ_OUT_DIR}/include")

if(NOT EXISTS "${WASMZ_C_SRC}")
    message(FATAL_ERROR "Missing ${WASMZ_C_SRC}. Run `mise exec -- zig build esp32s3` from the repo root first.")
endif()

idf_component_register(
    SRCS "${WASMZ_C_SRC}" "wasmz_shim.c"
    INCLUDE_DIRS "${WASMZ_INC_DIR}"
    REQUIRES newlib
)

set_source_files_properties("${WASMZ_C_SRC}" PROPERTIES
    COMPILE_OPTIONS "-Os;-mlongcalls;-w"
)

target_compile_options(${COMPONENT_LIB} PRIVATE
    -Os
    -mlongcalls
)

target_link_libraries(${COMPONENT_LIB} INTERFACE m)
