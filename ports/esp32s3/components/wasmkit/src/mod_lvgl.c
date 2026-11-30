#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "wasmkit_lvgl.h"

#define LV_RET_I32(v)                         \
    do {                                      \
        results[0].kind = WASMZ_VAL_I32;      \
        results[0].of.i32 = (int32_t)(v);     \
        return 0;                             \
    } while (0)

/* ── Event RingBuffer Helpers (never hold lvgl_mux while waiting) ── */

static void push_event(wasmkit_lvgl_ctx_t *ctx, int32_t cb_id, int32_t obj_h, int32_t code, int32_t value)
{
    if (!ctx || !ctx->evt_sync) {
        return;
    }
    wasmkit_lvgl_evt_sync_lock(ctx->evt_sync);
    if (ctx->evt_count == WASMKIT_LVGL_MAX_EVENTS) {
        /* Drop oldest event to keep newest UI interactions responsive */
        ctx->evt_head = (ctx->evt_head + 1U) % WASMKIT_LVGL_MAX_EVENTS;
        ctx->evt_count--;
    }
    wasmkit_lvgl_event_t *slot = &ctx->evt_ring[ctx->evt_tail];
    slot->cb_id = cb_id;
    slot->obj_h = obj_h;
    slot->code = code;
    slot->value = value;
    ctx->evt_tail = (ctx->evt_tail + 1U) % WASMKIT_LVGL_MAX_EVENTS;
    ctx->evt_count++;
    wasmkit_lvgl_evt_sync_signal(ctx->evt_sync);
    wasmkit_lvgl_evt_sync_unlock(ctx->evt_sync);
}

static bool pop_event(wasmkit_lvgl_ctx_t *ctx, wasmkit_lvgl_event_t *out)
{
    if (!ctx || !ctx->evt_sync) {
        return false;
    }
    wasmkit_lvgl_evt_sync_lock(ctx->evt_sync);
    bool has = false;
    if (ctx->evt_count > 0) {
        *out = ctx->evt_ring[ctx->evt_head];
        ctx->evt_head = (ctx->evt_head + 1U) % WASMKIT_LVGL_MAX_EVENTS;
        ctx->evt_count--;
        has = true;
    }
    wasmkit_lvgl_evt_sync_unlock(ctx->evt_sync);
    return has;
}

static void clear_events(wasmkit_lvgl_ctx_t *ctx)
{
    if (!ctx || !ctx->evt_sync) {
        return;
    }
    wasmkit_lvgl_evt_sync_lock(ctx->evt_sync);
    ctx->evt_head = 0;
    ctx->evt_tail = 0;
    ctx->evt_count = 0;
    wasmkit_lvgl_evt_sync_unlock(ctx->evt_sync);
}

/* ── Handle Resolution & Allocation ── */

static lv_obj_t *resolve_obj(wasmkit_lvgl_ctx_t *ctx, int32_t handle)
{
    if (!ctx || !ctx->enabled) {
        return NULL;
    }
    if (handle == 0) {
        return ctx->root;
    }
    if (handle < 1 || handle > WASMKIT_LVGL_MAX_OBJS) {
        return NULL;
    }
    wasmkit_lvgl_obj_t *s = &ctx->objs[handle - 1];
    return s->in_use ? s->ptr : NULL;
}

static void on_obj_delete_cb(lv_event_t *e)
{
    wasmkit_lvgl_obj_t *slot = (wasmkit_lvgl_obj_t *)lv_event_get_user_data(e);
    if (!slot) {
        return;
    }
    slot->in_use = false;
    slot->ptr = NULL;
}

static int32_t alloc_obj(wasmkit_lvgl_ctx_t *ctx, lv_obj_t *obj)
{
    if (!ctx || !obj) {
        return WASMKIT_LVGL_ERR_IO;
    }
    for (int i = 0; i < WASMKIT_LVGL_MAX_OBJS; i++) {
        if (!ctx->objs[i].in_use) {
            ctx->objs[i].in_use = true;
            ctx->objs[i].ptr = obj;
            lv_obj_add_event_cb(obj, on_obj_delete_cb, LV_EVENT_DELETE, &ctx->objs[i]);
            return i + 1;
        }
    }
    lv_obj_delete(obj);
    return WASMKIT_LVGL_ERR_NO_HANDLE;
}

static wasmkit_lvgl_style_t *resolve_style(wasmkit_lvgl_ctx_t *ctx, int32_t handle)
{
    if (!ctx || !ctx->enabled || handle < 1 || handle > WASMKIT_LVGL_MAX_STYLES) {
        return NULL;
    }
    wasmkit_lvgl_style_t *s = &ctx->styles[handle - 1];
    return s->in_use ? s : NULL;
}

static wasmkit_lvgl_img_t *resolve_img(wasmkit_lvgl_ctx_t *ctx, int32_t handle)
{
    if (!ctx || !ctx->enabled || handle < 1 || handle > WASMKIT_LVGL_MAX_IMGS) {
        return NULL;
    }
    wasmkit_lvgl_img_t *im = &ctx->imgs[handle - 1];
    return im->in_use ? im : NULL;
}

static const lv_font_t *resolve_font(wasmkit_lvgl_ctx_t *ctx, int32_t font_id)
{
    if (font_id >= WASMKIT_LV_FONT_DYNAMIC_BASE) {
        int32_t h = font_id - WASMKIT_LV_FONT_DYNAMIC_BASE + 1;
        if (ctx && h >= 1 && h <= WASMKIT_LVGL_MAX_FONTS && ctx->fonts[h - 1].in_use) {
            return ctx->fonts[h - 1].font;
        }
        return NULL;
    }
    switch (font_id) {
        case WASMKIT_LV_FONT_DEFAULT:       return LV_FONT_DEFAULT;
        case WASMKIT_LV_FONT_MONTSERRAT_12: return &lv_font_montserrat_12;
        case WASMKIT_LV_FONT_MONTSERRAT_14: return &lv_font_montserrat_14;
        case WASMKIT_LV_FONT_MONTSERRAT_16: return &lv_font_montserrat_16;
        case WASMKIT_LV_FONT_MONTSERRAT_20: return &lv_font_montserrat_20;
        case WASMKIT_LV_FONT_MONTSERRAT_24: return &lv_font_montserrat_24;
        case WASMKIT_LV_FONT_MONTSERRAT_28: return &lv_font_montserrat_28;
        case WASMKIT_LV_FONT_MONTSERRAT_32: return &lv_font_montserrat_32;
        case WASMKIT_LV_FONT_SIMSUN_14_CJK: return &lv_font_simsun_14_cjk;
        case WASMKIT_LV_FONT_SIMSUN_16_CJK: return &lv_font_simsun_16_cjk;
        default:                            return NULL;
    }
}

static char *read_guest_cstr(void *vm_ctx, uint32_t ptr, int32_t len_i, int *out_err)
{
    if (len_i < 0 || len_i > 16384 || (len_i > 0 && ptr == 0)) {
        *out_err = WASMKIT_LVGL_ERR_INVALID_ARG;
        return NULL;
    }
    size_t len = (size_t)len_i;
    char *buf = (char *)malloc(len + 1U);
    if (!buf) {
        *out_err = WASMKIT_LVGL_ERR_IO;
        return NULL;
    }
    if (len > 0 && wasmz_context_read_memory(vm_ctx, ptr, len, (uint8_t *)buf) != 0) {
        free(buf);
        *out_err = WASMKIT_LVGL_ERR_MEM_OOB;
        return NULL;
    }
    buf[len] = '\0';
    *out_err = WASMKIT_LVGL_OK;
    return buf;
}

/* ── Unified Style / Inline-Style Property Applier ── */

