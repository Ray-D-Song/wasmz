#![no_std]

use core::panic::PanicInfo;
use wasmkit::{
    FmtBuf,
    lvgl::{
        self, Align, Bar, Chart, ChartAxis, ChartType, Flag, FlexAlign, FlexFlow, FontId, Label,
        Led, Obj, Part, Prop, Timer, pct,
    },
    sys, wasi,
};

const CB_REFRESH: i32 = 1;

struct UiState {
    sram_lbl: Label,
    sram_bar: Bar,
    psram_lbl: Label,
    psram_bar: Bar,
    meta_lbl: Label,
    chart: Chart,
    series: i32,
    led: Led,
    ticks: u32,
}

static mut UI: Option<UiState> = None;

#[panic_handler]
fn panic(_info: &PanicInfo) -> ! {
    core::arch::wasm32::unreachable();
}

fn make_card(parent: Obj, height: i32) -> lvgl::Result<Obj> {
    let card = Obj::create(parent)?;
    card.set_size(pct(100), height)?;
    card.set_style(Prop::BgColor, 0x162442, Part::MAIN)?;
    card.set_style(Prop::BorderWidth, 0, Part::MAIN)?;
    card.set_style(Prop::Radius, 8, Part::MAIN)?;
    card.set_style(Prop::PadAll, 6, Part::MAIN)?;
    card.remove_flag(Flag::SCROLLABLE)?;
    Ok(card)
}

fn build_ui() -> lvgl::Result<UiState> {
    let scr = lvgl::screen_active()?;
    scr.set_style(Prop::BgColor, 0x0B1324, Part::MAIN)?;
    scr.set_style(Prop::BgOpa, 255, Part::MAIN)?;
    scr.set_flex_flow(FlexFlow::Column)?;
    scr.set_flex_align(FlexAlign::SpaceBetween, FlexAlign::Center, FlexAlign::Center)?;
    scr.set_style(Prop::PadAll, 6, Part::MAIN)?;
    scr.set_style(Prop::PadRow, 5, Part::MAIN)?;

    // Header
    let hdr = make_card(scr, 30)?;
    let title = Label::create(hdr)?;
    title.obj.set_font(FontId::SimSun16Cjk, Part::MAIN)?;
    title.obj.set_style(Prop::TextColor, 0x5CE1E6, Part::MAIN)?;
    title.set_text("RUST 实时系统")?;
    title.obj.align(Align::LeftMid, 2, 0)?;

    let led = Led::create(hdr)?;
    led.obj.set_size(10, 10)?;
    led.set(0x2EF29B, 255)?;
    led.obj.align(Align::RightMid, -2, 0)?;

    // Card 1: Internal SRAM usage bar + text
    let c_sram = make_card(scr, 44)?;
    c_sram.set_flex_flow(FlexFlow::Column)?;
    c_sram.set_flex_align(FlexAlign::SpaceBetween, FlexAlign::Start, FlexAlign::Center)?;

    let sram_lbl = Label::create(c_sram)?;
    sram_lbl.obj.set_font(FontId::SimSun14Cjk, Part::MAIN)?;
    sram_lbl.obj.set_style(Prop::TextColor, 0xFFFFFF, Part::MAIN)?;
    sram_lbl.set_text("主内存 ...")?;

    let sram_bar = Bar::create(c_sram)?;
    sram_bar.obj.set_size(pct(100), 10)?;
    sram_bar.set_range(0, 100)?;
    sram_bar.obj.set_style(Prop::BgColor, 0x24365C, Part::MAIN)?;
    sram_bar.obj.set_style(Prop::BgColor, 0x38E5B5, Part::INDICATOR)?;

    // Card 2: Octal PSRAM usage bar + text
    let c_psram = make_card(scr, 44)?;
    c_psram.set_flex_flow(FlexFlow::Column)?;
    c_psram.set_flex_align(FlexAlign::SpaceBetween, FlexAlign::Start, FlexAlign::Center)?;

    let psram_lbl = Label::create(c_psram)?;
    psram_lbl.obj.set_font(FontId::SimSun14Cjk, Part::MAIN)?;
    psram_lbl.obj.set_style(Prop::TextColor, 0xFFFFFF, Part::MAIN)?;
    psram_lbl.set_text("外存 ...")?;

    let psram_bar = Bar::create(c_psram)?;
    psram_bar.obj.set_size(pct(100), 10)?;
    psram_bar.set_range(0, 100)?;
    psram_bar.obj.set_style(Prop::BgColor, 0x24365C, Part::MAIN)?;
    psram_bar.obj.set_style(Prop::BgColor, 0x5CE1E6, Part::INDICATOR)?;

    // Card 3: Live SRAM% waveform Chart + Wasm/Tasks/Temp/MinFree metrics
    let bot = Obj::create(scr)?;
    bot.set_size(pct(100), 94)?;
    bot.set_style(Prop::BgOpa, 0, Part::MAIN)?;
    bot.set_style(Prop::BorderWidth, 0, Part::MAIN)?;
    bot.set_style(Prop::PadAll, 0, Part::MAIN)?;
    bot.set_style(Prop::PadColumn, 5, Part::MAIN)?;
    bot.set_flex_flow(FlexFlow::Row)?;
    bot.set_flex_align(FlexAlign::SpaceBetween, FlexAlign::Center, FlexAlign::Center)?;
    bot.remove_flag(Flag::SCROLLABLE)?;

    let chart = Chart::create(bot)?;
    chart.obj.set_size(116, pct(100))?;
    chart.obj.set_style(Prop::BgColor, 0x162442, Part::MAIN)?;
    chart.obj.set_style(Prop::BorderColor, 0x263A66, Part::MAIN)?;
    chart.obj.set_style(Prop::BorderWidth, 1, Part::MAIN)?;
    chart.obj.set_style(Prop::Radius, 8, Part::MAIN)?;
    chart.set_type(ChartType::Line)?;
    chart.set_point_count(16)?;
    chart.set_range(ChartAxis::PrimaryY, 0, 100)?;
    let series = chart.add_series(0x38E5B5, ChartAxis::PrimaryY)?;

    let info_card = Obj::create(bot)?;
    info_card.set_flex_grow(1)?;
    info_card.set_size(90, pct(100))?;
    info_card.set_style(Prop::BgColor, 0x162442, Part::MAIN)?;
    info_card.set_style(Prop::BorderWidth, 0, Part::MAIN)?;
    info_card.set_style(Prop::Radius, 8, Part::MAIN)?;
    info_card.set_style(Prop::PadAll, 6, Part::MAIN)?;
    info_card.remove_flag(Flag::SCROLLABLE)?;

    let meta_lbl = Label::create(info_card)?;
    meta_lbl.obj.set_font(FontId::SimSun14Cjk, Part::MAIN)?;
    meta_lbl.obj.set_style(Prop::TextColor, 0xF5D76E, Part::MAIN)?;
    meta_lbl.set_text("...")?;
    meta_lbl.obj.align(Align::TopLeft, 0, 0)?;

    let state = UiState {
        sram_lbl,
        sram_bar,
        psram_lbl,
        psram_bar,
        meta_lbl,
        chart,
        series,
        led,
        ticks: 0,
    };
    refresh_metrics(&state)?;
    let _ = Timer::start(500, CB_REFRESH)?;
    Ok(state)
}

