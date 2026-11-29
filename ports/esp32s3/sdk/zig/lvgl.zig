const wk = @import("wasmkit.zig");

pub const SIZE_CONTENT: i32 = 0x3FFFFFFF;

pub fn pct(x: i32) i32 {
    if (x < 0) {
        const clamped = if (x < -268435455) -268435455 else x;
        return @as(i32, 0x20000000) | (268435455 - clamped);
    }
    const clamped = if (x > 268435455) 268435455 else x;
    return @as(i32, 0x20000000) | clamped;
}

pub const Event = extern struct {
    cb_id: i32,
    obj_h: i32,
    code: i32,
    value: i32,
};

pub const Align = enum(i32) {
    default = 0,
    top_left = 1,
    top_mid = 2,
    top_right = 3,
    bottom_left = 4,
    bottom_mid = 5,
    bottom_right = 6,
    left_mid = 7,
    right_mid = 8,
    center = 9,
};

pub const FlexFlow = enum(i32) {
    row = 0x00,
    column = 0x01,
    row_wrap = 0x04,
    row_reverse = 0x08,
    column_wrap = 0x05,
    column_reverse = 0x09,
};

pub const FlexAlign = enum(i32) {
    start = 0,
    end = 1,
    center = 2,
    space_evenly = 3,
    space_around = 4,
    space_between = 5,
};

pub const EventCode = enum(i32) {
    all = 0,
    pressed = 1,
    short_clicked = 4,
    long_pressed = 5,
    clicked = 7,
    released = 8,
    focused = 17,
    value_changed = 29,
    ready = 32,
    cancel = 33,
};

pub const Part = struct {
    pub const main: i32 = 0x000000;
    pub const scrollbar: i32 = 0x010000;
    pub const indicator: i32 = 0x020000;
    pub const knob: i32 = 0x030000;
    pub const selected: i32 = 0x040000;
    pub const items: i32 = 0x050000;
};

pub const State = struct {
    pub const default: i32 = 0x0000;
    pub const checked: i32 = 0x0001;
    pub const focused: i32 = 0x0002;
    pub const pressed: i32 = 0x0020;
    pub const disabled: i32 = 0x0080;
};

pub const Flag = struct {
    pub const hidden: i32 = 1 << 0;
    pub const clickable: i32 = 1 << 1;
    pub const checkable: i32 = 1 << 3;
    pub const scrollable: i32 = 1 << 4;
};

pub const FontId = enum(i32) {
    default = 0,
    montserrat_12 = 12,
    montserrat_14 = 14,
    montserrat_16 = 16,
    montserrat_20 = 20,
    montserrat_24 = 24,
    montserrat_28 = 28,
    montserrat_32 = 32,
    simsun_14_cjk = 1014,
    simsun_16_cjk = 1016,
};

pub const Prop = enum(i32) {
    width = 1,
    height = 2,
    x = 3,
    y = 4,
    pad_top = 5,
    pad_bottom = 6,
    pad_left = 7,
    pad_right = 8,
    pad_row = 9,
    pad_column = 10,
    pad_all = 11,
    radius = 12,
    opa = 13,

    bg_color = 20,
    bg_opa = 21,
    bg_grad_color = 22,
    bg_grad_dir = 23,
    border_color = 24,
    border_width = 25,
    border_opa = 26,
    border_side = 27,
    outline_color = 28,
    outline_width = 29,
    outline_pad = 30,
    outline_opa = 31,
    shadow_color = 32,
    shadow_width = 33,
    shadow_ofs_x = 34,
    shadow_ofs_y = 35,
    shadow_opa = 36,

    text_color = 40,
    text_opa = 41,
    text_align = 42,
    text_letter_space = 43,
    text_line_space = 44,
    text_font_id = 45,

    arc_width = 50,
    arc_color = 51,
    arc_opa = 52,
    arc_rounded = 53,
    line_width = 54,
    line_color = 55,
    line_opa = 56,
    line_rounded = 57,
    img_recolor = 58,
    img_recolor_opa = 59,

    flex_flow = 60,
    flex_main_place = 61,
    flex_cross_place = 62,
    flex_track_place = 63,
    flex_grow = 64,
    clip_corner = 65,
};

pub const AnimTarget = enum(i32) {
    x = 1,
    y = 2,
    width = 3,
    height = 4,
    opa = 5,
    arc_val = 6,
    bar_val = 7,
};

pub const AnimPath = enum(i32) {
    linear = 0,
    ease_in = 1,
    ease_out = 2,
    ease_in_out = 3,
    overshoot = 4,
    bounce = 5,
};