static int apply_prop(wasmkit_lvgl_ctx_t *ctx, lv_style_t *st, lv_obj_t *obj,
                      lv_style_selector_t sel, int32_t prop, int32_t val)
{
#define SET_INT(fn_st, fn_obj, expr) \
    do { if (st) fn_st(st, expr); else fn_obj(obj, expr, sel); } while (0)

    switch (prop) {
        case WASMKIT_LV_PROP_WIDTH:             SET_INT(lv_style_set_width, lv_obj_set_style_width, val); break;
        case WASMKIT_LV_PROP_HEIGHT:            SET_INT(lv_style_set_height, lv_obj_set_style_height, val); break;
        case WASMKIT_LV_PROP_X:                 SET_INT(lv_style_set_x, lv_obj_set_style_x, val); break;
        case WASMKIT_LV_PROP_Y:                 SET_INT(lv_style_set_y, lv_obj_set_style_y, val); break;
        case WASMKIT_LV_PROP_PAD_TOP:           SET_INT(lv_style_set_pad_top, lv_obj_set_style_pad_top, val); break;
        case WASMKIT_LV_PROP_PAD_BOTTOM:        SET_INT(lv_style_set_pad_bottom, lv_obj_set_style_pad_bottom, val); break;
        case WASMKIT_LV_PROP_PAD_LEFT:          SET_INT(lv_style_set_pad_left, lv_obj_set_style_pad_left, val); break;
        case WASMKIT_LV_PROP_PAD_RIGHT:         SET_INT(lv_style_set_pad_right, lv_obj_set_style_pad_right, val); break;
        case WASMKIT_LV_PROP_PAD_ROW:           SET_INT(lv_style_set_pad_row, lv_obj_set_style_pad_row, val); break;
        case WASMKIT_LV_PROP_PAD_COLUMN:        SET_INT(lv_style_set_pad_column, lv_obj_set_style_pad_column, val); break;
        case WASMKIT_LV_PROP_PAD_ALL:
            if (st) {
                lv_style_set_pad_all(st, val);
            } else {
                lv_obj_set_style_pad_top(obj, val, sel);
                lv_obj_set_style_pad_bottom(obj, val, sel);
                lv_obj_set_style_pad_left(obj, val, sel);
                lv_obj_set_style_pad_right(obj, val, sel);
            }
            break;
        case WASMKIT_LV_PROP_RADIUS:            SET_INT(lv_style_set_radius, lv_obj_set_style_radius, val); break;
        case WASMKIT_LV_PROP_OPA:               SET_INT(lv_style_set_opa, lv_obj_set_style_opa, (lv_opa_t)val); break;

        case WASMKIT_LV_PROP_BG_COLOR:          SET_INT(lv_style_set_bg_color, lv_obj_set_style_bg_color, lv_color_hex((uint32_t)val)); break;
        case WASMKIT_LV_PROP_BG_OPA:            SET_INT(lv_style_set_bg_opa, lv_obj_set_style_bg_opa, (lv_opa_t)val); break;
        case WASMKIT_LV_PROP_BG_GRAD_COLOR:     SET_INT(lv_style_set_bg_grad_color, lv_obj_set_style_bg_grad_color, lv_color_hex((uint32_t)val)); break;
        case WASMKIT_LV_PROP_BG_GRAD_DIR:       SET_INT(lv_style_set_bg_grad_dir, lv_obj_set_style_bg_grad_dir, (lv_grad_dir_t)val); break;
        case WASMKIT_LV_PROP_BORDER_COLOR:      SET_INT(lv_style_set_border_color, lv_obj_set_style_border_color, lv_color_hex((uint32_t)val)); break;
        case WASMKIT_LV_PROP_BORDER_WIDTH:      SET_INT(lv_style_set_border_width, lv_obj_set_style_border_width, val); break;
        case WASMKIT_LV_PROP_BORDER_OPA:        SET_INT(lv_style_set_border_opa, lv_obj_set_style_border_opa, (lv_opa_t)val); break;
        case WASMKIT_LV_PROP_BORDER_SIDE:       SET_INT(lv_style_set_border_side, lv_obj_set_style_border_side, (lv_border_side_t)val); break;
        case WASMKIT_LV_PROP_OUTLINE_COLOR:     SET_INT(lv_style_set_outline_color, lv_obj_set_style_outline_color, lv_color_hex((uint32_t)val)); break;
        case WASMKIT_LV_PROP_OUTLINE_WIDTH:     SET_INT(lv_style_set_outline_width, lv_obj_set_style_outline_width, val); break;
        case WASMKIT_LV_PROP_OUTLINE_PAD:       SET_INT(lv_style_set_outline_pad, lv_obj_set_style_outline_pad, val); break;
        case WASMKIT_LV_PROP_OUTLINE_OPA:       SET_INT(lv_style_set_outline_opa, lv_obj_set_style_outline_opa, (lv_opa_t)val); break;
        case WASMKIT_LV_PROP_SHADOW_COLOR:      SET_INT(lv_style_set_shadow_color, lv_obj_set_style_shadow_color, lv_color_hex((uint32_t)val)); break;
        case WASMKIT_LV_PROP_SHADOW_WIDTH:      SET_INT(lv_style_set_shadow_width, lv_obj_set_style_shadow_width, val); break;
        case WASMKIT_LV_PROP_SHADOW_OFS_X:      SET_INT(lv_style_set_shadow_offset_x, lv_obj_set_style_shadow_offset_x, val); break;
        case WASMKIT_LV_PROP_SHADOW_OFS_Y:      SET_INT(lv_style_set_shadow_offset_y, lv_obj_set_style_shadow_offset_y, val); break;
        case WASMKIT_LV_PROP_SHADOW_OPA:        SET_INT(lv_style_set_shadow_opa, lv_obj_set_style_shadow_opa, (lv_opa_t)val); break;

        case WASMKIT_LV_PROP_TEXT_COLOR:        SET_INT(lv_style_set_text_color, lv_obj_set_style_text_color, lv_color_hex((uint32_t)val)); break;
        case WASMKIT_LV_PROP_TEXT_OPA:          SET_INT(lv_style_set_text_opa, lv_obj_set_style_text_opa, (lv_opa_t)val); break;
        case WASMKIT_LV_PROP_TEXT_ALIGN:        SET_INT(lv_style_set_text_align, lv_obj_set_style_text_align, (lv_text_align_t)val); break;
        case WASMKIT_LV_PROP_TEXT_LETTER_SPACE: SET_INT(lv_style_set_text_letter_space, lv_obj_set_style_text_letter_space, val); break;
        case WASMKIT_LV_PROP_TEXT_LINE_SPACE:   SET_INT(lv_style_set_text_line_space, lv_obj_set_style_text_line_space, val); break;
        case WASMKIT_LV_PROP_TEXT_FONT_ID: {
            const lv_font_t *f = resolve_font(ctx, val);
            if (!f) {
                return WASMKIT_LVGL_ERR_INVALID_ARG;
            }
            SET_INT(lv_style_set_text_font, lv_obj_set_style_text_font, f);
            break;
        }

        case WASMKIT_LV_PROP_ARC_WIDTH:         SET_INT(lv_style_set_arc_width, lv_obj_set_style_arc_width, val); break;
        case WASMKIT_LV_PROP_ARC_COLOR:         SET_INT(lv_style_set_arc_color, lv_obj_set_style_arc_color, lv_color_hex((uint32_t)val)); break;
        case WASMKIT_LV_PROP_ARC_OPA:           SET_INT(lv_style_set_arc_opa, lv_obj_set_style_arc_opa, (lv_opa_t)val); break;
        case WASMKIT_LV_PROP_ARC_ROUNDED:       SET_INT(lv_style_set_arc_rounded, lv_obj_set_style_arc_rounded, val != 0); break;
        case WASMKIT_LV_PROP_LINE_WIDTH:        SET_INT(lv_style_set_line_width, lv_obj_set_style_line_width, val); break;
        case WASMKIT_LV_PROP_LINE_COLOR:        SET_INT(lv_style_set_line_color, lv_obj_set_style_line_color, lv_color_hex((uint32_t)val)); break;
        case WASMKIT_LV_PROP_LINE_OPA:          SET_INT(lv_style_set_line_opa, lv_obj_set_style_line_opa, (lv_opa_t)val); break;
        case WASMKIT_LV_PROP_LINE_ROUNDED:      SET_INT(lv_style_set_line_rounded, lv_obj_set_style_line_rounded, val != 0); break;
        case WASMKIT_LV_PROP_IMG_RECOLOR:       SET_INT(lv_style_set_image_recolor, lv_obj_set_style_image_recolor, lv_color_hex((uint32_t)val)); break;
        case WASMKIT_LV_PROP_IMG_RECOLOR_OPA:   SET_INT(lv_style_set_image_recolor_opa, lv_obj_set_style_image_recolor_opa, (lv_opa_t)val); break;

        case WASMKIT_LV_PROP_FLEX_FLOW:         SET_INT(lv_style_set_flex_flow, lv_obj_set_style_flex_flow, (lv_flex_flow_t)val); break;
        case WASMKIT_LV_PROP_FLEX_MAIN_PLACE:   SET_INT(lv_style_set_flex_main_place, lv_obj_set_style_flex_main_place, (lv_flex_align_t)val); break;
        case WASMKIT_LV_PROP_FLEX_CROSS_PLACE:  SET_INT(lv_style_set_flex_cross_place, lv_obj_set_style_flex_cross_place, (lv_flex_align_t)val); break;
        case WASMKIT_LV_PROP_FLEX_TRACK_PLACE:  SET_INT(lv_style_set_flex_track_place, lv_obj_set_style_flex_track_place, (lv_flex_align_t)val); break;
        case WASMKIT_LV_PROP_FLEX_GROW:         SET_INT(lv_style_set_flex_grow, lv_obj_set_style_flex_grow, (uint8_t)val); break;
        case WASMKIT_LV_PROP_CLIP_CORNER:       SET_INT(lv_style_set_clip_corner, lv_obj_set_style_clip_corner, val != 0); break;

        default:
            return WASMKIT_LVGL_ERR_INVALID_ARG;
    }
#undef SET_INT
    return WASMKIT_LVGL_OK;
}

/* ── Event & Timer Trampolines (enqueue only; never re-enter Wasm VM) ── */

static void lvgl_obj_event_trampoline(lv_event_t *e)
{
    wasmkit_lvgl_listener_t *lst = (wasmkit_lvgl_listener_t *)lv_event_get_user_data(e);
    if (!lst || !lst->in_use || !lst->ctx) {
        return;
    }
    lv_obj_t *target = lv_event_get_target_obj(e);
    int32_t value = 0;
    if (target) {
        if (lv_obj_check_type(target, &lv_slider_class)) {
            value = lv_slider_get_value(target);
        } else if (lv_obj_check_type(target, &lv_arc_class)) {
            value = lv_arc_get_value(target);
        } else if (lv_obj_check_type(target, &lv_switch_class) ||
                   lv_obj_check_type(target, &lv_checkbox_class)) {
            value = lv_obj_has_state(target, LV_STATE_CHECKED) ? 1 : 0;
        } else if (lv_obj_check_type(target, &lv_dropdown_class)) {
            value = (int32_t)lv_dropdown_get_selected(target);
        }
    }
    push_event(lst->ctx, lst->cb_id, lst->obj_h, (int32_t)lv_event_get_code(e), value);
}

static void lvgl_timer_trampoline(lv_timer_t *t)
{
    wasmkit_lvgl_timer_t *ts = (wasmkit_lvgl_timer_t *)lv_timer_get_user_data(t);
    if (!ts || !ts->in_use || !ts->ctx) {
        return;
    }
    int32_t handle = (int32_t)(ts - ts->ctx->timers) + 1;
    push_event(ts->ctx, ts->cb_id, handle, 0, 0);
}

/* ── Public Lifecycle & Reactor Pump ── */

void wasmkit_lvgl_ctx_init(wasmkit_lvgl_ctx_t *ctx, bool enabled, lv_display_t *disp)
{
    memset(ctx, 0, sizeof(*ctx));
    ctx->enabled = enabled && (disp != NULL);
    ctx->disp = disp;
    if (!ctx->enabled) {
        return;
    }
    ctx->evt_sync = wasmkit_lvgl_evt_sync_create();

    wasmkit_lvgl_port_lock();
    lv_obj_t *scr = lv_display_get_screen_active(disp);
    if (scr) {
        lv_obj_t *root = lv_obj_create(scr);
        lv_obj_remove_style_all(root);
        lv_obj_set_size(root, LV_PCT(100), LV_PCT(100));
        lv_obj_set_pos(root, 0, 0);
        ctx->root = root;
    }
    wasmkit_lvgl_port_unlock();
}

