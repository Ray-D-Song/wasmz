#include <stdint.h>
#include <stddef.h>

#define WASM_IMPORT(mod, name) __attribute__((import_module(mod), import_name(name)))
#define WASM_EXPORT(name)      __attribute__((export_name(name)))

/* ── Host Imports ──────────────────────────────────────────────────────── */

WASM_IMPORT("esp_sys", "log")
extern int32_t host_sys_log(int32_t level, const char *ptr, int32_t len);

WASM_IMPORT("esp_http", "request")
extern int32_t host_http_request(int32_t method, const char *url_ptr, int32_t url_len,
                                 const char *body_ptr, int32_t body_len, int32_t timeout_ms);
WASM_IMPORT("esp_http", "status_code")
extern int32_t host_http_status_code(int32_t handle);
WASM_IMPORT("esp_http", "body_len")
extern int32_t host_http_body_len(int32_t handle);
WASM_IMPORT("esp_http", "body_read")
extern int32_t host_http_body_read(int32_t handle, int32_t offset, char *dst, int32_t cap);
WASM_IMPORT("esp_http", "close")
extern int32_t host_http_close(int32_t handle);

WASM_IMPORT("esp_lvgl", "screen_active")
extern int32_t lv_screen_active(void);
WASM_IMPORT("esp_lvgl", "obj_clean")
extern int32_t lv_obj_clean(int32_t obj);
WASM_IMPORT("esp_lvgl", "timer_create")
extern int32_t lv_timer_create(int32_t period_ms, int32_t cb_id);
WASM_IMPORT("esp_lvgl", "timer_delete")
extern int32_t lv_timer_delete(int32_t timer);
WASM_IMPORT("esp_lvgl", "obj_create")
extern int32_t lv_obj_create(int32_t parent);
WASM_IMPORT("esp_lvgl", "obj_set_size")
extern int32_t lv_obj_set_size(int32_t obj, int32_t w, int32_t h);
WASM_IMPORT("esp_lvgl", "obj_align")
extern int32_t lv_obj_align(int32_t obj, int32_t align, int32_t x, int32_t y);
WASM_IMPORT("esp_lvgl", "obj_remove_flag")
extern int32_t lv_obj_remove_flag(int32_t obj, int32_t flag);
WASM_IMPORT("esp_lvgl", "obj_set_flex_flow")
extern int32_t lv_obj_set_flex_flow(int32_t obj, int32_t flow);
WASM_IMPORT("esp_lvgl", "obj_set_flex_align")
extern int32_t lv_obj_set_flex_align(int32_t obj, int32_t m, int32_t c, int32_t t);
WASM_IMPORT("esp_lvgl", "obj_set_flex_grow")
extern int32_t lv_obj_set_flex_grow(int32_t obj, int32_t grow);
WASM_IMPORT("esp_lvgl", "obj_add_event")
extern int32_t lv_obj_add_event(int32_t obj, int32_t code, int32_t cb_id);
WASM_IMPORT("esp_lvgl", "obj_set_style_i32")
extern int32_t lv_obj_set_style(int32_t obj, int32_t prop, int32_t val, int32_t sel);
WASM_IMPORT("esp_lvgl", "label_create")
extern int32_t lv_label_create(int32_t parent);
WASM_IMPORT("esp_lvgl", "label_set_text")
extern int32_t host_label_set_text(int32_t obj, const char *ptr, int32_t len);
WASM_IMPORT("esp_lvgl", "btn_create")
extern int32_t lv_btn_create(int32_t parent);
WASM_IMPORT("esp_lvgl", "bar_create")
extern int32_t lv_bar_create(int32_t parent);
WASM_IMPORT("esp_lvgl", "bar_set_range")
extern int32_t lv_bar_set_range(int32_t obj, int32_t mn, int32_t mx);
WASM_IMPORT("esp_lvgl", "bar_set_value")
extern int32_t lv_bar_set_value(int32_t obj, int32_t val, int32_t anim);
WASM_IMPORT("esp_lvgl", "arc_create")
extern int32_t lv_arc_create(int32_t parent);
WASM_IMPORT("esp_lvgl", "arc_set_range")
extern int32_t lv_arc_set_range(int32_t obj, int32_t mn, int32_t mx);
WASM_IMPORT("esp_lvgl", "arc_set_value")
extern int32_t lv_arc_set_value(int32_t obj, int32_t val);
WASM_IMPORT("esp_lvgl", "led_create")
extern int32_t lv_led_create(int32_t parent);
WASM_IMPORT("esp_lvgl", "led_set")
extern int32_t lv_led_set(int32_t obj, int32_t rgb, int32_t brightness);

