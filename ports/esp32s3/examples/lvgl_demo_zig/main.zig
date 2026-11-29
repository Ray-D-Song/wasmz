const std = @import("std");
const wk = @import("wasmkit");
const lv = wk.lvgl;

const CB_TIMER: i32 = 1;
const CB_BTN_CLICK: i32 = 2;

var g_arc: lv.Arc = undefined;
var g_chart: lv.Chart = undefined;
var g_ser: i32 = 0;
var g_stat_lbl: lv.Label = undefined;
var g_btn_lbl: lv.Label = undefined;
var g_tick: i32 = 0;
var g_clicks: i32 = 0;

/// Reactor entry point: builds a 240x240 dark dashboard using Flex layout, CJK + English fonts,
/// animated Arc, live Chart, and clickable Button.
export fn on_init() i32 {
    const scr = lv.screenActive() catch return -1;
    scr.setStyle(.bg_color, 0x0B1324, lv.Part.main) catch return -2;
    scr.setStyle(.bg_opa, 255, lv.Part.main) catch return -2;
    scr.setFlexFlow(.column) catch return -3;
    scr.setFlexAlign(.space_between, .center, .center) catch return -3;
    scr.setStyle(.pad_all, 8, lv.Part.main) catch return -3;
    scr.setStyle(.pad_row, 6, lv.Part.main) catch return -3;

    // Header card (CJK SimSun 16 + badge)
    const header = lv.Obj.create(scr) catch return -4;
    header.setSize(lv.pct(100), 34) catch return -4;
    header.setStyle(.bg_color, 0x162442, lv.Part.main) catch return -4;
    header.setStyle(.border_width, 0, lv.Part.main) catch return -4;
    header.setStyle(.radius, 8, lv.Part.main) catch return -4;
    header.setStyle(.pad_left, 10, lv.Part.main) catch return -4;
    header.setStyle(.pad_right, 10, lv.Part.main) catch return -4;
    header.removeFlag(lv.Flag.scrollable) catch return -4;

    const title = lv.Label.create(header) catch return -5;
    title.obj.setFont(.simsun_16_cjk, lv.Part.main) catch return -5;
    title.obj.setStyle(.text_color, 0x5CE1E6, lv.Part.main) catch return -5;
    title.setText("实时系统正常") catch return -5;
    title.obj.alignIn(.left_mid, 0, 0) catch return -5;

    const led = lv.Led.create(header) catch return -6;
    led.obj.setSize(10, 10) catch return -6;
    led.set(0x2EF29B, 255) catch return -6;
    led.obj.alignIn(.right_mid, 0, 0) catch return -6;

    // Middle row: Arc gauge + Live Waveform Chart
    const mid = lv.Obj.create(scr) catch return -7;
    mid.setSize(lv.pct(100), 124) catch return -7;
    mid.setStyle(.bg_opa, 0, lv.Part.main) catch return -7;
    mid.setStyle(.border_width, 0, lv.Part.main) catch return -7;
    mid.setStyle(.pad_all, 0, lv.Part.main) catch return -7;
    mid.setStyle(.pad_column, 6, lv.Part.main) catch return -7;
    mid.setFlexFlow(.row) catch return -7;
    mid.setFlexAlign(.space_between, .center, .center) catch return -7;
    mid.removeFlag(lv.Flag.scrollable) catch return -7;

    // Left card with animated Arc
    const arc_card = lv.Obj.create(mid) catch return -8;
    arc_card.setSize(96, lv.pct(100)) catch return -8;
    arc_card.setStyle(.bg_color, 0x162442, lv.Part.main) catch return -8;
    arc_card.setStyle(.border_width, 0, lv.Part.main) catch return -8;
    arc_card.setStyle(.radius, 10, lv.Part.main) catch return -8;
    arc_card.setStyle(.pad_all, 4, lv.Part.main) catch return -8;
    arc_card.removeFlag(lv.Flag.scrollable) catch return -8;

    g_arc = lv.Arc.create(arc_card) catch return -9;
    g_arc.obj.setSize(76, 76) catch return -9;
    g_arc.obj.alignIn(.top_mid, 0, 2) catch return -9;
    g_arc.setRange(0, 100) catch return -9;
    g_arc.setAngles(135, 45, 0) catch return -9;
    g_arc.setValue(42) catch return -9;
    g_arc.obj.setStyle(.arc_width, 8, lv.Part.main) catch return -9;
    g_arc.obj.setStyle(.arc_color, 0x263A66, lv.Part.main) catch return -9;
    g_arc.obj.setStyle(.arc_width, 8, lv.Part.indicator) catch return -9;
    g_arc.obj.setStyle(.arc_color, 0x38E5B5, lv.Part.indicator) catch return -9;
    g_arc.obj.setStyle(.bg_opa, 0, lv.Part.knob) catch return -9;
    g_arc.obj.removeFlag(lv.Flag.clickable) catch return -9;

    g_stat_lbl = lv.Label.create(arc_card) catch return -10;
    g_stat_lbl.obj.setFont(.simsun_14_cjk, lv.Part.main) catch return -10;
    g_stat_lbl.obj.setStyle(.text_color, 0xF5D76E, lv.Part.main) catch return -10;
    g_stat_lbl.setText("42% 内存") catch return -10;
    g_stat_lbl.obj.alignIn(.bottom_mid, 0, -2) catch return -10;

    // Smooth entry arc sweep animation
    g_arc.obj.animate(.arc_val, 0, 68, 700, .ease_out) catch return -11;

    // Right card: Live Chart
    g_chart = lv.Chart.create(mid) catch return -12;
    g_chart.obj.setFlexGrow(1) catch return -12;
    g_chart.obj.setSize(100, lv.pct(100)) catch return -12;
    g_chart.obj.setStyle(.bg_color, 0x162442, lv.Part.main) catch return -12;
    g_chart.obj.setStyle(.border_color, 0x263A66, lv.Part.main) catch return -12;
    g_chart.obj.setStyle(.border_width, 1, lv.Part.main) catch return -12;
    g_chart.obj.setStyle(.radius, 10, lv.Part.main) catch return -12;
    g_chart.setType(.line) catch return -12;
    g_chart.setPointCount(16) catch return -12;
    g_chart.setRange(.primary_y, 10, 95) catch return -12;
    g_ser = g_chart.addSeries(0x5CE1E6, .primary_y) catch return -12;

    const seed = [_]i32{ 28, 36, 42, 38, 54, 62, 58, 70, 66, 74, 69, 80 };
    for (seed) |v| {
        g_chart.setNextValue(g_ser, v) catch return -13;
    }

    // Footer row: Interactive button (works on SDL2 mouse click or host event)
    const footer = lv.Obj.create(scr) catch return -14;
    footer.setSize(lv.pct(100), 48) catch return -14;
    footer.setStyle(.bg_opa, 0, lv.Part.main) catch return -14;
    footer.setStyle(.border_width, 0, lv.Part.main) catch return -14;
    footer.setStyle(.pad_all, 0, lv.Part.main) catch return -14;
    footer.setFlexFlow(.row) catch return -14;
    footer.setFlexAlign(.space_between, .center, .center) catch return -14;
    footer.removeFlag(lv.Flag.scrollable) catch return -14;

    const btn = lv.Button.create(footer) catch return -15;
    btn.obj.setSize(lv.pct(100), 42) catch return -15;
    btn.obj.setStyle(.bg_color, 0x1E6FFB, lv.Part.main) catch return -15;
    btn.obj.setStyle(.bg_color, 0x3A86FF, lv.Part.main | lv.State.pressed) catch return -15;
    btn.obj.setStyle(.radius, 10, lv.Part.main) catch return -15;
    btn.obj.addEvent(.clicked, CB_BTN_CLICK) catch return -15;

    g_btn_lbl = lv.Label.create(btn.obj) catch return -16;
    g_btn_lbl.obj.setFont(.simsun_16_cjk, lv.Part.main) catch return -16;
    g_btn_lbl.obj.setStyle(.text_color, 0xFFFFFF, lv.Part.main) catch return -16;
    g_btn_lbl.setText("WASMZ 实时波形: 0") catch return -16;
    g_btn_lbl.obj.alignIn(.center, 0, 0) catch return -16;

    // Periodic 350ms UI update timer driven through Reactor queue
    _ = lv.Timer.init(350, CB_TIMER) catch return -17;

    wk.wasi.print("      [wasm-lvgl] Reactor on_init() complete!\n");
    return 0;
}