void wasmkit_lvgl_ctx_cleanup(wasmkit_lvgl_ctx_t *ctx)
{
    if (!ctx) {
        return;
    }
    if (ctx->enabled) {
        wasmkit_lvgl_port_lock();

        for (int i = 0; i < WASMKIT_LVGL_MAX_TIMERS; i++) {
            if (ctx->timers[i].in_use) {
                if (ctx->timers[i].ptr) {
                    lv_timer_delete(ctx->timers[i].ptr);
                }
                ctx->timers[i].in_use = false;
                ctx->timers[i].ptr = NULL;
            }
        }

        for (int i = 0; i < WASMKIT_LVGL_MAX_LISTENERS; i++) {
            ctx->listeners[i].in_use = false;
        }

        if (ctx->root) {
            /* LV_EVENT_DELETE callback automatically marks ctx->objs[] entries unused */
            lv_obj_delete(ctx->root);
            ctx->root = NULL;
        }

        for (int i = 0; i < WASMKIT_LVGL_MAX_OBJS; i++) {
            ctx->objs[i].in_use = false;
            ctx->objs[i].ptr = NULL;
        }

        for (int i = 0; i < WASMKIT_LVGL_MAX_GROUPS; i++) {
            if (ctx->groups[i].in_use && ctx->groups[i].ptr) {
                lv_group_delete(ctx->groups[i].ptr);
                ctx->groups[i].in_use = false;
                ctx->groups[i].ptr = NULL;
            }
        }

        for (int i = 0; i < WASMKIT_LVGL_MAX_STYLES; i++) {
            if (ctx->styles[i].in_use) {
                lv_style_reset(&ctx->styles[i].style);
                ctx->styles[i].in_use = false;
            }
        }

        for (int i = 0; i < WASMKIT_LVGL_MAX_IMGS; i++) {
            if (ctx->imgs[i].in_use) {
                free(ctx->imgs[i].pixels);
                ctx->imgs[i].pixels = NULL;
                ctx->imgs[i].in_use = false;
            }
        }

        for (int i = 0; i < WASMKIT_LVGL_MAX_FONTS; i++) {
            if (ctx->fonts[i].in_use) {
                if (ctx->fonts[i].font) {
                    if (ctx->fonts[i].kind == 1) {
                        lv_binfont_destroy(ctx->fonts[i].font);
                    } else if (ctx->fonts[i].kind == 2) {
                        lv_tiny_ttf_destroy(ctx->fonts[i].font);
                    }
                }
                free(ctx->fonts[i].data);
                ctx->fonts[i].data = NULL;
                ctx->fonts[i].font = NULL;
                ctx->fonts[i].in_use = false;
            }
        }

        wasmkit_lvgl_port_unlock();
    }

    clear_events(ctx);
    if (ctx->evt_sync) {
        wasmkit_lvgl_evt_sync_destroy(ctx->evt_sync);
        ctx->evt_sync = NULL;
    }
    ctx->enabled = false;
}

void wasmkit_lvgl_request_stop(wasmkit_lvgl_ctx_t *ctx)
{
    if (!ctx) {
        return;
    }
    ctx->stop_requested = true;
    if (ctx->evt_sync) {
        wasmkit_lvgl_evt_sync_lock(ctx->evt_sync);
        wasmkit_lvgl_evt_sync_signal(ctx->evt_sync);
        wasmkit_lvgl_evt_sync_unlock(ctx->evt_sync);
    }
}

wasmz_error_t *wasmkit_lvgl_pump_reactor(wasmz_instance_t *inst, wasmkit_lvgl_ctx_t *ctx,
                                         int32_t timeout_ms, int32_t *out_dispatched)
{
    if (out_dispatched) {
        *out_dispatched = 0;
    }
    if (!inst || !ctx || !ctx->enabled || ctx->stop_requested) {
        return NULL;
    }

    wasmkit_lvgl_event_t ev;
    if (!pop_event(ctx, &ev)) {
        if (timeout_ms == 0) {
            return NULL;
        }
        wasmkit_lvgl_evt_sync_wait(ctx->evt_sync, timeout_ms);
        if (ctx->stop_requested || !pop_event(ctx, &ev)) {
            return NULL;
        }
    }

    int32_t count = 0;
    do {
        if (ctx->stop_requested) {
            break;
        }
        wasmz_val_t args[4] = {
            wasmz_val_i32(ev.cb_id),
            wasmz_val_i32(ev.obj_h),
            wasmz_val_i32(ev.code),
            wasmz_val_i32(ev.value),
        };
        wasmz_val_t res = wasmz_val_i32(0);
        wasmz_error_t *err = wasmz_instance_call(inst, "on_event", args, 4, &res, 1);
        if (err) {
            return err;
        }
        count++;
    } while (pop_event(ctx, &ev));

    if (out_dispatched) {
        *out_dispatched = count;
    }
    return NULL;
}

/* ── Host Imports: System / Display / Events / Timers ── */

static int host_screen_active(void *hd, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *results, size_t rc)
{
    (void)vm; (void)p; (void)pc;
    wasmkit_lvgl_ctx_t *ctx = (wasmkit_lvgl_ctx_t *)hd;
    if (!ctx || rc != 1) LV_RET_I32(WASMKIT_LVGL_ERR_INVALID_ARG);
    if (!ctx->enabled) LV_RET_I32(WASMKIT_LVGL_ERR_UNSUPPORTED);
    LV_RET_I32(0);
}

static int host_obj_clean(void *hd, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *results, size_t rc)
{
    (void)vm;
    wasmkit_lvgl_ctx_t *ctx = (wasmkit_lvgl_ctx_t *)hd;
    if (!ctx || pc != 1 || rc != 1) LV_RET_I32(WASMKIT_LVGL_ERR_INVALID_ARG);
    wasmkit_lvgl_port_lock();
    lv_obj_t *obj = resolve_obj(ctx, p[0].of.i32);
    if (!obj) {
        wasmkit_lvgl_port_unlock();
        LV_RET_I32(WASMKIT_LVGL_ERR_INVALID_ARG);
    }
    lv_obj_clean(obj);
    wasmkit_lvgl_port_unlock();
    LV_RET_I32(WASMKIT_LVGL_OK);
}

static int host_disp_hor_res(void *hd, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *results, size_t rc)
{
    (void)vm; (void)p; (void)pc;
    wasmkit_lvgl_ctx_t *ctx = (wasmkit_lvgl_ctx_t *)hd;
    if (!ctx || !ctx->enabled || !ctx->disp || rc != 1) LV_RET_I32(WASMKIT_LVGL_ERR_INVALID_ARG);
    wasmkit_lvgl_port_lock();
    int32_t res = lv_display_get_horizontal_resolution(ctx->disp);
    wasmkit_lvgl_port_unlock();
    LV_RET_I32(res);
}

static int host_disp_ver_res(void *hd, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *results, size_t rc)
{
    (void)vm; (void)p; (void)pc;
    wasmkit_lvgl_ctx_t *ctx = (wasmkit_lvgl_ctx_t *)hd;
    if (!ctx || !ctx->enabled || !ctx->disp || rc != 1) LV_RET_I32(WASMKIT_LVGL_ERR_INVALID_ARG);
    wasmkit_lvgl_port_lock();
    int32_t res = lv_display_get_vertical_resolution(ctx->disp);
    wasmkit_lvgl_port_unlock();
    LV_RET_I32(res);
}

static int host_poll_event(void *hd, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *results, size_t rc)
{
    wasmkit_lvgl_ctx_t *ctx = (wasmkit_lvgl_ctx_t *)hd;
    if (!ctx || !ctx->enabled || pc != 1 || rc != 1) LV_RET_I32(WASMKIT_LVGL_ERR_INVALID_ARG);
    wasmkit_lvgl_event_t ev;
    if (!pop_event(ctx, &ev)) {
        LV_RET_I32(0);
    }
    if (wasmz_context_write_memory(vm, (uint32_t)p[0].of.i32, (const uint8_t *)&ev, sizeof(ev)) != 0) {
        LV_RET_I32(WASMKIT_LVGL_ERR_MEM_OOB);
    }
    LV_RET_I32(1);
}

static int host_wait_event(void *hd, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *results, size_t rc)
{
    wasmkit_lvgl_ctx_t *ctx = (wasmkit_lvgl_ctx_t *)hd;
    if (!ctx || !ctx->enabled || pc != 2 || rc != 1) LV_RET_I32(WASMKIT_LVGL_ERR_INVALID_ARG);
    if (ctx->stop_requested) {
        wasmz_context_trap(vm, "app stopped");
        return 1;
    }
    wasmkit_lvgl_event_t ev;
    if (!pop_event(ctx, &ev)) {
        wasmkit_lvgl_evt_sync_wait(ctx->evt_sync, p[1].of.i32);
        if (ctx->stop_requested) {
            wasmz_context_trap(vm, "app stopped");
            return 1;
        }
        if (!pop_event(ctx, &ev)) {
            LV_RET_I32(0);
        }
    }
    if (wasmz_context_write_memory(vm, (uint32_t)p[0].of.i32, (const uint8_t *)&ev, sizeof(ev)) != 0) {
        LV_RET_I32(WASMKIT_LVGL_ERR_MEM_OOB);
    }
    LV_RET_I32(1);
}

static int host_timer_create(void *hd, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *results, size_t rc)
{
    (void)vm;
    wasmkit_lvgl_ctx_t *ctx = (wasmkit_lvgl_ctx_t *)hd;
    if (!ctx || !ctx->enabled || pc != 2 || rc != 1 || p[0].of.i32 <= 0) LV_RET_I32(WASMKIT_LVGL_ERR_INVALID_ARG);

    wasmkit_lvgl_port_lock();
    int idx = -1;
    for (int i = 0; i < WASMKIT_LVGL_MAX_TIMERS; i++) {
        if (!ctx->timers[i].in_use) {
            idx = i;
            break;
        }
    }
    if (idx < 0) {
        wasmkit_lvgl_port_unlock();
        LV_RET_I32(WASMKIT_LVGL_ERR_NO_HANDLE);
    }
    ctx->timers[idx].in_use = true;
    ctx->timers[idx].ctx = ctx;
    ctx->timers[idx].cb_id = p[1].of.i32;
    ctx->timers[idx].ptr = lv_timer_create(lvgl_timer_trampoline, (uint32_t)p[0].of.i32, &ctx->timers[idx]);
    if (!ctx->timers[idx].ptr) {
        ctx->timers[idx].in_use = false;
        wasmkit_lvgl_port_unlock();
        LV_RET_I32(WASMKIT_LVGL_ERR_IO);
    }
    wasmkit_lvgl_port_unlock();
    LV_RET_I32(idx + 1);
}

static int host_timer_delete(void *hd, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *results, size_t rc)
{
    (void)vm;
    wasmkit_lvgl_ctx_t *ctx = (wasmkit_lvgl_ctx_t *)hd;
    int32_t h = (pc == 1) ? p[0].of.i32 : -1;
    if (!ctx || !ctx->enabled || rc != 1 || h < 1 || h > WASMKIT_LVGL_MAX_TIMERS) LV_RET_I32(WASMKIT_LVGL_ERR_INVALID_ARG);
    wasmkit_lvgl_port_lock();
    wasmkit_lvgl_timer_t *ts = &ctx->timers[h - 1];
    if (!ts->in_use) {
        wasmkit_lvgl_port_unlock();
        LV_RET_I32(WASMKIT_LVGL_ERR_INVALID_ARG);
    }
    if (ts->ptr) lv_timer_delete(ts->ptr);
    ts->in_use = false;
    ts->ptr = NULL;
    wasmkit_lvgl_port_unlock();
    LV_RET_I32(WASMKIT_LVGL_OK);
}