/* ── LVGL Constants ────────────────────────────────────────────────────── */

#define PCT(x) ((int32_t)(0x20000000 | (x)))

enum {
    ALIGN_TOP_LEFT    = 1,
    ALIGN_BOTTOM_LEFT = 4,
    ALIGN_LEFT_MID    = 7,
    ALIGN_RIGHT_MID   = 8,
    ALIGN_CENTER      = 9,
};

enum {
    FLEX_FLOW_ROW    = 0x00,
    FLEX_FLOW_COLUMN = 0x01,
};

enum {
    FLEX_ALIGN_START         = 0,
    FLEX_ALIGN_CENTER        = 2,
    FLEX_ALIGN_SPACE_BETWEEN = 5,
};

enum { EVENT_CLICKED = 7 };
enum { PART_MAIN = 0x000000, PART_INDICATOR = 0x020000, PART_KNOB = 0x030000 };
enum { FLAG_CLICKABLE = 1 << 1, FLAG_SCROLLABLE = 1 << 4 };

enum {
    FONT_MONTSERRAT_12 = 12,
    FONT_MONTSERRAT_32 = 32,
    FONT_SIMSUN_14_CJK = 1014,
    FONT_SIMSUN_16_CJK = 1016,
};

enum {
    PROP_PAD_TOP      = 5,
    PROP_PAD_BOTTOM   = 6,
    PROP_PAD_LEFT     = 7,
    PROP_PAD_RIGHT    = 8,
    PROP_PAD_ROW      = 9,
    PROP_PAD_COLUMN   = 10,
    PROP_PAD_ALL      = 11,
    PROP_RADIUS       = 12,
    PROP_BG_COLOR     = 20,
    PROP_BG_OPA       = 21,
    PROP_BORDER_COLOR = 24,
    PROP_BORDER_WIDTH = 25,
    PROP_TEXT_COLOR   = 40,
    PROP_TEXT_FONT_ID = 45,
    PROP_ARC_WIDTH    = 50,
    PROP_ARC_COLOR    = 51,
};

enum { CB_BOOT = 1, CB_REFRESH = 2 };

/* ── Tiny Freestanding String / JSON Helpers ───────────────────────────── */

static int32_t cstrlen(const char *s)
{
    int32_t n = 0;
    while (s && s[n]) n++;
    return n;
}

static void cstrcpy(char *dst, int32_t cap, const char *src)
{
    int32_t i = 0;
    if (cap <= 0) return;
    while (src && src[i] && i + 1 < cap) {
        dst[i] = src[i];
        i++;
    }
    dst[i] = '\0';
}

static char *append_str(char *p, const char *end, const char *s)
{
    while (*s && p < end) *p++ = *s++;
    return p;
}

static char *append_int(char *p, const char *end, int32_t v)
{
    char tmp[16];
    int n = 0;
    uint32_t u;
    if (v < 0) {
        if (p < end) *p++ = '-';
        u = (uint32_t)(-(v + 1)) + 1U;
    } else {
        u = (uint32_t)v;
    }
    do {
        tmp[n++] = (char)('0' + (u % 10U));
        u /= 10U;
    } while (u > 0 && n < 16);
    while (n > 0 && p < end) *p++ = tmp[--n];
    return p;
}

/* Format milli-units (e.g., 13400 = 13.4) with 1 decimal place */
static char *append_milli_1dp(char *p, const char *end, int32_t mv)
{
    if (mv < 0) {
        if (p < end) *p++ = '-';
        mv = -mv;
    }
    int32_t tenths = (mv + 50) / 100;
    p = append_int(p, end, tenths / 10);
    if (p < end) *p++ = '.';
    if (p < end) *p++ = (char)('0' + (tenths % 10));
    return p;
}

