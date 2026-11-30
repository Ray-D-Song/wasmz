cmake_minimum_required(VERSION 3.21)
project(wasmz_qt_client VERSION 0.2.0 LANGUAGES C CXX)

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_C_STANDARD 11)
set(CMAKE_C_STANDARD_REQUIRED ON)

set(CMAKE_AUTOMOC ON)

find_package(Qt6 REQUIRED COMPONENTS Quick QuickControls2 SerialPort Network)

set(WASMZ_ROOT "${CMAKE_CURRENT_LIST_DIR}/../..")
set(WASMKIT_DIR "${WASMZ_ROOT}/ports/esp32s3/components/wasmkit")

add_compile_definitions(LV_CONF_INCLUDE_SIMPLE WASMKIT_LVGL_NO_SDL)

# Build LVGL 9 without SDL2 so Qt6 owns the Cocoa/window event loop.
add_subdirectory("${WASMZ_ROOT}/vendor/lvgl" lvgl_qt_build)
target_include_directories(lvgl PUBLIC
    "${WASMZ_ROOT}/vendor"
    "${WASMZ_ROOT}/vendor/lvgl"
)

qt_add_executable(wasmz-studio
    src/main.cpp
    src/sim_item.h
    src/sim_item.cpp
    src/usb_flasher.h
    src/usb_flasher.cpp
    src/lan_manager.h
    src/lan_manager.cpp
    "${WASMKIT_DIR}/src/mod_lvgl.c"
)

qt_add_qml_module(wasmz-studio
    URI WasmzStudio
    VERSION 1.0
    QML_FILES
        qml/Main.qml
)

target_include_directories(wasmz-studio PRIVATE
    "${WASMZ_ROOT}/vendor"
    "${WASMZ_ROOT}/vendor/lvgl"
    "${WASMZ_ROOT}/include"
    "${WASMKIT_DIR}/include"
)

if(EXISTS "${WASMZ_ROOT}/zig-out/lib/libwasmz.a")
    set(WASMZ_LIB "${WASMZ_ROOT}/zig-out/lib/libwasmz.a")
else()
    find_library(WASMZ_LIB NAMES wasmz PATHS "${WASMZ_ROOT}/zig-out/lib" NO_DEFAULT_PATH REQUIRED)
endif()

target_link_libraries(wasmz-studio PRIVATE
    Qt6::Quick
    Qt6::QuickControls2
    Qt6::SerialPort
    Qt6::Network
    lvgl
    ${WASMZ_LIB}
)

set_target_properties(wasmz-studio PROPERTIES
    BUILD_RPATH "${WASMZ_ROOT}/zig-out/lib"
)