/* ── Host Imports: Base Objects & Flex Layout ── */

typedef lv_obj_t *(*widget_ctor_t)(lv_obj_t *parent);

static int create_widget_with(void *hd, const wasmz_val_t *p, size_t pc, wasmz_val_t *results, size_t rc, widget_ctor_t ctor)
{
    wasmkit_lvgl_ctx_t *ctx = (wasmkit_lvgl_ctx_t *)hd;
    if (!ctx || !ctx->enabled || pc != 1 || rc != 1) LV_RET_I32(WASMKIT_LVGL_ERR_INVALID_ARG);
    wasmkit_lvgl_port_lock();
    lv_obj_t *parent = resolve_obj(ctx, p[0].of.i32);
    if (!parent) {
        wasmkit_lvgl_port_unlock();
        LV_RET_I32(WASMKIT_LVGL_ERR_INVALID_ARG);
    }
    lv_obj_t *obj = ctor(parent);
    int32_t h = alloc_obj(ctx, obj);
    wasmkit_lvgl_port_unlock();
    LV_RET_I32(h);
}

static int host_obj_create(void *hd, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *results, size_t rc)
{ (void)vm; return create_widget_with(hd, p, pc, results, rc, lv_obj_create); }
static int host_label_create(void *hd, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *results, size_t rc)
{ (void)vm; return create_widget_with(hd, p, pc, results, rc, lv_label_create); }
static int host_btn_create(void *hd, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *results, size_t rc)
{ (void)vm; return create_widget_with(hd, p, pc, results, rc, lv_button_create); }
static int host_switch_create(void *hd, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *results, size_t rc)
{ (void)vm; return create_widget_with(hd, p, pc, results, rc, lv_switch_create); }
static int host_checkbox_create(void *hd, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *results, size_t rc)
{ (void)vm; return create_widget_with(hd, p, pc, results, rc, lv_checkbox_create); }
static int host_bar_create(void *hd, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *results, size_t rc)
{ (void)vm; return create_widget_with(hd, p, pc, results, rc, lv_bar_create); }
static int host_slider_create(void *hd, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *results, size_t rc)
{ (void)vm; return create_widget_with(hd, p, pc, results, rc, lv_slider_create); }
static int host_arc_create(void *hd, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *results, size_t rc)
{ (void)vm; return create_widget_with(hd, p, pc, results, rc, lv_arc_create); }
static int host_spinner_create(void *hd, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *results, size_t rc)
{ (void)vm; return create_widget_with(hd, p, pc, results, rc, lv_spinner_create); }
static int host_led_create(void *hd, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *results, size_t rc)
{ (void)vm; return create_widget_with(hd, p, pc, results, rc, lv_led_create); }
static int host_list_create(void *hd, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *results, size_t rc)
{ (void)vm; return create_widget_with(hd, p, pc, results, rc, lv_list_create); }
static int host_dropdown_create(void *hd, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *results, size_t rc)
{ (void)vm; return create_widget_with(hd, p, pc, results, rc, lv_dropdown_create); }
static int host_chart_create(void *hd, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *results, size_t rc)
{ (void)vm; return create_widget_with(hd, p, pc, results, rc, lv_chart_create); }
static int host_img_create(void *hd, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *results, size_t rc)
{ (void)vm; return create_widget_with(hd, p, pc, results, rc, lv_image_create); }

static int host_obj_delete(void *hd, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *results, size_t rc)
{
    (void)vm;
    wasmkit_lvgl_ctx_t *ctx = (wasmkit_lvgl_ctx_t *)hd;
    if (!ctx || pc != 1 || rc != 1 || p[0].of.i32 <= 0) LV_RET_I32(WASMKIT_LVGL_ERR_INVALID_ARG);
    wasmkit_lvgl_port_lock();
    lv_obj_t *obj = resolve_obj(ctx, p[0].of.i32);
    if (!obj) {
        wasmkit_lvgl_port_unlock();
        LV_RET_I32(WASMKIT_LVGL_ERR_INVALID_ARG);
    }
    lv_obj_delete(obj);
    wasmkit_lvgl_port_unlock();
    LV_RET_I32(WASMKIT_LVGL_OK);
}

static int host_obj_set_pos(void *hd, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *results, size_t rc)
{
    (void)vm;
    wasmkit_lvgl_ctx_t *ctx = (wasmkit_lvgl_ctx_t *)hd;
    if (!ctx || pc != 3 || rc != 1) LV_RET_I32(WASMKIT_LVGL_ERR_INVALID_ARG);
    wasmkit_lvgl_port_lock();
    lv_obj_t *obj = resolve_obj(ctx, p[0].of.i32);
    if (!obj) { wasmkit_lvgl_port_unlock(); LV_RET_I32(WASMKIT_LVGL_ERR_INVALID_ARG); }
    lv_obj_set_pos(obj, p[1].of.i32, p[2].of.i32);
    wasmkit_lvgl_port_unlock();
    LV_RET_I32(WASMKIT_LVGL_OK);
}

static int host_obj_set_size(void *hd, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *results, size_t rc)
{
    (void)vm;
    wasmkit_lvgl_ctx_t *ctx = (wasmkit_lvgl_ctx_t *)hd;
    if (!ctx || pc != 3 || rc != 1) LV_RET_I32(WASMKIT_LVGL_ERR_INVALID_ARG);
    wasmkit_lvgl_port_lock();
    lv_obj_t *obj = resolve_obj(ctx, p[0].of.i32);
    if (!obj) { wasmkit_lvgl_port_unlock(); LV_RET_I32(WASMKIT_LVGL_ERR_INVALID_ARG); }
    lv_obj_set_size(obj, p[1].of.i32, p[2].of.i32);
    wasmkit_lvgl_port_unlock();
    LV_RET_I32(WASMKIT_LVGL_OK);
}

static int host_obj_align(void *hd, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *results, size_t rc)
{
    (void)vm;
    wasmkit_lvgl_ctx_t *ctx = (wasmkit_lvgl_ctx_t *)hd;
    if (!ctx || pc != 4 || rc != 1) LV_RET_I32(WASMKIT_LVGL_ERR_INVALID_ARG);
    wasmkit_lvgl_port_lock();
    lv_obj_t *obj = resolve_obj(ctx, p[0].of.i32);
    if (!obj) { wasmkit_lvgl_port_unlock(); LV_RET_I32(WASMKIT_LVGL_ERR_INVALID_ARG); }
    lv_obj_align(obj, (lv_align_t)p[1].of.i32, p[2].of.i32, p[3].of.i32);
    wasmkit_lvgl_port_unlock();
    LV_RET_I32(WASMKIT_LVGL_OK);
}

static int host_obj_align_to(void *hd, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *results, size_t rc)
{
    (void)vm;
    wasmkit_lvgl_ctx_t *ctx = (wasmkit_lvgl_ctx_t *)hd;
    if (!ctx || pc != 5 || rc != 1) LV_RET_I32(WASMKIT_LVGL_ERR_INVALID_ARG);
    wasmkit_lvgl_port_lock();
    lv_obj_t *obj = resolve_obj(ctx, p[0].of.i32);
    lv_obj_t *base = resolve_obj(ctx, p[1].of.i32);
    if (!obj || !base) { wasmkit_lvgl_port_unlock(); LV_RET_I32(WASMKIT_LVGL_ERR_INVALID_ARG); }
    lv_obj_align_to(obj, base, (lv_align_t)p[2].of.i32, p[3].of.i32, p[4].of.i32);
    wasmkit_lvgl_port_unlock();
    LV_RET_I32(WASMKIT_LVGL_OK);
}

static int host_obj_flag_state(void *hd, const wasmz_val_t *p, size_t pc, wasmz_val_t *results, size_t rc,
                               bool is_state, bool add)
{
    wasmkit_lvgl_ctx_t *ctx = (wasmkit_lvgl_ctx_t *)hd;
    if (!ctx || pc != 2 || rc != 1) LV_RET_I32(WASMKIT_LVGL_ERR_INVALID_ARG);
    wasmkit_lvgl_port_lock();
    lv_obj_t *obj = resolve_obj(ctx, p[0].of.i32);
    if (!obj) { wasmkit_lvgl_port_unlock(); LV_RET_I32(WASMKIT_LVGL_ERR_INVALID_ARG); }
    if (is_state) {
        if (add) lv_obj_add_state(obj, (lv_state_t)p[1].of.i32);
        else     lv_obj_remove_state(obj, (lv_state_t)p[1].of.i32);
    } else {
        if (add) lv_obj_add_flag(obj, (lv_obj_flag_t)p[1].of.i32);
        else     lv_obj_remove_flag(obj, (lv_obj_flag_t)p[1].of.i32);
    }
    wasmkit_lvgl_port_unlock();
    LV_RET_I32(WASMKIT_LVGL_OK);
}

static int host_obj_add_flag(void *hd, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *r, size_t rc)
{ (void)vm; return host_obj_flag_state(hd, p, pc, r, rc, false, true); }
static int host_obj_remove_flag(void *hd, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *r, size_t rc)
{ (void)vm; return host_obj_flag_state(hd, p, pc, r, rc, false, false); }
static int host_obj_add_state(void *hd, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *r, size_t rc)
{ (void)vm; return host_obj_flag_state(hd, p, pc, r, rc, true, true); }
static int host_obj_remove_state(void *hd, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *r, size_t rc)
{ (void)vm; return host_obj_flag_state(hd, p, pc, r, rc, true, false); }

static int host_obj_set_flex_flow(void *hd, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *results, size_t rc)
{
    (void)vm;
    wasmkit_lvgl_ctx_t *ctx = (wasmkit_lvgl_ctx_t *)hd;
    if (!ctx || pc != 2 || rc != 1) LV_RET_I32(WASMKIT_LVGL_ERR_INVALID_ARG);
    wasmkit_lvgl_port_lock();
    lv_obj_t *obj = resolve_obj(ctx, p[0].of.i32);
    if (!obj) { wasmkit_lvgl_port_unlock(); LV_RET_I32(WASMKIT_LVGL_ERR_INVALID_ARG); }
    lv_obj_set_flex_flow(obj, (lv_flex_flow_t)p[1].of.i32);
    wasmkit_lvgl_port_unlock();
    LV_RET_I32(WASMKIT_LVGL_OK);
}