/* Format micro-degrees (1e-6 deg) to 4 decimal places */
static char *append_deg4(char *p, const char *end, int32_t micro_deg)
{
    if (micro_deg < 0) {
        if (p < end) *p++ = '-';
        micro_deg = -micro_deg;
    }
    int32_t scaled = (micro_deg + 50) / 100; /* 1e-4 deg */
    p = append_int(p, end, scaled / 10000);
    if (p < end) *p++ = '.';
    int32_t frac = scaled % 10000;
    char d[4] = {
        (char)('0' + (frac / 1000) % 10),
        (char)('0' + (frac / 100) % 10),
        (char)('0' + (frac / 10) % 10),
        (char)('0' + frac % 10),
    };
    for (int i = 0; i < 4 && p < end; i++) *p++ = d[i];
    return p;
}

static void sys_log(const char *s)
{
    host_sys_log(1, s, cstrlen(s));
}

static void set_label(int32_t lbl, const char *s)
{
    host_label_set_text(lbl, s, cstrlen(s));
}

static const char *find_json_key(const char *hay, const char *key)
{
    int32_t klen = cstrlen(key);
    for (const char *p = hay; *p; p++) {
        if (p[0] == '"') {
            int32_t i = 0;
            while (i < klen && p[1 + i] == key[i]) i++;
            if (i == klen && p[1 + i] == '"') {
                const char *q = p + 2 + i;
                while (*q == ' ' || *q == '\t') q++;
                if (*q == ':') {
                    q++;
                    while (*q == ' ' || *q == '\t' || *q == '\r' || *q == '\n') q++;
                    return q;
                }
            }
        }
    }
    return NULL;
}

static int json_get_str(const char *hay, const char *key, char *out, int32_t cap)
{
    const char *v = find_json_key(hay, key);
    if (!v || *v != '"') return 0;
    v++;
    int32_t n = 0;
    while (*v && *v != '"' && n + 1 < cap) {
        out[n++] = *v++;
    }
    out[n] = '\0';
    return n > 0;
}

/* Parse decimal number as integer scaled by `scale` (e.g. 1000 for milli, 1000000 for micro) */
static int json_get_scaled(const char *hay, const char *key, int32_t scale, int32_t *out)
{
    const char *v = find_json_key(hay, key);
    if (!v) return 0;
    int sign = 1;
    if (*v == '-') { sign = -1; v++; }
    else if (*v == '+') { v++; }
    if (*v < '0' || *v > '9') return 0;

    int64_t whole = 0;
    while (*v >= '0' && *v <= '9') {
        whole = whole * 10 + (*v - '0');
        v++;
    }
    int64_t frac = 0;
    int64_t mult = scale;
    if (*v == '.') {
        v++;
        while (*v >= '0' && *v <= '9') {
            if (mult >= 10) {
                mult /= 10;
                frac += (*v - '0') * mult;
            }
            v++;
        }
    }
    *out = (int32_t)(sign * (whole * scale + frac));
    return 1;
}

/* ── App State & UI ────────────────────────────────────────────────────── */

static char g_http_buf[4096];

static struct {
    int32_t city_lbl;
    int32_t status_led;
    int32_t status_lbl;
    int32_t temp_lbl;
    int32_t cond_lbl;
    int32_t badge_box;
    int32_t badge_arc;
    int32_t badge_glyph;
    int32_t hum_lbl;
    int32_t hum_bar;
    int32_t wind_lbl;
    int32_t feel_lbl;
    int32_t foot_lbl;
    int32_t boot_timer;
    int32_t poll_timer;
    char city[48];
    int32_t lat_u; /* micro-degrees */
    int32_t lon_u;
    int has_geo;
} ui;

static int32_t http_get(const char *url, int32_t timeout_ms, int32_t *out_status)
{
    int32_t h = host_http_request(0, url, cstrlen(url), NULL, 0, timeout_ms);
    if (h <= 0) {
        return h;
    }
    *out_status = host_http_status_code(h);
    int32_t total = host_http_body_len(h);
    if (total < 0) total = 0;
    if (total >= (int32_t)sizeof(g_http_buf)) {
        total = (int32_t)sizeof(g_http_buf) - 1;
    }
    int32_t off = 0;
    while (off < total) {
        int32_t n = host_http_body_read(h, off, g_http_buf + off, total - off);
        if (n <= 0) break;
        off += n;
    }
    g_http_buf[off] = '\0';
    host_http_close(h);
    return off;
}

