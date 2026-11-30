/**
 * Shared LVGL v9.2 configuration for both ESP32-S3 (esp_lcd + FreeRTOS)
 * and macOS SDL2 simulator (wasmz-lvgl-sim).
 */
#if 1

#ifndef LV_CONF_H
#define LV_CONF_H

/* Color settings */
#define LV_COLOR_DEPTH 16

/* Stdlib wrappers: use C stdlib so large ESP32-S3 allocations spill to 8MB PSRAM */
#define LV_USE_STDLIB_MALLOC    LV_STDLIB_CLIB
#define LV_USE_STDLIB_STRING    LV_STDLIB_CLIB
#define LV_USE_STDLIB_SPRINTF   LV_STDLIB_CLIB

/* OS integration */
#ifdef ESP_PLATFORM
    #define LV_USE_OS           LV_OS_FREERTOS
#else
    #define LV_USE_OS           LV_OS_PTHREAD
#endif

/* HAL / Render tuning */
#define LV_DEF_REFR_PERIOD      16      /* ~60 FPS tick */
#define LV_DPI_DEF              220     /* 1.54" 240x240 IPS */
#define LV_USE_FLOAT            0

/* Logging */
#define LV_USE_LOG              1
#if LV_USE_LOG
    #define LV_LOG_LEVEL        LV_LOG_LEVEL_WARN
    #define LV_LOG_PRINTF       1
#endif

#define LV_USE_ASSERT_NULL          1
#define LV_USE_ASSERT_MALLOC        1

/* Built-in fonts (English + CJK SimSun reserved for Chinese UI) */
#define LV_FONT_MONTSERRAT_12   1
#define LV_FONT_MONTSERRAT_14   1
#define LV_FONT_MONTSERRAT_16   1
#define LV_FONT_MONTSERRAT_20   1
#define LV_FONT_MONTSERRAT_24   1
#define LV_FONT_MONTSERRAT_28   1
#define LV_FONT_MONTSERRAT_32   1
#define LV_FONT_SIMSUN_14_CJK   1
#define LV_FONT_SIMSUN_16_CJK   1
#define LV_FONT_DEFAULT         &lv_font_montserrat_14

/* Dynamic font & memory FS support (binary fonts + embedded TTF from Wasm memory) */
#define LV_USE_FS_MEMFS         1
#if LV_USE_FS_MEMFS
    #define LV_FS_MEMFS_LETTER  'M'
#endif
#define LV_USE_TINY_TTF         1
#if LV_USE_TINY_TTF
    #define LV_TINY_TTF_FILE_SUPPORT    0
    #define LV_TINY_TTF_CACHE_GLYPH_CNT 128
#endif

/* Themes & layouts */
#define LV_USE_THEME_DEFAULT    1
#if LV_USE_THEME_DEFAULT
    #define LV_THEME_DEFAULT_DARK       1
    #define LV_THEME_DEFAULT_GROW       1
    #define LV_THEME_DEFAULT_TRANSITION_TIME 80
#endif
#define LV_USE_THEME_SIMPLE     1
#define LV_USE_FLEX             1
#define LV_USE_GRID             1

/* Core widgets */
#define LV_USE_ARC              1
#define LV_USE_BAR              1
#define LV_USE_BUTTON           1
#define LV_USE_BUTTONMATRIX     1
#define LV_USE_CANVAS           1
#define LV_USE_CHART            1
#define LV_USE_CHECKBOX         1
#define LV_USE_DROPDOWN         1
#define LV_USE_IMAGE            1
#define LV_USE_LABEL            1
#define LV_USE_LED              1
#define LV_USE_LINE             1
#define LV_USE_LIST             1
#define LV_USE_MSGBOX           1
#define LV_USE_ROLLER           1
#define LV_USE_SCALE            1
#define LV_USE_SLIDER           1
#define LV_USE_SPINBOX          1
#define LV_USE_SPINNER          1
#define LV_USE_SWITCH           1
#define LV_USE_TABLE            1
#define LV_USE_TABVIEW          1
#define LV_USE_TEXTAREA         1

/* Desktop SDL2 backend (disabled automatically on ESP-IDF or Qt desktop sim) */
#if !defined(ESP_PLATFORM) && !defined(WASMKIT_LVGL_NO_SDL)
    #define LV_USE_SDL              1
    #if LV_USE_SDL
        #define LV_SDL_INCLUDE_PATH     <SDL2/SDL.h>
        #define LV_SDL_RENDER_MODE      LV_DISPLAY_RENDER_MODE_PARTIAL
        #define LV_SDL_BUF_COUNT        1
        #define LV_SDL_ACCELERATED      1
        #define LV_SDL_FULLSCREEN       0
        #define LV_SDL_DIRECT_EXIT      1
        #define LV_SDL_MOUSEWHEEL_MODE  LV_SDL_MOUSEWHEEL_MODE_ENCODER
    #endif
#else
    #define LV_USE_SDL              0
#endif

#endif /* LV_CONF_H */
#endif /* enabled */