static int host_obj_set_flex_align(void *hd, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *results, size_t rc)
{
    (void)vm;
    wasmkit_lvgl_ctx_t *ctx = (wasmkit_lvgl_ctx_t *)hd;
    if (!ctx || pc != 4 || rc != 1) LV_RET_I32(WASMKIT_LVGL_ERR_INVALID_ARG);
    wasmkit_lvgl_port_lock();
    lv_obj_t *obj = resolve_obj(ctx, p[0].of.i32);
    if (!obj) { wasmkit_lvgl_port_unlock(); LV_RET_I32(WASMKIT_LVGL_ERR_INVALID_ARG); }
    lv_obj_set_flex_align(obj, (lv_flex_align_t)p[1].of.i32, (lv_flex_align_t)p[2].of.i32, (lv_flex_align_t)p[3].of.i32);
    wasmkit_lvgl_port_unlock();
    LV_RET_I32(WASMKIT_LVGL_OK);
}

static int host_obj_set_flex_grow(void *hd, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *results, size_t rc)
{
    (void)vm;
    wasmkit_lvgl_ctx_t *ctx = (wasmkit_lvgl_ctx_t *)hd;
    if (!ctx || pc != 2 || rc != 1) LV_RET_I32(WASMKIT_LVGL_ERR_INVALID_ARG);
    wasmkit_lvgl_port_lock();
    lv_obj_t *obj = resolve_obj(ctx, p[0].of.i32);
    if (!obj) { wasmkit_lvgl_port_unlock(); LV_RET_I32(WASMKIT_LVGL_ERR_INVALID_ARG); }
    lv_obj_set_flex_grow(obj, (uint8_t)p[1].of.i32);
    wasmkit_lvgl_port_unlock();
    LV_RET_I32(WASMKIT_LVGL_OK);
}

static int host_obj_add_event(void *hd, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *results, size_t rc)
{
    (void)vm;
    wasmkit_lvgl_ctx_t *ctx = (wasmkit_lvgl_ctx_t *)hd;
    if (!ctx || pc != 3 || rc != 1) LV_RET_I32(WASMKIT_LVGL_ERR_INVALID_ARG);
    wasmkit_lvgl_port_lock();
    lv_obj_t *obj = resolve_obj(ctx, p[0].of.i32);
    if (!obj) { wasmkit_lvgl_port_unlock(); LV_RET_I32(WASMKIT_LVGL_ERR_INVALID_ARG); }
    int idx = -1;
    for (int i = 0; i < WASMKIT_LVGL_MAX_LISTENERS; i++) {
        if (!ctx->listeners[i].in_use) {
            idx = i;
            break;
        }
    }
    if (idx < 0) {
        wasmkit_lvgl_port_unlock();
        LV_RET_I32(WASMKIT_LVGL_ERR_NO_HANDLE);
    }
    ctx->listeners[idx].in_use = true;
    ctx->listeners[idx].ctx = ctx;
    ctx->listeners[idx].obj_h = p[0].of.i32;
    ctx->listeners[idx].code = p[1].of.i32;
    ctx->listeners[idx].cb_id = p[2].of.i32;
    lv_obj_add_event_cb(obj, lvgl_obj_event_trampoline, (lv_event_code_t)p[1].of.i32, &ctx->listeners[idx]);
    wasmkit_lvgl_port_unlock();
    LV_RET_I32(WASMKIT_LVGL_OK);
}

/* ── Host Imports: Style Engine ── */

static int host_style_create(void *hd, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *results, size_t rc)
{
    (void)vm; (void)p; (void)pc;
    wasmkit_lvgl_ctx_t *ctx = (wasmkit_lvgl_ctx_t *)hd;
    if (!ctx || !ctx->enabled || rc != 1) LV_RET_I32(WASMKIT_LVGL_ERR_INVALID_ARG);
    wasmkit_lvgl_port_lock();
    int idx = -1;
    for (int i = 0; i < WASMKIT_LVGL_MAX_STYLES; i++) {
        if (!ctx->styles[i].in_use) {
            idx = i;
            break;
        }
    }
    if (idx < 0) { wasmkit_lvgl_port_unlock(); LV_RET_I32(WASMKIT_LVGL_ERR_NO_HANDLE); }
    ctx->styles[idx].in_use = true;
    lv_style_init(&ctx->styles[idx].style);
    wasmkit_lvgl_port_unlock();
    LV_RET_I32(idx + 1);
}

static int host_style_delete(void *hd, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *results, size_t rc)
{
    (void)vm;
    wasmkit_lvgl_ctx_t *ctx = (wasmkit_lvgl_ctx_t *)hd;
    if (!ctx || pc != 1 || rc != 1) LV_RET_I32(WASMKIT_LVGL_ERR_INVALID_ARG);
    wasmkit_lvgl_port_lock();
    wasmkit_lvgl_style_t *s = resolve_style(ctx, p[0].of.i32);
    if (!s) { wasmkit_lvgl_port_unlock(); LV_RET_I32(WASMKIT_LVGL_ERR_INVALID_ARG); }
    lv_style_reset(&s->style);
    s->in_use = false;
    wasmkit_lvgl_port_unlock();
    LV_RET_I32(WASMKIT_LVGL_OK);
}

static int host_style_set_i32(void *hd, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *results, size_t rc)
{
    (void)vm;
    wasmkit_lvgl_ctx_t *ctx = (wasmkit_lvgl_ctx_t *)hd;
    if (!ctx || pc != 3 || rc != 1) LV_RET_I32(WASMKIT_LVGL_ERR_INVALID_ARG);
    wasmkit_lvgl_port_lock();
    wasmkit_lvgl_style_t *s = resolve_style(ctx, p[0].of.i32);
    int r = s ? apply_prop(ctx, &s->style, NULL, 0, p[1].of.i32, p[2].of.i32) : WASMKIT_LVGL_ERR_INVALID_ARG;
    wasmkit_lvgl_port_unlock();
    LV_RET_I32(r);
}

static int host_obj_add_style(void *hd, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *results, size_t rc)
{
    (void)vm;
    wasmkit_lvgl_ctx_t *ctx = (wasmkit_lvgl_ctx_t *)hd;
    if (!ctx || pc != 3 || rc != 1) LV_RET_I32(WASMKIT_LVGL_ERR_INVALID_ARG);
    wasmkit_lvgl_port_lock();
    lv_obj_t *obj = resolve_obj(ctx, p[0].of.i32);
    wasmkit_lvgl_style_t *s = resolve_style(ctx, p[1].of.i32);
    if (!obj || !s) { wasmkit_lvgl_port_unlock(); LV_RET_I32(WASMKIT_LVGL_ERR_INVALID_ARG); }
    lv_obj_add_style(obj, &s->style, (lv_style_selector_t)p[2].of.i32);
    wasmkit_lvgl_port_unlock();
    LV_RET_I32(WASMKIT_LVGL_OK);
}

static int host_obj_set_style_i32(void *hd, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *results, size_t rc)
{
    (void)vm;
    wasmkit_lvgl_ctx_t *ctx = (wasmkit_lvgl_ctx_t *)hd;
    if (!ctx || pc != 4 || rc != 1) LV_RET_I32(WASMKIT_LVGL_ERR_INVALID_ARG);
    wasmkit_lvgl_port_lock();
    lv_obj_t *obj = resolve_obj(ctx, p[0].of.i32);
    int r = obj ? apply_prop(ctx, NULL, obj, (lv_style_selector_t)p[3].of.i32, p[1].of.i32, p[2].of.i32)
                : WASMKIT_LVGL_ERR_INVALID_ARG;
    wasmkit_lvgl_port_unlock();
    LV_RET_I32(r);
}

/* ── Host Imports: Widget-Specific Operations ── */

static int host_label_set_text(void *hd, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *results, size_t rc)
{
    wasmkit_lvgl_ctx_t *ctx = (wasmkit_lvgl_ctx_t *)hd;
    if (!ctx || pc != 3 || rc != 1) LV_RET_I32(WASMKIT_LVGL_ERR_INVALID_ARG);
    int err = 0;
    char *txt = read_guest_cstr(vm, (uint32_t)p[1].of.i32, p[2].of.i32, &err);
    if (!txt) LV_RET_I32(err);
    wasmkit_lvgl_port_lock();
    lv_obj_t *obj = resolve_obj(ctx, p[0].of.i32);
    if (!obj) { wasmkit_lvgl_port_unlock(); free(txt); LV_RET_I32(WASMKIT_LVGL_ERR_INVALID_ARG); }
    lv_label_set_text(obj, txt);
    wasmkit_lvgl_port_unlock();
    free(txt);
    LV_RET_I32(WASMKIT_LVGL_OK);
}

static int host_label_set_long_mode(void *hd, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *results, size_t rc)
{
    (void)vm;
    wasmkit_lvgl_ctx_t *ctx = (wasmkit_lvgl_ctx_t *)hd;
    if (!ctx || pc != 2 || rc != 1) LV_RET_I32(WASMKIT_LVGL_ERR_INVALID_ARG);
    wasmkit_lvgl_port_lock();
    lv_obj_t *obj = resolve_obj(ctx, p[0].of.i32);
    if (!obj) { wasmkit_lvgl_port_unlock(); LV_RET_I32(WASMKIT_LVGL_ERR_INVALID_ARG); }
    lv_label_set_long_mode(obj, (lv_label_long_mode_t)p[1].of.i32);
    wasmkit_lvgl_port_unlock();
    LV_RET_I32(WASMKIT_LVGL_OK);
}

static int host_checkbox_set_text(void *hd, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *results, size_t rc)
{
    wasmkit_lvgl_ctx_t *ctx = (wasmkit_lvgl_ctx_t *)hd;
    if (!ctx || pc != 3 || rc != 1) LV_RET_I32(WASMKIT_LVGL_ERR_INVALID_ARG);
    int err = 0;
    char *txt = read_guest_cstr(vm, (uint32_t)p[1].of.i32, p[2].of.i32, &err);
    if (!txt) LV_RET_I32(err);
    wasmkit_lvgl_port_lock();
    lv_obj_t *obj = resolve_obj(ctx, p[0].of.i32);
    if (!obj) { wasmkit_lvgl_port_unlock(); free(txt); LV_RET_I32(WASMKIT_LVGL_ERR_INVALID_ARG); }
    lv_checkbox_set_text(obj, txt);
    wasmkit_lvgl_port_unlock();
    free(txt);
    LV_RET_I32(WASMKIT_LVGL_OK);
}