static int32_t make_light_card(int32_t parent, int32_t height, int32_t radius)
{
    int32_t c = lv_obj_create(parent);
    lv_obj_set_size(c, PCT(100), height);
    lv_obj_set_style(c, PROP_BG_COLOR, 0xFFFFFF, PART_MAIN);
    lv_obj_set_style(c, PROP_BG_OPA, 255, PART_MAIN);
    lv_obj_set_style(c, PROP_BORDER_COLOR, 0xDCE5F2, PART_MAIN);
    lv_obj_set_style(c, PROP_BORDER_WIDTH, 1, PART_MAIN);
    lv_obj_set_style(c, PROP_RADIUS, radius, PART_MAIN);
    lv_obj_set_style(c, PROP_PAD_ALL, 8, PART_MAIN);
    lv_obj_remove_flag(c, FLAG_SCROLLABLE);
    return c;
}

static void describe_wmo(int32_t code, const char **desc, const char **glyph,
                         int32_t *bg, int32_t *accent, int32_t *arc_end)
{
    if (code == 0) {
        *desc = "晴天"; *glyph = "SUN"; *bg = 0xFEF3C7; *accent = 0xF59E0B; *arc_end = 360;
    } else if (code <= 2) {
        *desc = "晴天多雲"; *glyph = "FAIR"; *bg = 0xFEF9C3; *accent = 0xEAB308; *arc_end = 280;
    } else if (code == 3) {
        *desc = "多雲"; *glyph = "CLD"; *bg = 0xE2E8F0; *accent = 0x64748B; *arc_end = 220;
    } else if (code == 45 || code == 48) {
        *desc = "暗天"; *glyph = "FOG"; *bg = 0xE2E8F0; *accent = 0x475569; *arc_end = 200;
    } else if (code >= 51 && code <= 67) {
        *desc = "小到中雨"; *glyph = "RAIN"; *bg = 0xE0F2FE; *accent = 0x0284C7; *arc_end = 290;
    } else if (code >= 71 && code <= 77) {
        *desc = "降雪"; *glyph = "SNOW"; *bg = 0xEFF6FF; *accent = 0x3B82F6; *arc_end = 260;
    } else if (code >= 80 && code <= 82) {
        *desc = "有雨"; *glyph = "SHWR"; *bg = 0xE0F2FE; *accent = 0x0369A1; *arc_end = 310;
    } else if (code >= 95) {
        *desc = "大風雨"; *glyph = "STRM"; *bg = 0xEDE9FE; *accent = 0x7C3AED; *arc_end = 340;
    } else {
        *desc = "多雲"; *glyph = "CLDY"; *bg = 0xE0F2FE; *accent = 0x0EA5E9; *arc_end = 240;
    }
}

