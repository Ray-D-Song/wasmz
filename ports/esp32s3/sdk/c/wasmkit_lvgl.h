#ifndef WASMKIT_GUEST_LVGL_H
#define WASMKIT_GUEST_LVGL_H

#include <stdint.h>
#include "wasmkit.h"

typedef struct {
    int32_t cb_id;
    int32_t obj_h;
    int32_t code;
    int32_t value;
} wasmkit_lv_event_t;

enum {
    LV_PROP_WIDTH = 1,
    LV_PROP_HEIGHT = 2,
    LV_PROP_X = 3,
    LV_PROP_Y = 4,
    LV_PROP_PAD_ALL = 11,
    LV_PROP_RADIUS = 12,
    LV_PROP_OPA = 13,
    LV_PROP_BG_COLOR = 20,
    LV_PROP_BG_OPA = 21,
    LV_PROP_BORDER_COLOR = 24,
    LV_PROP_BORDER_WIDTH = 25,
    LV_PROP_TEXT_COLOR = 40,
    LV_PROP_TEXT_ALIGN = 42,
    LV_PROP_TEXT_FONT_ID = 45,
    LV_PROP_ARC_WIDTH = 50,
    LV_PROP_ARC_COLOR = 51,
};

enum {
    LV_FONT_ID_DEFAULT = 0,
    LV_FONT_ID_MONTSERRAT_12 = 12,
    LV_FONT_ID_MONTSERRAT_14 = 14,
    LV_FONT_ID_MONTSERRAT_16 = 16,
    LV_FONT_ID_MONTSERRAT_20 = 20,
    LV_FONT_ID_MONTSERRAT_24 = 24,
    LV_FONT_ID_MONTSERRAT_28 = 28,
    LV_FONT_ID_MONTSERRAT_32 = 32,
    LV_FONT_ID_SIMSUN_14_CJK = 1014,
    LV_FONT_ID_SIMSUN_16_CJK = 1016,
};