static int host_bar_set_range(void *hd, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *results, size_t rc)
{
    (void)vm;
    wasmkit_lvgl_ctx_t *ctx = (wasmkit_lvgl_ctx_t *)hd;
    if (!ctx || pc != 3 || rc != 1) LV_RET_I32(WASMKIT_LVGL_ERR_INVALID_ARG);
    wasmkit_lvgl_port_lock();
    lv_obj_t *obj = resolve_obj(ctx, p[0].of.i32);
    if (!obj) { wasmkit_lvgl_port_unlock(); LV_RET_I32(WASMKIT_LVGL_ERR_INVALID_ARG); }
    lv_bar_set_range(obj, p[1].of.i32, p[2].of.i32);
    wasmkit_lvgl_port_unlock();
    LV_RET_I32(WASMKIT_LVGL_OK);
}

static int host_bar_set_value(void *hd, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *results, size_t rc)
{
    (void)vm;
    wasmkit_lvgl_ctx_t *ctx = (wasmkit_lvgl_ctx_t *)hd;
    if (!ctx || pc != 3 || rc != 1) LV_RET_I32(WASMKIT_LVGL_ERR_INVALID_ARG);
    wasmkit_lvgl_port_lock();
    lv_obj_t *obj = resolve_obj(ctx, p[0].of.i32);
    if (!obj) { wasmkit_lvgl_port_unlock(); LV_RET_I32(WASMKIT_LVGL_ERR_INVALID_ARG); }
    lv_bar_set_value(obj, p[1].of.i32, p[2].of.i32 ? LV_ANIM_ON : LV_ANIM_OFF);
    wasmkit_lvgl_port_unlock();
    LV_RET_I32(WASMKIT_LVGL_OK);
}

static int host_slider_set_range(void *hd, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *results, size_t rc)
{
    (void)vm;
    wasmkit_lvgl_ctx_t *ctx = (wasmkit_lvgl_ctx_t *)hd;
    if (!ctx || pc != 3 || rc != 1) LV_RET_I32(WASMKIT_LVGL_ERR_INVALID_ARG);
    wasmkit_lvgl_port_lock();
    lv_obj_t *obj = resolve_obj(ctx, p[0].of.i32);
    if (!obj) { wasmkit_lvgl_port_unlock(); LV_RET_I32(WASMKIT_LVGL_ERR_INVALID_ARG); }
    lv_slider_set_range(obj, p[1].of.i32, p[2].of.i32);
    wasmkit_lvgl_port_unlock();
    LV_RET_I32(WASMKIT_LVGL_OK);
}

static int host_slider_set_value(void *hd, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *results, size_t rc)
{
    (void)vm;
    wasmkit_lvgl_ctx_t *ctx = (wasmkit_lvgl_ctx_t *)hd;
    if (!ctx || pc != 3 || rc != 1) LV_RET_I32(WASMKIT_LVGL_ERR_INVALID_ARG);
    wasmkit_lvgl_port_lock();
    lv_obj_t *obj = resolve_obj(ctx, p[0].of.i32);
    if (!obj) { wasmkit_lvgl_port_unlock(); LV_RET_I32(WASMKIT_LVGL_ERR_INVALID_ARG); }
    lv_slider_set_value(obj, p[1].of.i32, p[2].of.i32 ? LV_ANIM_ON : LV_ANIM_OFF);
    wasmkit_lvgl_port_unlock();
    LV_RET_I32(WASMKIT_LVGL_OK);
}

static int host_slider_get_value(void *hd, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *results, size_t rc)
{
    (void)vm;
    wasmkit_lvgl_ctx_t *ctx = (wasmkit_lvgl_ctx_t *)hd;
    if (!ctx || pc != 1 || rc != 1) LV_RET_I32(WASMKIT_LVGL_ERR_INVALID_ARG);
    wasmkit_lvgl_port_lock();
    lv_obj_t *obj = resolve_obj(ctx, p[0].of.i32);
    if (!obj) { wasmkit_lvgl_port_unlock(); LV_RET_I32(WASMKIT_LVGL_ERR_INVALID_ARG); }
    int32_t v = lv_slider_get_value(obj);
    wasmkit_lvgl_port_unlock();
    LV_RET_I32(v);
}

static int host_arc_set_range(void *hd, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *results, size_t rc)
{
    (void)vm;
    wasmkit_lvgl_ctx_t *ctx = (wasmkit_lvgl_ctx_t *)hd;
    if (!ctx || pc != 3 || rc != 1) LV_RET_I32(WASMKIT_LVGL_ERR_INVALID_ARG);
    wasmkit_lvgl_port_lock();
    lv_obj_t *obj = resolve_obj(ctx, p[0].of.i32);
    if (!obj) { wasmkit_lvgl_port_unlock(); LV_RET_I32(WASMKIT_LVGL_ERR_INVALID_ARG); }
    lv_arc_set_range(obj, p[1].of.i32, p[2].of.i32);
    wasmkit_lvgl_port_unlock();
    LV_RET_I32(WASMKIT_LVGL_OK);
}

static int host_arc_set_value(void *hd, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *results, size_t rc)
{
    (void)vm;
    wasmkit_lvgl_ctx_t *ctx = (wasmkit_lvgl_ctx_t *)hd;
    if (!ctx || pc != 2 || rc != 1) LV_RET_I32(WASMKIT_LVGL_ERR_INVALID_ARG);
    wasmkit_lvgl_port_lock();
    lv_obj_t *obj = resolve_obj(ctx, p[0].of.i32);
    if (!obj) { wasmkit_lvgl_port_unlock(); LV_RET_I32(WASMKIT_LVGL_ERR_INVALID_ARG); }
    lv_arc_set_value(obj, p[1].of.i32);
    wasmkit_lvgl_port_unlock();
    LV_RET_I32(WASMKIT_LVGL_OK);
}

static int host_arc_set_angles(void *hd, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *results, size_t rc)
{
    (void)vm;
    wasmkit_lvgl_ctx_t *ctx = (wasmkit_lvgl_ctx_t *)hd;
    if (!ctx || pc != 4 || rc != 1) LV_RET_I32(WASMKIT_LVGL_ERR_INVALID_ARG);
    wasmkit_lvgl_port_lock();
    lv_obj_t *obj = resolve_obj(ctx, p[0].of.i32);
    if (!obj) { wasmkit_lvgl_port_unlock(); LV_RET_I32(WASMKIT_LVGL_ERR_INVALID_ARG); }
    lv_arc_set_bg_angles(obj, (uint16_t)p[1].of.i32, (uint16_t)p[2].of.i32);
    lv_arc_set_rotation(obj, p[3].of.i32);
    wasmkit_lvgl_port_unlock();
    LV_RET_I32(WASMKIT_LVGL_OK);
}

static int host_led_set(void *hd, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *results, size_t rc)
{
    (void)vm;
    wasmkit_lvgl_ctx_t *ctx = (wasmkit_lvgl_ctx_t *)hd;
    if (!ctx || pc != 3 || rc != 1) LV_RET_I32(WASMKIT_LVGL_ERR_INVALID_ARG);
    wasmkit_lvgl_port_lock();
    lv_obj_t *obj = resolve_obj(ctx, p[0].of.i32);
    if (!obj) { wasmkit_lvgl_port_unlock(); LV_RET_I32(WASMKIT_LVGL_ERR_INVALID_ARG); }
    lv_led_set_color(obj, lv_color_hex((uint32_t)p[1].of.i32));
    lv_led_set_brightness(obj, (uint8_t)p[2].of.i32);
    wasmkit_lvgl_port_unlock();
    LV_RET_I32(WASMKIT_LVGL_OK);
}

static int host_list_add_btn(void *hd, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *results, size_t rc)
{
    wasmkit_lvgl_ctx_t *ctx = (wasmkit_lvgl_ctx_t *)hd;
    if (!ctx || pc != 3 || rc != 1) LV_RET_I32(WASMKIT_LVGL_ERR_INVALID_ARG);
    int err = 0;
    char *txt = read_guest_cstr(vm, (uint32_t)p[1].of.i32, p[2].of.i32, &err);
    if (!txt) LV_RET_I32(err);
    wasmkit_lvgl_port_lock();
    lv_obj_t *list = resolve_obj(ctx, p[0].of.i32);
    if (!list) { wasmkit_lvgl_port_unlock(); free(txt); LV_RET_I32(WASMKIT_LVGL_ERR_INVALID_ARG); }
    lv_obj_t *btn = lv_list_add_button(list, NULL, txt);
    int32_t h = alloc_obj(ctx, btn);
    wasmkit_lvgl_port_unlock();
    free(txt);
    LV_RET_I32(h);
}

static int host_dropdown_set_options(void *hd, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *results, size_t rc)
{
    wasmkit_lvgl_ctx_t *ctx = (wasmkit_lvgl_ctx_t *)hd;
    if (!ctx || pc != 3 || rc != 1) LV_RET_I32(WASMKIT_LVGL_ERR_INVALID_ARG);
    int err = 0;
    char *opts = read_guest_cstr(vm, (uint32_t)p[1].of.i32, p[2].of.i32, &err);
    if (!opts) LV_RET_I32(err);
    wasmkit_lvgl_port_lock();
    lv_obj_t *obj = resolve_obj(ctx, p[0].of.i32);
    if (!obj) { wasmkit_lvgl_port_unlock(); free(opts); LV_RET_I32(WASMKIT_LVGL_ERR_INVALID_ARG); }
    lv_dropdown_set_options(obj, opts);
    wasmkit_lvgl_port_unlock();
    free(opts);
    LV_RET_I32(WASMKIT_LVGL_OK);
}

static int host_dropdown_get_selected(void *hd, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *results, size_t rc)
{
    (void)vm;
    wasmkit_lvgl_ctx_t *ctx = (wasmkit_lvgl_ctx_t *)hd;
    if (!ctx || pc != 1 || rc != 1) LV_RET_I32(WASMKIT_LVGL_ERR_INVALID_ARG);
    wasmkit_lvgl_port_lock();
    lv_obj_t *obj = resolve_obj(ctx, p[0].of.i32);
    if (!obj) { wasmkit_lvgl_port_unlock(); LV_RET_I32(WASMKIT_LVGL_ERR_INVALID_ARG); }
    int32_t sel = (int32_t)lv_dropdown_get_selected(obj);
    wasmkit_lvgl_port_unlock();
    LV_RET_I32(sel);
}