static void build_light_ui(void)
{
    int32_t scr = lv_screen_active();
    lv_obj_clean(scr);

    lv_obj_set_style(scr, PROP_BG_COLOR, 0xEFF4FA, PART_MAIN);
    lv_obj_set_style(scr, PROP_BG_OPA, 255, PART_MAIN);
    lv_obj_set_style(scr, PROP_PAD_ALL, 7, PART_MAIN);
    lv_obj_set_style(scr, PROP_PAD_ROW, 6, PART_MAIN);
    lv_obj_set_flex_flow(scr, FLEX_FLOW_COLUMN);
    lv_obj_set_flex_align(scr, FLEX_ALIGN_SPACE_BETWEEN, FLEX_ALIGN_CENTER, FLEX_ALIGN_CENTER);
    lv_obj_remove_flag(scr, FLAG_SCROLLABLE);

    int32_t hdr = make_light_card(scr, 32, 10);
    lv_obj_set_style(hdr, PROP_PAD_LEFT, 10, PART_MAIN);
    lv_obj_set_style(hdr, PROP_PAD_RIGHT, 10, PART_MAIN);

    ui.city_lbl = lv_label_create(hdr);
    lv_obj_set_style(ui.city_lbl, PROP_TEXT_FONT_ID, FONT_SIMSUN_16_CJK, PART_MAIN);
    lv_obj_set_style(ui.city_lbl, PROP_TEXT_COLOR, 0x0F172A, PART_MAIN);
    set_label(ui.city_lbl, "实时天气");
    lv_obj_align(ui.city_lbl, ALIGN_LEFT_MID, 0, 0);

    ui.status_led = lv_led_create(hdr);
    lv_obj_set_size(ui.status_led, 9, 9);
    lv_led_set(ui.status_led, 0xF59E0B, 255);
    lv_obj_align(ui.status_led, ALIGN_RIGHT_MID, -36, 0);

    ui.status_lbl = lv_label_create(hdr);
    lv_obj_set_style(ui.status_lbl, PROP_TEXT_FONT_ID, FONT_SIMSUN_14_CJK, PART_MAIN);
    lv_obj_set_style(ui.status_lbl, PROP_TEXT_COLOR, 0x64748B, PART_MAIN);
    set_label(ui.status_lbl, "同步");
    lv_obj_align(ui.status_lbl, ALIGN_RIGHT_MID, 0, 0);

    int32_t hero = make_light_card(scr, 86, 12);
    lv_obj_set_style(hero, PROP_PAD_LEFT, 12, PART_MAIN);
    lv_obj_set_style(hero, PROP_PAD_RIGHT, 10, PART_MAIN);

    ui.temp_lbl = lv_label_create(hero);
    lv_obj_set_style(ui.temp_lbl, PROP_TEXT_FONT_ID, FONT_MONTSERRAT_32, PART_MAIN);
    lv_obj_set_style(ui.temp_lbl, PROP_TEXT_COLOR, 0x0F172A, PART_MAIN);
    set_label(ui.temp_lbl, "--.-°C");
    lv_obj_align(ui.temp_lbl, ALIGN_TOP_LEFT, 0, 4);

    ui.cond_lbl = lv_label_create(hero);
    lv_obj_set_style(ui.cond_lbl, PROP_TEXT_FONT_ID, FONT_SIMSUN_16_CJK, PART_MAIN);
    lv_obj_set_style(ui.cond_lbl, PROP_TEXT_COLOR, 0x0284C7, PART_MAIN);
    set_label(ui.cond_lbl, "更新中...");
    lv_obj_align(ui.cond_lbl, ALIGN_BOTTOM_LEFT, 0, -4);

    ui.badge_box = lv_obj_create(hero);
    lv_obj_set_size(ui.badge_box, 56, 56);
    lv_obj_set_style(ui.badge_box, PROP_BG_COLOR, 0xE0F2FE, PART_MAIN);
    lv_obj_set_style(ui.badge_box, PROP_BG_OPA, 255, PART_MAIN);
    lv_obj_set_style(ui.badge_box, PROP_BORDER_WIDTH, 0, PART_MAIN);
    lv_obj_set_style(ui.badge_box, PROP_RADIUS, 28, PART_MAIN);
    lv_obj_remove_flag(ui.badge_box, FLAG_SCROLLABLE);
    lv_obj_align(ui.badge_box, ALIGN_RIGHT_MID, 0, 0);

    ui.badge_arc = lv_arc_create(ui.badge_box);
    lv_obj_set_size(ui.badge_arc, 48, 48);
    lv_obj_align(ui.badge_arc, ALIGN_CENTER, 0, 0);
    lv_arc_set_range(ui.badge_arc, 0, 360);
    lv_arc_set_value(ui.badge_arc, 260);
    lv_obj_set_style(ui.badge_arc, PROP_ARC_WIDTH, 5, PART_MAIN);
    lv_obj_set_style(ui.badge_arc, PROP_ARC_WIDTH, 5, PART_INDICATOR);
    lv_obj_set_style(ui.badge_arc, PROP_ARC_COLOR, 0xFFFFFF, PART_MAIN);
    lv_obj_set_style(ui.badge_arc, PROP_ARC_COLOR, 0x0284C7, PART_INDICATOR);
    lv_obj_set_style(ui.badge_arc, PROP_BG_OPA, 0, PART_KNOB);
    lv_obj_remove_flag(ui.badge_arc, FLAG_CLICKABLE);

    ui.badge_glyph = lv_label_create(ui.badge_box);
    lv_obj_set_style(ui.badge_glyph, PROP_TEXT_FONT_ID, FONT_MONTSERRAT_12, PART_MAIN);
    lv_obj_set_style(ui.badge_glyph, PROP_TEXT_COLOR, 0x0369A1, PART_MAIN);
    set_label(ui.badge_glyph, "SYNC");
    lv_obj_align(ui.badge_glyph, ALIGN_CENTER, 0, 0);

    int32_t row = lv_obj_create(scr);
    lv_obj_set_size(row, PCT(100), 60);
    lv_obj_set_style(row, PROP_BG_OPA, 0, PART_MAIN);
    lv_obj_set_style(row, PROP_BORDER_WIDTH, 0, PART_MAIN);
    lv_obj_set_style(row, PROP_PAD_ALL, 0, PART_MAIN);
    lv_obj_set_style(row, PROP_PAD_COLUMN, 6, PART_MAIN);
    lv_obj_set_flex_flow(row, FLEX_FLOW_ROW);
    lv_obj_remove_flag(row, FLAG_SCROLLABLE);

    int32_t c_hum = make_light_card(row, PCT(100), 10);
    lv_obj_set_flex_grow(c_hum, 1);
    lv_obj_set_flex_flow(c_hum, FLEX_FLOW_COLUMN);
    lv_obj_set_flex_align(c_hum, FLEX_ALIGN_SPACE_BETWEEN, FLEX_ALIGN_START, FLEX_ALIGN_CENTER);

    ui.hum_lbl = lv_label_create(c_hum);
    lv_obj_set_style(ui.hum_lbl, PROP_TEXT_FONT_ID, FONT_SIMSUN_14_CJK, PART_MAIN);
    lv_obj_set_style(ui.hum_lbl, PROP_TEXT_COLOR, 0x334155, PART_MAIN);
    set_label(ui.hum_lbl, "水份 --%");

    ui.hum_bar = lv_bar_create(c_hum);
    lv_obj_set_size(ui.hum_bar, PCT(100), 9);
    lv_bar_set_range(ui.hum_bar, 0, 100);
    lv_bar_set_value(ui.hum_bar, 0, 0);
    lv_obj_set_style(ui.hum_bar, PROP_BG_COLOR, 0xE2E8F0, PART_MAIN);
    lv_obj_set_style(ui.hum_bar, PROP_BG_COLOR, 0x0EA5E9, PART_INDICATOR);

    int32_t c_wind = make_light_card(row, PCT(100), 10);
    lv_obj_set_flex_grow(c_wind, 1);
    lv_obj_set_flex_flow(c_wind, FLEX_FLOW_COLUMN);
    lv_obj_set_flex_align(c_wind, FLEX_ALIGN_SPACE_BETWEEN, FLEX_ALIGN_START, FLEX_ALIGN_CENTER);

    ui.wind_lbl = lv_label_create(c_wind);
    lv_obj_set_style(ui.wind_lbl, PROP_TEXT_FONT_ID, FONT_SIMSUN_14_CJK, PART_MAIN);
    lv_obj_set_style(ui.wind_lbl, PROP_TEXT_COLOR, 0x334155, PART_MAIN);
    set_label(ui.wind_lbl, "風速 --");

    ui.feel_lbl = lv_label_create(c_wind);
    lv_obj_set_style(ui.feel_lbl, PROP_TEXT_FONT_ID, FONT_SIMSUN_14_CJK, PART_MAIN);
    lv_obj_set_style(ui.feel_lbl, PROP_TEXT_COLOR, 0x64748B, PART_MAIN);
    set_label(ui.feel_lbl, "体感 --C");

    int32_t foot = make_light_card(scr, 32, 10);
    lv_obj_set_style(foot, PROP_PAD_LEFT, 10, PART_MAIN);
    lv_obj_set_style(foot, PROP_PAD_RIGHT, 4, PART_MAIN);
    lv_obj_set_style(foot, PROP_PAD_TOP, 3, PART_MAIN);
    lv_obj_set_style(foot, PROP_PAD_BOTTOM, 3, PART_MAIN);

    ui.foot_lbl = lv_label_create(foot);
    lv_obj_set_style(ui.foot_lbl, PROP_TEXT_FONT_ID, FONT_SIMSUN_14_CJK, PART_MAIN);
    lv_obj_set_style(ui.foot_lbl, PROP_TEXT_COLOR, 0x64748B, PART_MAIN);
    set_label(ui.foot_lbl, "C / Open-Meteo");
    lv_obj_align(ui.foot_lbl, ALIGN_LEFT_MID, 0, 0);

    int32_t btn = lv_btn_create(foot);
    lv_obj_set_size(btn, 52, 24);
    lv_obj_set_style(btn, PROP_RADIUS, 8, PART_MAIN);
    lv_obj_set_style(btn, PROP_BG_COLOR, 0x0284C7, PART_MAIN);
    lv_obj_set_style(btn, PROP_BG_OPA, 255, PART_MAIN);
    lv_obj_align(btn, ALIGN_RIGHT_MID, 0, 0);
    lv_obj_add_event(btn, EVENT_CLICKED, CB_REFRESH);

    int32_t btn_lbl = lv_label_create(btn);
    lv_obj_set_style(btn_lbl, PROP_TEXT_FONT_ID, FONT_SIMSUN_14_CJK, PART_MAIN);
    lv_obj_set_style(btn_lbl, PROP_TEXT_COLOR, 0xFFFFFF, PART_MAIN);
    set_label(btn_lbl, "更新");
    lv_obj_align(btn_lbl, ALIGN_CENTER, 0, 0);

    cstrcpy(ui.city, sizeof(ui.city), "Shanghai");
    ui.lat_u = 31230400;
    ui.lon_u = 121473700;
    ui.has_geo = 0;
    ui.boot_timer = lv_timer_create(120, CB_BOOT);
}

