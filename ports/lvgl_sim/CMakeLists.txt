cmake_minimum_required(VERSION 3.16)
project(wasmz_lvgl_sim C)

set(CMAKE_C_STANDARD 11)
set(CMAKE_C_STANDARD_REQUIRED ON)

find_package(PkgConfig REQUIRED)
pkg_check_modules(SDL2 REQUIRED sdl2)

set(WASMZ_ROOT "${CMAKE_CURRENT_LIST_DIR}/../..")
set(WASMKIT_DIR "${WASMZ_ROOT}/ports/esp32s3/components/wasmkit")

add_compile_definitions(LV_CONF_INCLUDE_SIMPLE)
include_directories(
    "${WASMZ_ROOT}/vendor"
    "${WASMZ_ROOT}/vendor/lvgl"
    "${WASMZ_ROOT}/include"
    "${WASMKIT_DIR}/include"
    ${SDL2_INCLUDE_DIRS}
)

add_subdirectory("${WASMZ_ROOT}/vendor/lvgl" lvgl_build)
target_include_directories(lvgl PUBLIC ${SDL2_INCLUDE_DIRS})

add_executable(wasmz-lvgl-sim
    main.c
    "${WASMKIT_DIR}/src/mod_lvgl.c"
)

find_library(WASMZ_LIB NAMES wasmz PATHS "${WASMZ_ROOT}/zig-out/lib" NO_DEFAULT_PATH REQUIRED)

target_link_libraries(wasmz-lvgl-sim PRIVATE
    lvgl
    ${WASMZ_LIB}
    ${SDL2_LIBRARIES}
    pthread
)
target_link_directories(wasmz-lvgl-sim PRIVATE ${SDL2_LIBRARY_DIRS})
set_target_properties(wasmz-lvgl-sim PROPERTIES
    BUILD_RPATH "${WASMZ_ROOT}/zig-out/lib"
)