static int host_chart_set_type(void *hd, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *results, size_t rc)
{
    (void)vm;
    wasmkit_lvgl_ctx_t *ctx = (wasmkit_lvgl_ctx_t *)hd;
    if (!ctx || pc != 2 || rc != 1) LV_RET_I32(WASMKIT_LVGL_ERR_INVALID_ARG);
    wasmkit_lvgl_port_lock();
    lv_obj_t *obj = resolve_obj(ctx, p[0].of.i32);
    if (!obj) { wasmkit_lvgl_port_unlock(); LV_RET_I32(WASMKIT_LVGL_ERR_INVALID_ARG); }
    lv_chart_set_type(obj, (lv_chart_type_t)p[1].of.i32);
    wasmkit_lvgl_port_unlock();
    LV_RET_I32(WASMKIT_LVGL_OK);
}

static int host_chart_set_point_count(void *hd, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *results, size_t rc)
{
    (void)vm;
    wasmkit_lvgl_ctx_t *ctx = (wasmkit_lvgl_ctx_t *)hd;
    if (!ctx || pc != 2 || rc != 1 || p[1].of.i32 <= 0) LV_RET_I32(WASMKIT_LVGL_ERR_INVALID_ARG);
    wasmkit_lvgl_port_lock();
    lv_obj_t *obj = resolve_obj(ctx, p[0].of.i32);
    if (!obj) { wasmkit_lvgl_port_unlock(); LV_RET_I32(WASMKIT_LVGL_ERR_INVALID_ARG); }
    lv_chart_set_point_count(obj, (uint32_t)p[1].of.i32);
    wasmkit_lvgl_port_unlock();
    LV_RET_I32(WASMKIT_LVGL_OK);
}

static int host_chart_set_range(void *hd, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *results, size_t rc)
{
    (void)vm;
    wasmkit_lvgl_ctx_t *ctx = (wasmkit_lvgl_ctx_t *)hd;
    if (!ctx || pc != 4 || rc != 1) LV_RET_I32(WASMKIT_LVGL_ERR_INVALID_ARG);
    wasmkit_lvgl_port_lock();
    lv_obj_t *obj = resolve_obj(ctx, p[0].of.i32);
    if (!obj) { wasmkit_lvgl_port_unlock(); LV_RET_I32(WASMKIT_LVGL_ERR_INVALID_ARG); }
    lv_chart_set_range(obj, (lv_chart_axis_t)p[1].of.i32, p[2].of.i32, p[3].of.i32);
    wasmkit_lvgl_port_unlock();
    LV_RET_I32(WASMKIT_LVGL_OK);
}

static int host_chart_add_series(void *hd, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *results, size_t rc)
{
    (void)vm;
    wasmkit_lvgl_ctx_t *ctx = (wasmkit_lvgl_ctx_t *)hd;
    if (!ctx || pc != 3 || rc != 1) LV_RET_I32(WASMKIT_LVGL_ERR_INVALID_ARG);
    wasmkit_lvgl_port_lock();
    lv_obj_t *obj = resolve_obj(ctx, p[0].of.i32);
    if (!obj) { wasmkit_lvgl_port_unlock(); LV_RET_I32(WASMKIT_LVGL_ERR_INVALID_ARG); }
    lv_chart_series_t *added = lv_chart_add_series(obj, lv_color_hex((uint32_t)p[1].of.i32), (lv_chart_axis_t)p[2].of.i32);
    if (!added) { wasmkit_lvgl_port_unlock(); LV_RET_I32(WASMKIT_LVGL_ERR_IO); }
    int32_t idx = 0;
    lv_chart_series_t *cur = lv_chart_get_series_next(obj, NULL);
    while (cur && cur != added) {
        idx++;
        cur = lv_chart_get_series_next(obj, cur);
    }
    wasmkit_lvgl_port_unlock();
    LV_RET_I32(idx);
}

static int host_chart_set_next_value(void *hd, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *results, size_t rc)
{
    (void)vm;
    wasmkit_lvgl_ctx_t *ctx = (wasmkit_lvgl_ctx_t *)hd;
    if (!ctx || pc != 3 || rc != 1 || p[1].of.i32 < 0) LV_RET_I32(WASMKIT_LVGL_ERR_INVALID_ARG);
    wasmkit_lvgl_port_lock();
    lv_obj_t *obj = resolve_obj(ctx, p[0].of.i32);
    if (!obj) { wasmkit_lvgl_port_unlock(); LV_RET_I32(WASMKIT_LVGL_ERR_INVALID_ARG); }
    lv_chart_series_t *ser = lv_chart_get_series_next(obj, NULL);
    for (int32_t i = 0; i < p[1].of.i32 && ser; i++) {
        ser = lv_chart_get_series_next(obj, ser);
    }
    if (!ser) { wasmkit_lvgl_port_unlock(); LV_RET_I32(WASMKIT_LVGL_ERR_NOT_FOUND); }
    lv_chart_set_next_value(obj, ser, p[2].of.i32);
    wasmkit_lvgl_port_unlock();
    LV_RET_I32(WASMKIT_LVGL_OK);
}

/* ── Host Imports: Images, Fonts (CJK/Binary/TTF), Animations, Groups ── */

static int host_img_create_rgb565(void *hd, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *results, size_t rc)
{
    wasmkit_lvgl_ctx_t *ctx = (wasmkit_lvgl_ctx_t *)hd;
    if (!ctx || !ctx->enabled || pc != 4 || rc != 1) LV_RET_I32(WASMKIT_LVGL_ERR_INVALID_ARG);
    int32_t w = p[0].of.i32;
    int32_t h = p[1].of.i32;
    uint32_t ptr = (uint32_t)p[2].of.i32;
    int32_t len_i = p[3].of.i32;
    if (w <= 0 || h <= 0 || w > 480 || h > 480 || len_i != w * h * 2 || ptr == 0) {
        LV_RET_I32(WASMKIT_LVGL_ERR_INVALID_ARG);
    }

    uint8_t *buf = (uint8_t *)malloc((size_t)len_i);
    if (!buf) LV_RET_I32(WASMKIT_LVGL_ERR_IO);
    if (wasmz_context_read_memory(vm, ptr, (size_t)len_i, buf) != 0) {
        free(buf);
        LV_RET_I32(WASMKIT_LVGL_ERR_MEM_OOB);
    }

    wasmkit_lvgl_port_lock();
    int idx = -1;
    for (int i = 0; i < WASMKIT_LVGL_MAX_IMGS; i++) {
        if (!ctx->imgs[i].in_use) {
            idx = i;
            break;
        }
    }
    if (idx < 0) {
        wasmkit_lvgl_port_unlock();
        free(buf);
        LV_RET_I32(WASMKIT_LVGL_ERR_NO_HANDLE);
    }
    wasmkit_lvgl_img_t *im = &ctx->imgs[idx];
    memset(im, 0, sizeof(*im));
    im->in_use = true;
    im->pixels = buf;
    im->dsc.header.magic = LV_IMAGE_HEADER_MAGIC;
    im->dsc.header.cf = LV_COLOR_FORMAT_RGB565;
    im->dsc.header.w = (uint32_t)w;
    im->dsc.header.h = (uint32_t)h;
    im->dsc.header.stride = (uint32_t)w * 2U;
    im->dsc.data_size = (uint32_t)len_i;
    im->dsc.data = buf;
    wasmkit_lvgl_port_unlock();
    LV_RET_I32(idx + 1);
}

static int host_img_set_src(void *hd, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *results, size_t rc)
{
    (void)vm;
    wasmkit_lvgl_ctx_t *ctx = (wasmkit_lvgl_ctx_t *)hd;
    if (!ctx || pc != 2 || rc != 1) LV_RET_I32(WASMKIT_LVGL_ERR_INVALID_ARG);
    wasmkit_lvgl_port_lock();
    lv_obj_t *obj = resolve_obj(ctx, p[0].of.i32);
    wasmkit_lvgl_img_t *im = resolve_img(ctx, p[1].of.i32);
    if (!obj || !im) { wasmkit_lvgl_port_unlock(); LV_RET_I32(WASMKIT_LVGL_ERR_INVALID_ARG); }
    lv_image_set_src(obj, &im->dsc);
    wasmkit_lvgl_port_unlock();
    LV_RET_I32(WASMKIT_LVGL_OK);
}

static int host_font_load(void *hd, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *results, size_t rc, bool is_ttf)
{
    wasmkit_lvgl_ctx_t *ctx = (wasmkit_lvgl_ctx_t *)hd;
    if (!ctx || !ctx->enabled || rc != 1) LV_RET_I32(WASMKIT_LVGL_ERR_INVALID_ARG);
    if ((is_ttf && pc != 3) || (!is_ttf && pc != 2)) LV_RET_I32(WASMKIT_LVGL_ERR_INVALID_ARG);
    uint32_t ptr = (uint32_t)p[0].of.i32;
    int32_t len_i = p[1].of.i32;
    int32_t px = is_ttf ? p[2].of.i32 : 0;
    if (len_i <= 0 || len_i > 2 * 1024 * 1024 || ptr == 0 || (is_ttf && (px < 8 || px > 96))) {
        LV_RET_I32(WASMKIT_LVGL_ERR_INVALID_ARG);
    }

    void *buf = malloc((size_t)len_i);
    if (!buf) LV_RET_I32(WASMKIT_LVGL_ERR_IO);
    if (wasmz_context_read_memory(vm, ptr, (size_t)len_i, (uint8_t *)buf) != 0) {
        free(buf);
        LV_RET_I32(WASMKIT_LVGL_ERR_MEM_OOB);
    }

    wasmkit_lvgl_port_lock();
    int idx = -1;
    for (int i = 0; i < WASMKIT_LVGL_MAX_FONTS; i++) {
        if (!ctx->fonts[i].in_use) {
            idx = i;
            break;
        }
    }
    if (idx < 0) {
        wasmkit_lvgl_port_unlock();
        free(buf);
        LV_RET_I32(WASMKIT_LVGL_ERR_NO_HANDLE);
    }
    lv_font_t *f = is_ttf
        ? lv_tiny_ttf_create_data(buf, (size_t)len_i, px)
        : lv_binfont_create_from_buffer(buf, (uint32_t)len_i);
    if (!f) {
        wasmkit_lvgl_port_unlock();
        free(buf);
        LV_RET_I32(WASMKIT_LVGL_ERR_IO);
    }
    ctx->fonts[idx].in_use = true;
    ctx->fonts[idx].kind = is_ttf ? 2 : 1;
    ctx->fonts[idx].font = f;
    ctx->fonts[idx].data = buf;
    wasmkit_lvgl_port_unlock();
    LV_RET_I32(WASMKIT_LV_FONT_DYNAMIC_BASE + idx);
}

static int host_font_load_bin(void *hd, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *r, size_t rc)
{ return host_font_load(hd, vm, p, pc, r, rc, false); }
static int host_font_load_ttf(void *hd, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *r, size_t rc)
{ return host_font_load(hd, vm, p, pc, r, rc, true); }