pub const ChartType = enum(i32) {
    none = 0,
    line = 1,
    bar = 2,
    scatter = 3,
};

pub const ChartAxis = enum(i32) {
    primary_y = 0,
    secondary_y = 1,
    primary_x = 2,
    secondary_x = 4,
};

pub const TextAlign = enum(i32) {
    auto = 0,
    left = 1,
    center = 2,
    right = 3,
};

pub const GradDir = enum(i32) {
    none = 0,
    ver = 1,
    hor = 2,
};

pub const raw = struct {
    pub extern "esp_lvgl" fn screen_active() i32;
    pub extern "esp_lvgl" fn obj_clean(obj: i32) i32;
    pub extern "esp_lvgl" fn disp_hor_res() i32;
    pub extern "esp_lvgl" fn disp_ver_res() i32;
    pub extern "esp_lvgl" fn poll_event(out_ev: *Event) i32;
    pub extern "esp_lvgl" fn wait_event(out_ev: *Event, timeout_ms: i32) i32;
    pub extern "esp_lvgl" fn timer_create(period_ms: i32, cb_id: i32) i32;
    pub extern "esp_lvgl" fn timer_delete(timer: i32) i32;

    pub extern "esp_lvgl" fn obj_create(parent: i32) i32;
    pub extern "esp_lvgl" fn obj_delete(obj: i32) i32;
    pub extern "esp_lvgl" fn obj_set_pos(obj: i32, x: i32, y: i32) i32;
    pub extern "esp_lvgl" fn obj_set_size(obj: i32, w: i32, h: i32) i32;
    pub extern "esp_lvgl" fn obj_align(obj: i32, alignment: i32, x: i32, y: i32) i32;
    pub extern "esp_lvgl" fn obj_align_to(obj: i32, base: i32, alignment: i32, x: i32, y: i32) i32;
    pub extern "esp_lvgl" fn obj_add_flag(obj: i32, flag: i32) i32;
    pub extern "esp_lvgl" fn obj_remove_flag(obj: i32, flag: i32) i32;
    pub extern "esp_lvgl" fn obj_add_state(obj: i32, state: i32) i32;
    pub extern "esp_lvgl" fn obj_remove_state(obj: i32, state: i32) i32;
    pub extern "esp_lvgl" fn obj_set_flex_flow(obj: i32, flow: i32) i32;
    pub extern "esp_lvgl" fn obj_set_flex_align(obj: i32, m: i32, c: i32, t: i32) i32;
    pub extern "esp_lvgl" fn obj_set_flex_grow(obj: i32, grow: i32) i32;
    pub extern "esp_lvgl" fn obj_add_event(obj: i32, code: i32, cb_id: i32) i32;

    pub extern "esp_lvgl" fn style_create() i32;
    pub extern "esp_lvgl" fn style_delete(style: i32) i32;
    pub extern "esp_lvgl" fn style_set_i32(style: i32, prop: i32, val: i32) i32;
    pub extern "esp_lvgl" fn obj_add_style(obj: i32, style: i32, selector: i32) i32;
    pub extern "esp_lvgl" fn obj_set_style_i32(obj: i32, prop: i32, val: i32, selector: i32) i32;

    pub extern "esp_lvgl" fn label_create(parent: i32) i32;
    pub extern "esp_lvgl" fn label_set_text(obj: i32, ptr: [*]const u8, len: i32) i32;
    pub extern "esp_lvgl" fn label_set_long_mode(obj: i32, mode: i32) i32;
    pub extern "esp_lvgl" fn btn_create(parent: i32) i32;
    pub extern "esp_lvgl" fn switch_create(parent: i32) i32;
    pub extern "esp_lvgl" fn checkbox_create(parent: i32) i32;
    pub extern "esp_lvgl" fn checkbox_set_text(obj: i32, ptr: [*]const u8, len: i32) i32;
    pub extern "esp_lvgl" fn bar_create(parent: i32) i32;
    pub extern "esp_lvgl" fn bar_set_range(obj: i32, min_v: i32, max_v: i32) i32;
    pub extern "esp_lvgl" fn bar_set_value(obj: i32, val: i32, anim: i32) i32;
    pub extern "esp_lvgl" fn slider_create(parent: i32) i32;
    pub extern "esp_lvgl" fn slider_set_range(obj: i32, min_v: i32, max_v: i32) i32;
    pub extern "esp_lvgl" fn slider_set_value(obj: i32, val: i32, anim: i32) i32;
    pub extern "esp_lvgl" fn slider_get_value(obj: i32) i32;
    pub extern "esp_lvgl" fn arc_create(parent: i32) i32;
    pub extern "esp_lvgl" fn arc_set_range(obj: i32, min_v: i32, max_v: i32) i32;
    pub extern "esp_lvgl" fn arc_set_value(obj: i32, val: i32) i32;
    pub extern "esp_lvgl" fn arc_set_angles(obj: i32, bg_s: i32, bg_e: i32, rot: i32) i32;
    pub extern "esp_lvgl" fn spinner_create(parent: i32) i32;
    pub extern "esp_lvgl" fn led_create(parent: i32) i32;
    pub extern "esp_lvgl" fn led_set(obj: i32, rgb: i32, bright: i32) i32;
    pub extern "esp_lvgl" fn list_create(parent: i32) i32;
    pub extern "esp_lvgl" fn list_add_btn(list: i32, ptr: [*]const u8, len: i32) i32;
    pub extern "esp_lvgl" fn dropdown_create(parent: i32) i32;
    pub extern "esp_lvgl" fn dropdown_set_options(obj: i32, ptr: [*]const u8, len: i32) i32;
    pub extern "esp_lvgl" fn dropdown_get_selected(obj: i32) i32;
    pub extern "esp_lvgl" fn chart_create(parent: i32) i32;
    pub extern "esp_lvgl" fn chart_set_type(obj: i32, t: i32) i32;
    pub extern "esp_lvgl" fn chart_set_point_count(obj: i32, cnt: i32) i32;
    pub extern "esp_lvgl" fn chart_set_range(obj: i32, axis: i32, min_v: i32, max_v: i32) i32;
    pub extern "esp_lvgl" fn chart_add_series(obj: i32, rgb: i32, axis: i32) i32;
    pub extern "esp_lvgl" fn chart_set_next_value(obj: i32, ser: i32, val: i32) i32;

    pub extern "esp_lvgl" fn img_create(parent: i32) i32;
    pub extern "esp_lvgl" fn img_create_rgb565(w: i32, h: i32, ptr: [*]const u8, len: i32) i32;
    pub extern "esp_lvgl" fn img_set_src(obj: i32, img: i32) i32;
    pub extern "esp_lvgl" fn font_load_bin(ptr: [*]const u8, len: i32) i32;
    pub extern "esp_lvgl" fn font_load_ttf(ptr: [*]const u8, len: i32, px: i32) i32;
    pub extern "esp_lvgl" fn anim_start(obj: i32, target: i32, start_v: i32, end_v: i32, ms: i32, path: i32) i32;
    pub extern "esp_lvgl" fn group_create() i32;
    pub extern "esp_lvgl" fn group_add_obj(g: i32, obj: i32) i32;
};