WASMKIT_IMPORT("esp_lvgl", "screen_active")         int32_t esp_lvgl_screen_active(void);
WASMKIT_IMPORT("esp_lvgl", "obj_clean")             int32_t esp_lvgl_obj_clean(int32_t obj);
WASMKIT_IMPORT("esp_lvgl", "poll_event")            int32_t esp_lvgl_poll_event(wasmkit_lv_event_t *out_ev);
WASMKIT_IMPORT("esp_lvgl", "wait_event")            int32_t esp_lvgl_wait_event(wasmkit_lv_event_t *out_ev, int32_t timeout_ms);
WASMKIT_IMPORT("esp_lvgl", "timer_create")          int32_t esp_lvgl_timer_create(int32_t period_ms, int32_t cb_id);
WASMKIT_IMPORT("esp_lvgl", "timer_delete")          int32_t esp_lvgl_timer_delete(int32_t timer);
WASMKIT_IMPORT("esp_lvgl", "obj_create")            int32_t esp_lvgl_obj_create(int32_t parent);
WASMKIT_IMPORT("esp_lvgl", "obj_delete")            int32_t esp_lvgl_obj_delete(int32_t obj);
WASMKIT_IMPORT("esp_lvgl", "obj_set_pos")           int32_t esp_lvgl_obj_set_pos(int32_t obj, int32_t x, int32_t y);
WASMKIT_IMPORT("esp_lvgl", "obj_set_size")          int32_t esp_lvgl_obj_set_size(int32_t obj, int32_t w, int32_t h);
WASMKIT_IMPORT("esp_lvgl", "obj_align")             int32_t esp_lvgl_obj_align(int32_t obj, int32_t align, int32_t x, int32_t y);
WASMKIT_IMPORT("esp_lvgl", "obj_set_flex_flow")     int32_t esp_lvgl_obj_set_flex_flow(int32_t obj, int32_t flow);
WASMKIT_IMPORT("esp_lvgl", "obj_set_flex_align")    int32_t esp_lvgl_obj_set_flex_align(int32_t obj, int32_t m, int32_t c, int32_t t);
WASMKIT_IMPORT("esp_lvgl", "obj_add_event")         int32_t esp_lvgl_obj_add_event(int32_t obj, int32_t code, int32_t cb_id);
WASMKIT_IMPORT("esp_lvgl", "style_create")          int32_t esp_lvgl_style_create(void);
WASMKIT_IMPORT("esp_lvgl", "style_delete")          int32_t esp_lvgl_style_delete(int32_t style);
WASMKIT_IMPORT("esp_lvgl", "style_set_i32")         int32_t esp_lvgl_style_set_i32(int32_t style, int32_t prop, int32_t val);
WASMKIT_IMPORT("esp_lvgl", "obj_add_style")         int32_t esp_lvgl_obj_add_style(int32_t obj, int32_t style, int32_t selector);
WASMKIT_IMPORT("esp_lvgl", "obj_set_style_i32")     int32_t esp_lvgl_obj_set_style_i32(int32_t obj, int32_t prop, int32_t val, int32_t selector);
WASMKIT_IMPORT("esp_lvgl", "label_create")          int32_t esp_lvgl_label_create(int32_t parent);
WASMKIT_IMPORT("esp_lvgl", "label_set_text")        int32_t esp_lvgl_label_set_text(int32_t obj, const char *ptr, int32_t len);
WASMKIT_IMPORT("esp_lvgl", "btn_create")            int32_t esp_lvgl_btn_create(int32_t parent);
WASMKIT_IMPORT("esp_lvgl", "bar_create")            int32_t esp_lvgl_bar_create(int32_t parent);
WASMKIT_IMPORT("esp_lvgl", "bar_set_range")         int32_t esp_lvgl_bar_set_range(int32_t obj, int32_t min_v, int32_t max_v);
WASMKIT_IMPORT("esp_lvgl", "bar_set_value")         int32_t esp_lvgl_bar_set_value(int32_t obj, int32_t val, int32_t anim);
WASMKIT_IMPORT("esp_lvgl", "arc_create")            int32_t esp_lvgl_arc_create(int32_t parent);
WASMKIT_IMPORT("esp_lvgl", "arc_set_range")         int32_t esp_lvgl_arc_set_range(int32_t obj, int32_t min_v, int32_t max_v);
WASMKIT_IMPORT("esp_lvgl", "arc_set_value")         int32_t esp_lvgl_arc_set_value(int32_t obj, int32_t val);
WASMKIT_IMPORT("esp_lvgl", "chart_create")          int32_t esp_lvgl_chart_create(int32_t parent);
WASMKIT_IMPORT("esp_lvgl", "chart_set_type")        int32_t esp_lvgl_chart_set_type(int32_t obj, int32_t type);
WASMKIT_IMPORT("esp_lvgl", "chart_set_point_count") int32_t esp_lvgl_chart_set_point_count(int32_t obj, int32_t cnt);
WASMKIT_IMPORT("esp_lvgl", "chart_set_range")       int32_t esp_lvgl_chart_set_range(int32_t obj, int32_t axis, int32_t min_v, int32_t max_v);
WASMKIT_IMPORT("esp_lvgl", "chart_add_series")      int32_t esp_lvgl_chart_add_series(int32_t obj, int32_t rgb, int32_t axis);
WASMKIT_IMPORT("esp_lvgl", "chart_set_next_value")  int32_t esp_lvgl_chart_set_next_value(int32_t obj, int32_t ser, int32_t val);
WASMKIT_IMPORT("esp_lvgl", "font_load_bin")         int32_t esp_lvgl_font_load_bin(const void *ptr, int32_t len);
WASMKIT_IMPORT("esp_lvgl", "font_load_ttf")         int32_t esp_lvgl_font_load_ttf(const void *ptr, int32_t len, int32_t px);
WASMKIT_IMPORT("esp_lvgl", "anim_start")            int32_t esp_lvgl_anim_start(int32_t obj, int32_t target, int32_t start_v, int32_t end_v, int32_t ms, int32_t path);

#endif /* WASMKIT_GUEST_LVGL_H */