/// Reactor event handler: called safely on the Wasm thread whenever LVGL fires a timer or UI event.
export fn on_event(cb_id: i32, obj_h: i32, code: i32, value: i32) i32 {
    _ = obj_h;
    _ = code;
    _ = value;

    switch (cb_id) {
        CB_TIMER => {
            g_tick += 1;
            const wave = [_]i32{ 34, 48, 62, 55, 72, 84, 76, 65, 52, 40, 58, 79 };
            const sample = wave[@intCast(@mod(g_tick, @as(i32, wave.len)))];
            g_chart.setNextValue(g_ser, sample) catch return -1;
            g_arc.setValue(sample) catch return -1;

            var buf: [32]u8 = undefined;
            const txt = std.fmt.bufPrint(&buf, "{d}% 实时", .{sample}) catch return -2;
            g_stat_lbl.setText(txt) catch return -1;
        },
        CB_BTN_CLICK => {
            g_clicks += 1;
            var buf: [40]u8 = undefined;
            const txt = std.fmt.bufPrint(&buf, "WASMZ 实时波形: {d}", .{g_clicks}) catch return -2;
            g_btn_lbl.setText(txt) catch return -1;
        },
        else => {},
    }
    return 0;
}

/// Trap cleanup self-test for LVGL handles (style + obj + timer).
export fn leak_lvgl_and_trap() void {
    const scr = lv.screenActive() catch unreachable;
    const st = lv.Style.init() catch unreachable;
    const box = lv.Obj.create(scr) catch unreachable;
    box.addStyle(st, lv.Part.main) catch unreachable;
    _ = lv.Timer.init(1000, CB_TIMER) catch unreachable;
    @trap();
}