fn refresh_metrics(ui: &UiState) -> lvgl::Result<()> {
    let sram_total = sys::heap_total_bytes().max(1);
    let sram_free = sys::heap_free_bytes().min(sram_total);
    let sram_used = sram_total - sram_free;
    let sram_pct = ((sram_used as u64 * 100) / sram_total as u64) as i32;
    let sram_min_k = sys::heap_min_free_bytes() / 1024;

    let psram_total = sys::psram_total_bytes().max(1);
    let psram_free = sys::psram_free_bytes().min(psram_total);
    let psram_used = psram_total - psram_free;
    let psram_pct = ((psram_used as u64 * 100) / psram_total as u64) as i32;

    let mut fmt = FmtBuf::<64>::new();
    let s1 = fmt.format(format_args!(
        "主内存 {}/{}K ({}%)",
        sram_used / 1024,
        sram_total / 1024,
        sram_pct
    ));
    ui.sram_lbl.set_text(s1)?;
    ui.sram_bar.set_value(sram_pct, true)?;

    let s2 = fmt.format(format_args!(
        "外存 {}/{}K ({}%)",
        psram_used / 1024,
        psram_total / 1024,
        psram_pct
    ));
    ui.psram_lbl.set_text(s2)?;
    ui.psram_bar.set_value(psram_pct, true)?;

    ui.chart.set_next_value(ui.series, sram_pct)?;

    let wasm_kb = sys::wasm_linear_memory_bytes() / 1024;
    let tasks = sys::freertos_tasks();
    let up_s = (sys::uptime_micros() / 1_000_000).max(0);
    let temp_str = match sys::chip_temp_millicelsius() {
        Ok(mc) => {
            let mut tb = FmtBuf::<24>::new();
            let whole = mc / 1000;
            let frac = (mc.abs() % 1000) / 100;
            let mut out = [0u8; 24];
            let formatted = tb.format(format_args!("{}.{}C", whole, frac));
            let n = formatted.len();
            out[..n].copy_from_slice(formatted.as_bytes());
            (out, n)
        }
        Err(_) => {
            let mut out = [0u8; 24];
            out[..4].copy_from_slice(b"QEMU");
            (out, 4)
        }
    };
    let temp_slice = unsafe { core::str::from_utf8_unchecked(&temp_str.0[..temp_str.1]) };

    let mut meta = FmtBuf::<96>::new();
    let s3 = meta.format(format_args!(
        "WASM:{}K\n最低:{}K\n温度:{}\n工作数:{}\n{}s",
        wasm_kb, sram_min_k, temp_slice, tasks, up_s
    ));
    ui.meta_lbl.set_text(s3)?;
    Ok(())
}

#[unsafe(no_mangle)]
pub extern "C" fn on_init() -> i32 {
    match build_ui() {
        Ok(state) => {
            unsafe {
                UI = Some(state);
            }
            wasi::print("      [rust-wasm] sysmon_rust on_init() ok!\n");
            0
        }
        Err(_) => -1,
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn on_event(cb_id: i32, _obj_h: i32, _code: i32, _value: i32) -> i32 {
    if cb_id != CB_REFRESH {
        return 0;
    }
    let ui_ptr = core::ptr::addr_of_mut!(UI);
    unsafe {
        if let Some(ref mut ui) = *ui_ptr {
            ui.ticks = ui.ticks.wrapping_add(1);
            let bright = if ui.ticks % 2 == 0 { 255 } else { 110 };
            let _ = ui.led.set(0x2EF29B, bright);
            if refresh_metrics(ui).is_err() {
                return -1;
            }
        }
    }
    0
}
