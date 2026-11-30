#ifndef WASMKIT_LVGL_H
#define WASMKIT_LVGL_H

#include <stdbool.h>
#include <stdint.h>
#include "lvgl.h"
#include "wasmz.h"

#ifdef __cplusplus
extern "C" {
#endif

#define WASMKIT_LVGL_OK               0
#define WASMKIT_LVGL_ERR_INVALID_ARG -1
#define WASMKIT_LVGL_ERR_DENIED      -2
#define WASMKIT_LVGL_ERR_NO_HANDLE   -3
#define WASMKIT_LVGL_ERR_TIMEOUT     -4
#define WASMKIT_LVGL_ERR_IO          -5
#define WASMKIT_LVGL_ERR_MEM_OOB     -6
#define WASMKIT_LVGL_ERR_UNSUPPORTED -7
#define WASMKIT_LVGL_ERR_NOT_FOUND   -8

#define WASMKIT_LVGL_MAX_OBJS      256
#define WASMKIT_LVGL_MAX_STYLES    64
#define WASMKIT_LVGL_MAX_TIMERS    32
#define WASMKIT_LVGL_MAX_LISTENERS 128
#define WASMKIT_LVGL_MAX_IMGS      16
#define WASMKIT_LVGL_MAX_FONTS     8
#define WASMKIT_LVGL_MAX_GROUPS    4
#define WASMKIT_LVGL_MAX_EVENTS    64

/* Built-in font IDs exposed via esp_lvgl.style_set_i32(..., LV_PROP_TEXT_FONT_ID, id) */
enum {
    WASMKIT_LV_FONT_DEFAULT       = 0,
    WASMKIT_LV_FONT_MONTSERRAT_12 = 12,
    WASMKIT_LV_FONT_MONTSERRAT_14 = 14,
    WASMKIT_LV_FONT_MONTSERRAT_16 = 16,
    WASMKIT_LV_FONT_MONTSERRAT_20 = 20,
    WASMKIT_LV_FONT_MONTSERRAT_24 = 24,
    WASMKIT_LV_FONT_MONTSERRAT_28 = 28,
    WASMKIT_LV_FONT_MONTSERRAT_32 = 32,
    WASMKIT_LV_FONT_SIMSUN_14_CJK = 1014,
    WASMKIT_LV_FONT_SIMSUN_16_CJK = 1016,
    WASMKIT_LV_FONT_DYNAMIC_BASE  = 10000, /* + (font_handle - 1) */
};

/* Unified style property IDs shared across style_set_i32 / obj_set_style_i32 */
enum {
    WASMKIT_LV_PROP_WIDTH             = 1,
    WASMKIT_LV_PROP_HEIGHT            = 2,
    WASMKIT_LV_PROP_X                 = 3,
    WASMKIT_LV_PROP_Y                 = 4,
    WASMKIT_LV_PROP_PAD_TOP           = 5,
    WASMKIT_LV_PROP_PAD_BOTTOM        = 6,
    WASMKIT_LV_PROP_PAD_LEFT          = 7,
    WASMKIT_LV_PROP_PAD_RIGHT         = 8,
    WASMKIT_LV_PROP_PAD_ROW           = 9,
    WASMKIT_LV_PROP_PAD_COLUMN        = 10,
    WASMKIT_LV_PROP_PAD_ALL           = 11,
    WASMKIT_LV_PROP_RADIUS            = 12,
    WASMKIT_LV_PROP_OPA               = 13,

    WASMKIT_LV_PROP_BG_COLOR          = 20,
    WASMKIT_LV_PROP_BG_OPA            = 21,
    WASMKIT_LV_PROP_BG_GRAD_COLOR     = 22,
    WASMKIT_LV_PROP_BG_GRAD_DIR       = 23,
    WASMKIT_LV_PROP_BORDER_COLOR      = 24,
    WASMKIT_LV_PROP_BORDER_WIDTH      = 25,
    WASMKIT_LV_PROP_BORDER_OPA        = 26,
    WASMKIT_LV_PROP_BORDER_SIDE       = 27,
    WASMKIT_LV_PROP_OUTLINE_COLOR     = 28,
    WASMKIT_LV_PROP_OUTLINE_WIDTH     = 29,
    WASMKIT_LV_PROP_OUTLINE_PAD       = 30,
    WASMKIT_LV_PROP_OUTLINE_OPA       = 31,
    WASMKIT_LV_PROP_SHADOW_COLOR      = 32,
    WASMKIT_LV_PROP_SHADOW_WIDTH      = 33,
    WASMKIT_LV_PROP_SHADOW_OFS_X      = 34,
    WASMKIT_LV_PROP_SHADOW_OFS_Y      = 35,
    WASMKIT_LV_PROP_SHADOW_OPA        = 36,

    WASMKIT_LV_PROP_TEXT_COLOR        = 40,
    WASMKIT_LV_PROP_TEXT_OPA          = 41,
    WASMKIT_LV_PROP_TEXT_ALIGN        = 42,
    WASMKIT_LV_PROP_TEXT_LETTER_SPACE = 43,
    WASMKIT_LV_PROP_TEXT_LINE_SPACE   = 44,
    WASMKIT_LV_PROP_TEXT_FONT_ID      = 45,

    WASMKIT_LV_PROP_ARC_WIDTH         = 50,
    WASMKIT_LV_PROP_ARC_COLOR         = 51,
    WASMKIT_LV_PROP_ARC_OPA           = 52,
    WASMKIT_LV_PROP_ARC_ROUNDED       = 53,
    WASMKIT_LV_PROP_LINE_WIDTH        = 54,
    WASMKIT_LV_PROP_LINE_COLOR        = 55,
    WASMKIT_LV_PROP_LINE_OPA          = 56,
    WASMKIT_LV_PROP_LINE_ROUNDED      = 57,
    WASMKIT_LV_PROP_IMG_RECOLOR       = 58,
    WASMKIT_LV_PROP_IMG_RECOLOR_OPA   = 59,

    WASMKIT_LV_PROP_FLEX_FLOW         = 60,
    WASMKIT_LV_PROP_FLEX_MAIN_PLACE   = 61,
    WASMKIT_LV_PROP_FLEX_CROSS_PLACE  = 62,
    WASMKIT_LV_PROP_FLEX_TRACK_PLACE  = 63,
    WASMKIT_LV_PROP_FLEX_GROW         = 64,
    WASMKIT_LV_PROP_CLIP_CORNER       = 65,
};

/* Animation exec property targets for anim_start */
enum {
    WASMKIT_LV_ANIM_X       = 1,
    WASMKIT_LV_ANIM_Y       = 2,
    WASMKIT_LV_ANIM_WIDTH   = 3,
    WASMKIT_LV_ANIM_HEIGHT  = 4,
    WASMKIT_LV_ANIM_OPA     = 5,
    WASMKIT_LV_ANIM_ARC_VAL = 6,
    WASMKIT_LV_ANIM_BAR_VAL = 7,
};

/* Event record written to Wasm linear memory (16 bytes, natural alignment) */
typedef struct {
    int32_t cb_id;
    int32_t obj_h;
    int32_t code;
    int32_t value;
} wasmkit_lvgl_event_t;

typedef struct wasmkit_lvgl_ctx wasmkit_lvgl_ctx_t;

typedef struct {
    bool in_use;
    lv_obj_t *ptr;
} wasmkit_lvgl_obj_t;

typedef struct {
    bool in_use;
    lv_style_t style;
} wasmkit_lvgl_style_t;

typedef struct {
    bool in_use;
    lv_timer_t *ptr;
    wasmkit_lvgl_ctx_t *ctx;
    int32_t cb_id;
} wasmkit_lvgl_timer_t;

typedef struct {
    bool in_use;
    wasmkit_lvgl_ctx_t *ctx;
    int32_t obj_h;
    int32_t code;
    int32_t cb_id;
} wasmkit_lvgl_listener_t;

typedef struct {
    bool in_use;
    lv_image_dsc_t dsc;
    uint8_t *pixels;
} wasmkit_lvgl_img_t;

typedef struct {
    bool in_use;
    uint8_t kind; /* 1 = binfont, 2 = tiny_ttf */
    lv_font_t *font;
    void *data;
} wasmkit_lvgl_font_t;

typedef struct {
    bool in_use;
    lv_group_t *ptr;
} wasmkit_lvgl_group_t;

struct wasmkit_lvgl_ctx {
    bool enabled;
    volatile bool stop_requested;
    lv_display_t *disp;
    lv_obj_t *root; /* Isolated sandbox root container on active display */

    wasmkit_lvgl_obj_t objs[WASMKIT_LVGL_MAX_OBJS];
    wasmkit_lvgl_style_t styles[WASMKIT_LVGL_MAX_STYLES];
    wasmkit_lvgl_timer_t timers[WASMKIT_LVGL_MAX_TIMERS];
    wasmkit_lvgl_listener_t listeners[WASMKIT_LVGL_MAX_LISTENERS];
    wasmkit_lvgl_img_t imgs[WASMKIT_LVGL_MAX_IMGS];
    wasmkit_lvgl_font_t fonts[WASMKIT_LVGL_MAX_FONTS];
    wasmkit_lvgl_group_t groups[WASMKIT_LVGL_MAX_GROUPS];

    void *evt_sync;
    wasmkit_lvgl_event_t evt_ring[WASMKIT_LVGL_MAX_EVENTS];
    uint32_t evt_head;
    uint32_t evt_tail;
    uint32_t evt_count;
};

/* Lifecycle & registration */
void wasmkit_lvgl_ctx_init(wasmkit_lvgl_ctx_t *ctx, bool enabled, lv_display_t *disp);
void wasmkit_lvgl_ctx_cleanup(wasmkit_lvgl_ctx_t *ctx);
wasmz_error_t *wasmkit_register_lvgl(wasmz_linker_t *linker, wasmkit_lvgl_ctx_t *ctx);

/* Reactor event pump: drains queued LVGL events and invokes Wasm `on_event(cb_id, obj_h, code, value)` */
wasmz_error_t *wasmkit_lvgl_pump_reactor(
    wasmz_instance_t *inst,
    wasmkit_lvgl_ctx_t *ctx,
    int32_t timeout_ms,
    int32_t *out_dispatched
);

/* Signals an active Reactor wait/pump loop to wake up and exit immediately (safe from any thread). */
void wasmkit_lvgl_request_stop(wasmkit_lvgl_ctx_t *ctx);

/* Platform hooks implemented per host (ESP32-S3 FreeRTOS vs macOS SDL2 pthreads) */
void wasmkit_lvgl_port_lock(void);
void wasmkit_lvgl_port_unlock(void);
void *wasmkit_lvgl_evt_sync_create(void);
void wasmkit_lvgl_evt_sync_destroy(void *sync);
void wasmkit_lvgl_evt_sync_lock(void *sync);
void wasmkit_lvgl_evt_sync_unlock(void *sync);
void wasmkit_lvgl_evt_sync_signal(void *sync);
bool wasmkit_lvgl_evt_sync_wait(void *sync, int32_t timeout_ms);

#ifdef ESP_PLATFORM
typedef struct {
    int spi_host;
    int sclk_pin;
    int mosi_pin;
    int cs_pin;
    int dc_pin;
    int res_pin;
    int bl_pin;
    int clock_hz;
    int width;
    int height;
} wasmkit_lvgl_esp32_cfg_t;

/* Initializes LVGL + esp_lcd ST7789 + FreeRTOS render task (safe to call once at boot). */
lv_display_t *wasmkit_lvgl_esp32s3_start(const wasmkit_lvgl_esp32_cfg_t *cfg);
#endif

#ifdef __cplusplus
}
#endif

#endif /* WASMKIT_LVGL_H */