static void resolve_location(void)
{
    if (ui.has_geo) return;
    int32_t status = 0;
    int32_t n = http_get("http://ip-api.com/json/?fields=status,city,lat,lon", 5000, &status);
    if (n <= 0 || status != 200) return;

    char st[16];
    if (json_get_str(g_http_buf, "status", st, sizeof(st)) &&
        st[0] == 's' && st[1] == 'u' && st[2] == 'c') {
        char city[48];
        if (json_get_str(g_http_buf, "city", city, sizeof(city))) {
            cstrcpy(ui.city, sizeof(ui.city), city);
        }
        int32_t lat_u = 0, lon_u = 0;
        if (json_get_scaled(g_http_buf, "lat", 1000000, &lat_u) &&
            json_get_scaled(g_http_buf, "lon", 1000000, &lon_u)) {
            ui.lat_u = lat_u;
            ui.lon_u = lon_u;
        }
        ui.has_geo = 1;
    }
}

static void fetch_and_update_weather(void)
{
    lv_led_set(ui.status_led, 0xF59E0B, 255);
    set_label(ui.status_lbl, "更新");

    resolve_location();
    set_label(ui.city_lbl, ui.city);

    char url[256];
    char *p = url;
    char *uend = url + sizeof(url) - 1;
    p = append_str(p, uend, "https://api.open-meteo.com/v1/forecast?latitude=");
    p = append_deg4(p, uend, ui.lat_u);
    p = append_str(p, uend, "&longitude=");
    p = append_deg4(p, uend, ui.lon_u);
    p = append_str(p, uend, "&current=temperature_2m,relative_humidity_2m,apparent_temperature,weather_code,wind_speed_10m&timezone=auto");
    *p = '\0';

    int32_t status = 0;
    int32_t n = http_get(url, 10000, &status);
    if (n <= 0 || status != 200) {
        lv_led_set(ui.status_led, 0xEF4444, 255);
        set_label(ui.status_lbl, "未通");
        set_label(ui.cond_lbl, "未通 重來");
        char msg[48];
        char *mp = msg;
        char *mend = msg + sizeof(msg) - 1;
        if (n <= 0) {
            mp = append_str(mp, mend, "http err ");
            mp = append_int(mp, mend, n);
        } else {
            mp = append_str(mp, mend, "HTTP ");
            mp = append_int(mp, mend, status);
        }
        *mp = '\0';
        set_label(ui.foot_lbl, msg);
        sys_log(msg);
        return;
    }

    const char *cur = find_json_key(g_http_buf, "current");
    if (!cur) cur = g_http_buf;

    int32_t temp_m = 0, hum_m = 50000, app_m = 0, wmo_m = 0, wind_m = 0;
    if (!json_get_scaled(cur, "temperature_2m", 1000, &temp_m)) {
        lv_led_set(ui.status_led, 0xEF4444, 255);
        set_label(ui.status_lbl, "出错");
        return;
    }
    if (!json_get_scaled(cur, "relative_humidity_2m", 1000, &hum_m)) hum_m = 50000;
    if (!json_get_scaled(cur, "apparent_temperature", 1000, &app_m)) app_m = temp_m;
    json_get_scaled(cur, "weather_code", 1000, &wmo_m);
    json_get_scaled(cur, "wind_speed_10m", 1000, &wind_m);

    const char *desc = NULL, *glyph = NULL;
    int32_t bg = 0, accent = 0, arc_val = 0;
    describe_wmo((wmo_m + 500) / 1000, &desc, &glyph, &bg, &accent, &arc_val);

    lv_led_set(ui.status_led, 0x16A34A, 255);
    set_label(ui.status_lbl, "正常");

    char buf[48];
    char *bp = buf;
    char *bend = buf + sizeof(buf) - 1;
    bp = append_milli_1dp(bp, bend, temp_m);
    bp = append_str(bp, bend, "°C");
    *bp = '\0';
    set_label(ui.temp_lbl, buf);
    set_label(ui.cond_lbl, desc);

    lv_obj_set_style(ui.badge_box, PROP_BG_COLOR, bg, PART_MAIN);
    lv_obj_set_style(ui.badge_arc, PROP_ARC_COLOR, accent, PART_INDICATOR);
    lv_arc_set_value(ui.badge_arc, arc_val);
    lv_obj_set_style(ui.badge_glyph, PROP_TEXT_COLOR, accent, PART_MAIN);
    set_label(ui.badge_glyph, glyph);

    int32_t hum = (hum_m + 500) / 1000;
    if (hum < 0) hum = 0;
    if (hum > 100) hum = 100;
    bp = append_str(buf, bend, "水份 ");
    bp = append_int(bp, bend, hum);
    bp = append_str(bp, bend, "%");
    *bp = '\0';
    set_label(ui.hum_lbl, buf);
    lv_bar_set_value(ui.hum_bar, hum, 1);

    int32_t wind_i = (wind_m + 500) / 1000;
    bp = append_str(buf, bend, "風速 ");
    bp = append_int(bp, bend, wind_i);
    bp = append_str(bp, bend, "km/h");
    *bp = '\0';
    set_label(ui.wind_lbl, buf);

    int32_t feel_i = (app_m >= 0) ? ((app_m + 500) / 1000) : ((app_m - 500) / 1000);
    bp = append_str(buf, bend, "体感 ");
    bp = append_int(bp, bend, feel_i);
    bp = append_str(bp, bend, "C");
    *bp = '\0';
    set_label(ui.feel_lbl, buf);

    set_label(ui.foot_lbl, "Open-Meteo / 实时");

    bp = append_str(buf, bend, "[weather-c] ");
    bp = append_str(bp, bend, ui.city);
    bp = append_str(bp, bend, " ");
    bp = append_milli_1dp(bp, bend, temp_m);
    bp = append_str(bp, bend, "C");
    *bp = '\0';
    sys_log(buf);
}

WASM_EXPORT("on_init")
int32_t on_init(void)
{
    build_light_ui();
    sys_log("[weather-c] light theme UI initialized");
    return 0;
}

WASM_EXPORT("on_event")
int32_t on_event(int32_t cb_id, int32_t obj_h, int32_t code, int32_t value)
{
    (void)obj_h;
    (void)code;
    (void)value;
    if (cb_id == CB_BOOT) {
        if (ui.boot_timer > 0) {
            lv_timer_delete(ui.boot_timer);
            ui.boot_timer = 0;
        }
        fetch_and_update_weather();
        if (ui.poll_timer == 0) {
            ui.poll_timer = lv_timer_create(60000, CB_REFRESH);
        }
    } else if (cb_id == CB_REFRESH) {
        fetch_and_update_weather();
    }
    return 0;
}