pub fn screenActive() wk.Error!Obj {
    return .{ .handle = try wk.check(raw.screen_active()) };
}

pub fn dispWidth() wk.Error!i32 {
    return try wk.check(raw.disp_hor_res());
}

pub fn dispHeight() wk.Error!i32 {
    return try wk.check(raw.disp_ver_res());
}

pub fn pollEvent() wk.Error!?Event {
    var ev: Event = undefined;
    const rc = try wk.check(raw.poll_event(&ev));
    return if (rc == 1) ev else null;
}

pub fn waitEvent(timeout_ms: i32) wk.Error!?Event {
    var ev: Event = undefined;
    const rc = try wk.check(raw.wait_event(&ev, timeout_ms));
    return if (rc == 1) ev else null;
}

pub fn loadBinFont(data: []const u8) wk.Error!i32 {
    return try wk.check(raw.font_load_bin(data.ptr, @intCast(data.len)));
}

pub fn loadTtfFont(data: []const u8, px_height: i32) wk.Error!i32 {
    return try wk.check(raw.font_load_ttf(data.ptr, @intCast(data.len), px_height));
}

pub const Timer = struct {
    handle: i32,

    pub fn init(period_ms: i32, cb_id: i32) wk.Error!Timer {
        return .{ .handle = try wk.check(raw.timer_create(period_ms, cb_id)) };
    }

    pub fn deinit(self: Timer) void {
        _ = raw.timer_delete(self.handle);
    }
};