static void anim_exec_x(void *obj, int32_t v)       { lv_obj_set_x((lv_obj_t *)obj, v); }
static void anim_exec_y(void *obj, int32_t v)       { lv_obj_set_y((lv_obj_t *)obj, v); }
static void anim_exec_w(void *obj, int32_t v)       { lv_obj_set_width((lv_obj_t *)obj, v); }
static void anim_exec_h(void *obj, int32_t v)       { lv_obj_set_height((lv_obj_t *)obj, v); }
static void anim_exec_opa(void *obj, int32_t v)     { lv_obj_set_style_opa((lv_obj_t *)obj, (lv_opa_t)v, 0); }
static void anim_exec_arc(void *obj, int32_t v)     { lv_arc_set_value((lv_obj_t *)obj, v); }
static void anim_exec_bar(void *obj, int32_t v)     { lv_bar_set_value((lv_obj_t *)obj, v, LV_ANIM_OFF); }

static int host_anim_start(void *hd, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *results, size_t rc)
{
    (void)vm;
    wasmkit_lvgl_ctx_t *ctx = (wasmkit_lvgl_ctx_t *)hd;
    if (!ctx || pc != 6 || rc != 1 || p[4].of.i32 < 0) LV_RET_I32(WASMKIT_LVGL_ERR_INVALID_ARG);

    lv_anim_exec_xcb_t exec_cb = NULL;
    switch (p[1].of.i32) {
        case WASMKIT_LV_ANIM_X:       exec_cb = anim_exec_x; break;
        case WASMKIT_LV_ANIM_Y:       exec_cb = anim_exec_y; break;
        case WASMKIT_LV_ANIM_WIDTH:   exec_cb = anim_exec_w; break;
        case WASMKIT_LV_ANIM_HEIGHT:  exec_cb = anim_exec_h; break;
        case WASMKIT_LV_ANIM_OPA:     exec_cb = anim_exec_opa; break;
        case WASMKIT_LV_ANIM_ARC_VAL: exec_cb = anim_exec_arc; break;
        case WASMKIT_LV_ANIM_BAR_VAL: exec_cb = anim_exec_bar; break;
        default: LV_RET_I32(WASMKIT_LVGL_ERR_INVALID_ARG);
    }

    lv_anim_path_cb_t path_cb = lv_anim_path_ease_in_out;
    switch (p[5].of.i32) {
        case 0: path_cb = lv_anim_path_linear; break;
        case 1: path_cb = lv_anim_path_ease_in; break;
        case 2: path_cb = lv_anim_path_ease_out; break;
        case 3: path_cb = lv_anim_path_ease_in_out; break;
        case 4: path_cb = lv_anim_path_overshoot; break;
        case 5: path_cb = lv_anim_path_bounce; break;
        default: break;
    }

    wasmkit_lvgl_port_lock();
    lv_obj_t *obj = resolve_obj(ctx, p[0].of.i32);
    if (!obj) { wasmkit_lvgl_port_unlock(); LV_RET_I32(WASMKIT_LVGL_ERR_INVALID_ARG); }
    lv_anim_t a;
    lv_anim_init(&a);
    lv_anim_set_var(&a, obj);
    lv_anim_set_values(&a, p[2].of.i32, p[3].of.i32);
    lv_anim_set_duration(&a, (uint32_t)p[4].of.i32);
    lv_anim_set_exec_cb(&a, exec_cb);
    lv_anim_set_path_cb(&a, path_cb);
    lv_anim_start(&a);
    wasmkit_lvgl_port_unlock();
    LV_RET_I32(WASMKIT_LVGL_OK);
}

static int host_group_create(void *hd, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *results, size_t rc)
{
    (void)vm; (void)p; (void)pc;
    wasmkit_lvgl_ctx_t *ctx = (wasmkit_lvgl_ctx_t *)hd;
    if (!ctx || !ctx->enabled || rc != 1) LV_RET_I32(WASMKIT_LVGL_ERR_INVALID_ARG);
    wasmkit_lvgl_port_lock();
    int idx = -1;
    for (int i = 0; i < WASMKIT_LVGL_MAX_GROUPS; i++) {
        if (!ctx->groups[i].in_use) { idx = i; break; }
    }
    if (idx < 0) { wasmkit_lvgl_port_unlock(); LV_RET_I32(WASMKIT_LVGL_ERR_NO_HANDLE); }
    lv_group_t *g = lv_group_create();
    if (!g) { wasmkit_lvgl_port_unlock(); LV_RET_I32(WASMKIT_LVGL_ERR_IO); }
    ctx->groups[idx].in_use = true;
    ctx->groups[idx].ptr = g;
    wasmkit_lvgl_port_unlock();
    LV_RET_I32(idx + 1);
}

static int host_group_add_obj(void *hd, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *results, size_t rc)
{
    (void)vm;
    wasmkit_lvgl_ctx_t *ctx = (wasmkit_lvgl_ctx_t *)hd;
    if (!ctx || pc != 2 || rc != 1 || p[0].of.i32 < 1 || p[0].of.i32 > WASMKIT_LVGL_MAX_GROUPS) {
        LV_RET_I32(WASMKIT_LVGL_ERR_INVALID_ARG);
    }
    wasmkit_lvgl_port_lock();
    wasmkit_lvgl_group_t *g = &ctx->groups[p[0].of.i32 - 1];
    lv_obj_t *obj = resolve_obj(ctx, p[1].of.i32);
    if (!g->in_use || !g->ptr || !obj) { wasmkit_lvgl_port_unlock(); LV_RET_I32(WASMKIT_LVGL_ERR_INVALID_ARG); }
    lv_group_add_obj(g->ptr, obj);
    wasmkit_lvgl_port_unlock();
    LV_RET_I32(WASMKIT_LVGL_OK);
}

/* ── Linker Registration Table ── */

typedef struct {
    const char *name;
    size_t nparams;
    wasmz_func_t fn;
} lvgl_fn_desc_t;

wasmz_error_t *wasmkit_register_lvgl(wasmz_linker_t *linker, wasmkit_lvgl_ctx_t *ctx)
{
    static const char *MOD = "esp_lvgl";
    static const wasmz_val_kind_t k_i32[6] = {
        WASMZ_VAL_I32, WASMZ_VAL_I32, WASMZ_VAL_I32,
        WASMZ_VAL_I32, WASMZ_VAL_I32, WASMZ_VAL_I32,
    };

    static const lvgl_fn_desc_t fns[] = {
        { "screen_active",        0, host_screen_active },
        { "obj_clean",            1, host_obj_clean },
        { "disp_hor_res",         0, host_disp_hor_res },
        { "disp_ver_res",         0, host_disp_ver_res },
        { "poll_event",           1, host_poll_event },
        { "wait_event",           2, host_wait_event },
        { "timer_create",         2, host_timer_create },
        { "timer_delete",         1, host_timer_delete },

        { "obj_create",           1, host_obj_create },
        { "obj_delete",           1, host_obj_delete },
        { "obj_set_pos",          3, host_obj_set_pos },
        { "obj_set_size",         3, host_obj_set_size },
        { "obj_align",            4, host_obj_align },
        { "obj_align_to",         5, host_obj_align_to },
        { "obj_add_flag",         2, host_obj_add_flag },
        { "obj_remove_flag",      2, host_obj_remove_flag },
        { "obj_add_state",        2, host_obj_add_state },
        { "obj_remove_state",     2, host_obj_remove_state },
        { "obj_set_flex_flow",    2, host_obj_set_flex_flow },
        { "obj_set_flex_align",   4, host_obj_set_flex_align },
        { "obj_set_flex_grow",    2, host_obj_set_flex_grow },
        { "obj_add_event",        3, host_obj_add_event },

        { "style_create",         0, host_style_create },
        { "style_delete",         1, host_style_delete },
        { "style_set_i32",        3, host_style_set_i32 },
        { "obj_add_style",        3, host_obj_add_style },
        { "obj_set_style_i32",    4, host_obj_set_style_i32 },

        { "label_create",         1, host_label_create },
        { "label_set_text",       3, host_label_set_text },
        { "label_set_long_mode",  2, host_label_set_long_mode },
        { "btn_create",           1, host_btn_create },
        { "switch_create",        1, host_switch_create },
        { "checkbox_create",      1, host_checkbox_create },
        { "checkbox_set_text",    3, host_checkbox_set_text },
        { "bar_create",           1, host_bar_create },
        { "bar_set_range",        3, host_bar_set_range },
        { "bar_set_value",        3, host_bar_set_value },
        { "slider_create",        1, host_slider_create },
        { "slider_set_range",     3, host_slider_set_range },
        { "slider_set_value",     3, host_slider_set_value },
        { "slider_get_value",     1, host_slider_get_value },
        { "arc_create",           1, host_arc_create },
        { "arc_set_range",        3, host_arc_set_range },
        { "arc_set_value",        2, host_arc_set_value },
        { "arc_set_angles",       4, host_arc_set_angles },
        { "spinner_create",       1, host_spinner_create },
        { "led_create",           1, host_led_create },
        { "led_set",              3, host_led_set },
        { "list_create",          1, host_list_create },
        { "list_add_btn",         3, host_list_add_btn },
        { "dropdown_create",      1, host_dropdown_create },
        { "dropdown_set_options", 3, host_dropdown_set_options },
        { "dropdown_get_selected",1, host_dropdown_get_selected },
        { "chart_create",         1, host_chart_create },
        { "chart_set_type",       2, host_chart_set_type },
        { "chart_set_point_count",2, host_chart_set_point_count },
        { "chart_set_range",      4, host_chart_set_range },
        { "chart_add_series",     3, host_chart_add_series },
        { "chart_set_next_value", 3, host_chart_set_next_value },

        { "img_create",           1, host_img_create },
        { "img_create_rgb565",    4, host_img_create_rgb565 },
        { "img_set_src",          2, host_img_set_src },
        { "font_load_bin",        2, host_font_load_bin },
        { "font_load_ttf",        3, host_font_load_ttf },
        { "anim_start",           6, host_anim_start },
        { "group_create",         0, host_group_create },
        { "group_add_obj",        2, host_group_add_obj },
    };

    for (size_t i = 0; i < sizeof(fns) / sizeof(fns[0]); i++) {
        wasmz_error_t *err = wasmz_linker_define_func(
            linker, MOD, fns[i].name,
            fns[i].nparams ? k_i32 : NULL, fns[i].nparams,
            k_i32, 1,
            fns[i].fn, ctx);
        if (err) {
            return err;
        }
    }
    return NULL;
}