pub const Style = struct {
    handle: i32,

    pub fn init() wk.Error!Style {
        return .{ .handle = try wk.check(raw.style_create()) };
    }

    pub fn deinit(self: Style) void {
        _ = raw.style_delete(self.handle);
    }

    pub fn setProp(self: Style, prop: Prop, val: i32) wk.Error!void {
        _ = try wk.check(raw.style_set_i32(self.handle, @intFromEnum(prop), val));
    }

    pub fn setFont(self: Style, font_id: FontId) wk.Error!void {
        try self.setProp(.text_font_id, @intFromEnum(font_id));
    }

    pub fn setDynFont(self: Style, font_id_or_handle: i32) wk.Error!void {
        try self.setProp(.text_font_id, font_id_or_handle);
    }
};

pub const Obj = struct {
    handle: i32,

    pub fn create(parent: Obj) wk.Error!Obj {
        return .{ .handle = try wk.check(raw.obj_create(parent.handle)) };
    }

    pub fn delete(self: Obj) void {
        _ = raw.obj_delete(self.handle);
    }

    pub fn clean(self: Obj) wk.Error!void {
        _ = try wk.check(raw.obj_clean(self.handle));
    }

    pub fn setPos(self: Obj, x: i32, y: i32) wk.Error!void {
        _ = try wk.check(raw.obj_set_pos(self.handle, x, y));
    }

    pub fn setSize(self: Obj, w: i32, h: i32) wk.Error!void {
        _ = try wk.check(raw.obj_set_size(self.handle, w, h));
    }

    pub fn alignIn(self: Obj, alignment: Align, x_ofs: i32, y_ofs: i32) wk.Error!void {
        _ = try wk.check(raw.obj_align(self.handle, @intFromEnum(alignment), x_ofs, y_ofs));
    }

    pub fn alignTo(self: Obj, base: Obj, alignment: Align, x_ofs: i32, y_ofs: i32) wk.Error!void {
        _ = try wk.check(raw.obj_align_to(self.handle, base.handle, @intFromEnum(alignment), x_ofs, y_ofs));
    }

    pub fn addFlag(self: Obj, flag: i32) wk.Error!void {
        _ = try wk.check(raw.obj_add_flag(self.handle, flag));
    }

    pub fn removeFlag(self: Obj, flag: i32) wk.Error!void {
        _ = try wk.check(raw.obj_remove_flag(self.handle, flag));
    }

    pub fn addState(self: Obj, state: i32) wk.Error!void {
        _ = try wk.check(raw.obj_add_state(self.handle, state));
    }

    pub fn removeState(self: Obj, state: i32) wk.Error!void {
        _ = try wk.check(raw.obj_remove_state(self.handle, state));
    }

    pub fn setFlexFlow(self: Obj, flow: FlexFlow) wk.Error!void {
        _ = try wk.check(raw.obj_set_flex_flow(self.handle, @intFromEnum(flow)));
    }

    pub fn setFlexAlign(self: Obj, main_p: FlexAlign, cross_p: FlexAlign, track_p: FlexAlign) wk.Error!void {
        _ = try wk.check(raw.obj_set_flex_align(
            self.handle,
            @intFromEnum(main_p),
            @intFromEnum(cross_p),
            @intFromEnum(track_p),
        ));
    }

    pub fn setFlexGrow(self: Obj, grow: u8) wk.Error!void {
        _ = try wk.check(raw.obj_set_flex_grow(self.handle, grow));
    }

    pub fn addEvent(self: Obj, code: EventCode, cb_id: i32) wk.Error!void {
        _ = try wk.check(raw.obj_add_event(self.handle, @intFromEnum(code), cb_id));
    }

    pub fn addStyle(self: Obj, style: Style, selector: i32) wk.Error!void {
        _ = try wk.check(raw.obj_add_style(self.handle, style.handle, selector));
    }

    pub fn setStyle(self: Obj, prop: Prop, val: i32, selector: i32) wk.Error!void {
        _ = try wk.check(raw.obj_set_style_i32(self.handle, @intFromEnum(prop), val, selector));
    }

    pub fn setFont(self: Obj, font_id: FontId, selector: i32) wk.Error!void {
        try self.setStyle(.text_font_id, @intFromEnum(font_id), selector);
    }

    pub fn animate(self: Obj, target: AnimTarget, start_v: i32, end_v: i32, ms: i32, path: AnimPath) wk.Error!void {
        _ = try wk.check(raw.anim_start(self.handle, @intFromEnum(target), start_v, end_v, ms, @intFromEnum(path)));
    }
};

pub const Label = struct {
    obj: Obj,

    pub fn create(parent: Obj) wk.Error!Label {
        return .{ .obj = .{ .handle = try wk.check(raw.label_create(parent.handle)) } };
    }

    pub fn setText(self: Label, text: []const u8) wk.Error!void {
        _ = try wk.check(raw.label_set_text(self.obj.handle, text.ptr, @intCast(text.len)));
    }

    pub fn setLongMode(self: Label, mode: i32) wk.Error!void {
        _ = try wk.check(raw.label_set_long_mode(self.obj.handle, mode));
    }
};

pub const Button = struct {
    obj: Obj,

    pub fn create(parent: Obj) wk.Error!Button {
        return .{ .obj = .{ .handle = try wk.check(raw.btn_create(parent.handle)) } };
    }
};

pub const Bar = struct {
    obj: Obj,

    pub fn create(parent: Obj) wk.Error!Bar {
        return .{ .obj = .{ .handle = try wk.check(raw.bar_create(parent.handle)) } };
    }

    pub fn setRange(self: Bar, min_v: i32, max_v: i32) wk.Error!void {
        _ = try wk.check(raw.bar_set_range(self.obj.handle, min_v, max_v));
    }

    pub fn setValue(self: Bar, val: i32, anim: bool) wk.Error!void {
        _ = try wk.check(raw.bar_set_value(self.obj.handle, val, if (anim) 1 else 0));
    }
};

pub const Arc = struct {
    obj: Obj,

    pub fn create(parent: Obj) wk.Error!Arc {
        return .{ .obj = .{ .handle = try wk.check(raw.arc_create(parent.handle)) } };
    }

    pub fn setRange(self: Arc, min_v: i32, max_v: i32) wk.Error!void {
        _ = try wk.check(raw.arc_set_range(self.obj.handle, min_v, max_v));
    }

    pub fn setValue(self: Arc, val: i32) wk.Error!void {
        _ = try wk.check(raw.arc_set_value(self.obj.handle, val));
    }

    pub fn setAngles(self: Arc, bg_start: i32, bg_end: i32, rotation: i32) wk.Error!void {
        _ = try wk.check(raw.arc_set_angles(self.obj.handle, bg_start, bg_end, rotation));
    }
};

pub const Slider = struct {
    obj: Obj,

    pub fn create(parent: Obj) wk.Error!Slider {
        return .{ .obj = .{ .handle = try wk.check(raw.slider_create(parent.handle)) } };
    }

    pub fn setRange(self: Slider, min_v: i32, max_v: i32) wk.Error!void {
        _ = try wk.check(raw.slider_set_range(self.obj.handle, min_v, max_v));
    }

    pub fn setValue(self: Slider, val: i32, anim: bool) wk.Error!void {
        _ = try wk.check(raw.slider_set_value(self.obj.handle, val, if (anim) 1 else 0));
    }

    pub fn getValue(self: Slider) wk.Error!i32 {
        return try wk.check(raw.slider_get_value(self.obj.handle));
    }
};

pub const Chart = struct {
    obj: Obj,

    pub fn create(parent: Obj) wk.Error!Chart {
        return .{ .obj = .{ .handle = try wk.check(raw.chart_create(parent.handle)) } };
    }

    pub fn setType(self: Chart, chart_type: ChartType) wk.Error!void {
        _ = try wk.check(raw.chart_set_type(self.obj.handle, @intFromEnum(chart_type)));
    }

    pub fn setPointCount(self: Chart, count: i32) wk.Error!void {
        _ = try wk.check(raw.chart_set_point_count(self.obj.handle, count));
    }

    pub fn setRange(self: Chart, axis: ChartAxis, min_v: i32, max_v: i32) wk.Error!void {
        _ = try wk.check(raw.chart_set_range(self.obj.handle, @intFromEnum(axis), min_v, max_v));
    }

    pub fn addSeries(self: Chart, rgb: i32, axis: ChartAxis) wk.Error!i32 {
        return try wk.check(raw.chart_add_series(self.obj.handle, rgb, @intFromEnum(axis)));
    }

    pub fn setNextValue(self: Chart, series_idx: i32, value: i32) wk.Error!void {
        _ = try wk.check(raw.chart_set_next_value(self.obj.handle, series_idx, value));
    }
};

pub const Switch = struct {
    obj: Obj,
    pub fn create(parent: Obj) wk.Error!Switch {
        return .{ .obj = .{ .handle = try wk.check(raw.switch_create(parent.handle)) } };
    }
};

pub const Led = struct {
    obj: Obj,
    pub fn create(parent: Obj) wk.Error!Led {
        return .{ .obj = .{ .handle = try wk.check(raw.led_create(parent.handle)) } };
    }
    pub fn set(self: Led, rgb: i32, brightness: u8) wk.Error!void {
        _ = try wk.check(raw.led_set(self.obj.handle, rgb, brightness));
    }
};
