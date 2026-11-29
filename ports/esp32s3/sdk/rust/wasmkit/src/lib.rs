#![no_std]

use core::fmt::{self, Write};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Error {
    InvalidArg,
    Denied,
    NoHandle,
    Timeout,
    Io,
    MemOob,
    Unsupported,
    NotFound,
    Unknown(i32),
}

pub type Result<T> = core::result::Result<T, Error>;

pub fn check(code: i32) -> Result<i32> {
    if code >= 0 {
        return Ok(code);
    }
    Err(match code {
        -1 => Error::InvalidArg,
        -2 => Error::Denied,
        -3 => Error::NoHandle,
        -4 => Error::Timeout,
        -5 => Error::Io,
        -6 => Error::MemOob,
        -7 => Error::Unsupported,
        -8 => Error::NotFound,
        other => Error::Unknown(other),
    })
}

/// Fixed-capacity stack string formatter for `#![no_std]` Wasm guests (zero heap allocation).
pub struct FmtBuf<const N: usize> {
    buf: [u8; N],
    len: usize,
}

impl<const N: usize> FmtBuf<N> {
    pub const fn new() -> Self {
        Self {
            buf: [0; N],
            len: 0,
        }
    }

    pub fn format(&mut self, args: fmt::Arguments<'_>) -> &str {
        self.len = 0;
        let _ = self.write_fmt(args);
        // SAFETY: `Write::write_str` only receives valid UTF-8 `&str` slices and
        // truncates on UTF-8 char boundaries below.
        unsafe { core::str::from_utf8_unchecked(&self.buf[..self.len]) }
    }
}

impl<const N: usize> Write for FmtBuf<N> {
    fn write_str(&mut self, s: &str) -> fmt::Result {
        let avail = N - self.len;
        if avail == 0 {
            return Ok(());
        }
        let bytes = s.as_bytes();
        let mut take = if bytes.len() <= avail { bytes.len() } else { avail };
        while take > 0 && !s.is_char_boundary(take) {
            take -= 1;
        }
        self.buf[self.len..self.len + take].copy_from_slice(&bytes[..take]);
        self.len += take;
        Ok(())
    }
}

pub mod wasi {
    #[repr(C)]
    struct Ciovec {
        ptr: *const u8,
        len: usize,
    }

    #[link(wasm_import_module = "wasi_snapshot_preview1")]
    unsafe extern "C" {
        fn fd_write(fd: i32, iovs: *const Ciovec, iovs_len: usize, nwritten: *mut usize) -> i32;
    }

    pub fn print(msg: &str) {
        let iov = Ciovec {
            ptr: msg.as_ptr(),
            len: msg.len(),
        };
        let mut written: usize = 0;
        unsafe {
            let _ = fd_write(1, &iov, 1, &mut written);
        }
    }
}

pub mod sys {
    use super::{Result, check};

    #[link(wasm_import_module = "esp_sys")]
    unsafe extern "C" {
        fn sleep_ms(ms: i32) -> i32;
        fn uptime_us() -> i64;
        fn heap_free() -> i32;
        fn heap_total() -> i32;
        fn heap_min_free() -> i32;
        fn psram_free() -> i32;
        fn psram_total() -> i32;
        fn psram_min_free() -> i32;
        fn task_count() -> i32;
        fn cpu_temp_mc() -> i32;
        fn log(level: i32, ptr: *const u8, len: i32) -> i32;
    }

    pub fn sleep_millis(ms: i32) {
        unsafe {
            let _ = sleep_ms(ms);
        }
    }

    pub fn uptime_micros() -> i64 {
        unsafe { uptime_us() }
    }

    pub fn heap_free_bytes() -> u32 {
        unsafe { heap_free().max(0) as u32 }
    }

    pub fn heap_total_bytes() -> u32 {
        unsafe { heap_total().max(0) as u32 }
    }

    pub fn heap_min_free_bytes() -> u32 {
        unsafe { heap_min_free().max(0) as u32 }
    }

    pub fn psram_free_bytes() -> u32 {
        unsafe { psram_free().max(0) as u32 }
    }

    pub fn psram_total_bytes() -> u32 {
        unsafe { psram_total().max(0) as u32 }
    }

    pub fn psram_min_free_bytes() -> u32 {
        unsafe { psram_min_free().max(0) as u32 }
    }

    pub fn freertos_tasks() -> u32 {
        unsafe { task_count().max(0) as u32 }
    }

    pub fn chip_temp_millicelsius() -> Result<i32> {
        check(unsafe { cpu_temp_mc() })
    }

    /// Returns the total size of Wasm linear memory 0 in bytes.
    pub fn wasm_linear_memory_bytes() -> usize {
        core::arch::wasm32::memory_size(0) * 65536
    }

    pub fn log_info(msg: &str) {
        unsafe {
            let _ = log(2, msg.as_ptr(), msg.len() as i32);
        }
    }
}

pub mod lvgl {
    pub use super::Result;
    use super::check;

    pub const SIZE_CONTENT: i32 = 0x3FFF_FFFF;

    pub const fn pct(x: i32) -> i32 {
        if x < 0 {
            let clamped = if x < -268_435_455 { -268_435_455 } else { x };
            0x2000_0000 | (268_435_455 - clamped)
        } else {
            let clamped = if x > 268_435_455 { 268_435_455 } else { x };
            0x2000_0000 | clamped
        }
    }

    #[repr(C)]
    #[derive(Clone, Copy)]
    pub struct Event {
        pub cb_id: i32,
        pub obj_h: i32,
        pub code: i32,
        pub value: i32,
    }

    #[repr(i32)]
    #[derive(Clone, Copy)]
    pub enum Align {
        Default = 0,
        TopLeft = 1,
        TopMid = 2,
        TopRight = 3,
        BottomLeft = 4,
        BottomMid = 5,
        BottomRight = 6,
        LeftMid = 7,
        RightMid = 8,
        Center = 9,
    }

    #[repr(i32)]
    #[derive(Clone, Copy)]
    pub enum FlexFlow {
        Row = 0x00,
        Column = 0x01,
        RowWrap = 0x04,
        ColumnWrap = 0x05,
    }

    #[repr(i32)]
    #[derive(Clone, Copy)]
    pub enum FlexAlign {
        Start = 0,
        End = 1,
        Center = 2,
        SpaceEvenly = 3,
        SpaceAround = 4,
        SpaceBetween = 5,
    }

    #[repr(i32)]
    #[derive(Clone, Copy)]
    pub enum EventCode {
        Clicked = 7,
        ValueChanged = 29,
    }

    pub struct Part;
    impl Part {
        pub const MAIN: i32 = 0x00_0000;
        pub const INDICATOR: i32 = 0x02_0000;
        pub const KNOB: i32 = 0x03_0000;
    }

    pub struct State;
    impl State {
        pub const CHECKED: i32 = 0x0001;
        pub const PRESSED: i32 = 0x0020;
    }

    pub struct Flag;
    impl Flag {
        pub const HIDDEN: i32 = 1 << 0;
        pub const CLICKABLE: i32 = 1 << 1;
        pub const SCROLLABLE: i32 = 1 << 4;
    }

    #[repr(i32)]
    #[derive(Clone, Copy)]
    pub enum FontId {
        Default = 0,
        Montserrat12 = 12,
        Montserrat14 = 14,
        Montserrat16 = 16,
        Montserrat20 = 20,
        Montserrat24 = 24,
        SimSun14Cjk = 1014,
        SimSun16Cjk = 1016,
    }

    #[repr(i32)]
    #[derive(Clone, Copy)]
    pub enum Prop {
        Width = 1,
        Height = 2,
        PadTop = 5,
        PadBottom = 6,
        PadLeft = 7,
        PadRight = 8,
        PadRow = 9,
        PadColumn = 10,
        PadAll = 11,
        Radius = 12,
        Opa = 13,
        BgColor = 20,
        BgOpa = 21,
        BorderColor = 24,
        BorderWidth = 25,
        TextColor = 40,
        TextAlign = 42,
        TextFontId = 45,
        ArcWidth = 50,
        ArcColor = 51,
        ClipCorner = 65,
    }

    #[repr(i32)]
    #[derive(Clone, Copy)]
    pub enum ChartType {
        Line = 1,
        Bar = 2,
    }

    #[repr(i32)]
    #[derive(Clone, Copy)]
    pub enum ChartAxis {
        PrimaryY = 0,
        SecondaryY = 1,
    }

    #[repr(i32)]
    #[derive(Clone, Copy)]
    pub enum AnimTarget {
        ArcVal = 6,
        BarVal = 7,
    }

    #[repr(i32)]
    #[derive(Clone, Copy)]
    pub enum AnimPath {
        Linear = 0,
        EaseOut = 2,
        EaseInOut = 3,
    }

    pub mod raw {
        use super::Event;

        #[link(wasm_import_module = "esp_lvgl")]
        unsafe extern "C" {
            pub fn screen_active() -> i32;
            pub fn obj_clean(obj: i32) -> i32;
            pub fn timer_create(period_ms: i32, cb_id: i32) -> i32;
            pub fn timer_delete(timer: i32) -> i32;
            pub fn poll_event(out_ev: *mut Event) -> i32;
            pub fn wait_event(out_ev: *mut Event, timeout_ms: i32) -> i32;
            pub fn obj_create(parent: i32) -> i32;
            pub fn obj_delete(obj: i32) -> i32;
            pub fn obj_set_pos(obj: i32, x: i32, y: i32) -> i32;
            pub fn obj_set_size(obj: i32, w: i32, h: i32) -> i32;
            pub fn obj_align(obj: i32, align: i32, x: i32, y: i32) -> i32;
            pub fn obj_add_flag(obj: i32, flag: i32) -> i32;
            pub fn obj_remove_flag(obj: i32, flag: i32) -> i32;
            pub fn obj_set_flex_flow(obj: i32, flow: i32) -> i32;
            pub fn obj_set_flex_align(obj: i32, m: i32, c: i32, t: i32) -> i32;
            pub fn obj_set_flex_grow(obj: i32, grow: i32) -> i32;
            pub fn obj_add_event(obj: i32, code: i32, cb_id: i32) -> i32;
            pub fn style_create() -> i32;
            pub fn style_delete(style: i32) -> i32;
            pub fn style_set_i32(style: i32, prop: i32, val: i32) -> i32;
            pub fn obj_add_style(obj: i32, style: i32, selector: i32) -> i32;
            pub fn obj_set_style_i32(obj: i32, prop: i32, val: i32, selector: i32) -> i32;
            pub fn label_create(parent: i32) -> i32;
            pub fn label_set_text(obj: i32, ptr: *const u8, len: i32) -> i32;
            pub fn btn_create(parent: i32) -> i32;
            pub fn bar_create(parent: i32) -> i32;
            pub fn bar_set_range(obj: i32, min_v: i32, max_v: i32) -> i32;
            pub fn bar_set_value(obj: i32, val: i32, anim: i32) -> i32;
            pub fn arc_create(parent: i32) -> i32;
            pub fn arc_set_range(obj: i32, min_v: i32, max_v: i32) -> i32;
            pub fn arc_set_value(obj: i32, val: i32) -> i32;
            pub fn arc_set_angles(obj: i32, bg_s: i32, bg_e: i32, rot: i32) -> i32;
            pub fn led_create(parent: i32) -> i32;
            pub fn led_set(obj: i32, rgb: i32, bright: i32) -> i32;
            pub fn chart_create(parent: i32) -> i32;
            pub fn chart_set_type(obj: i32, t: i32) -> i32;
            pub fn chart_set_point_count(obj: i32, cnt: i32) -> i32;
            pub fn chart_set_range(obj: i32, axis: i32, min_v: i32, max_v: i32) -> i32;
            pub fn chart_add_series(obj: i32, rgb: i32, axis: i32) -> i32;
            pub fn chart_set_next_value(obj: i32, ser: i32, val: i32) -> i32;
            pub fn anim_start(obj: i32, target: i32, start_v: i32, end_v: i32, ms: i32, path: i32) -> i32;
        }
    }

    pub fn screen_active() -> Result<Obj> {
        Ok(Obj {
            handle: check(unsafe { raw::screen_active() })?,
        })
    }

    #[derive(Clone, Copy)]
    pub struct Timer {
        pub handle: i32,
    }

    impl Timer {
        pub fn start(period_ms: i32, cb_id: i32) -> Result<Self> {
            Ok(Self {
                handle: check(unsafe { raw::timer_create(period_ms, cb_id) })?,
            })
        }
    }

    #[derive(Clone, Copy)]
    pub struct Obj {
        pub handle: i32,
    }

    impl Obj {
        pub fn create(parent: Obj) -> Result<Self> {
            Ok(Self {
                handle: check(unsafe { raw::obj_create(parent.handle) })?,
            })
        }

        pub fn set_size(self, w: i32, h: i32) -> Result<()> {
            check(unsafe { raw::obj_set_size(self.handle, w, h) })?;
            Ok(())
        }

        pub fn align(self, align: Align, x: i32, y: i32) -> Result<()> {
            check(unsafe { raw::obj_align(self.handle, align as i32, x, y) })?;
            Ok(())
        }

        pub fn remove_flag(self, flag: i32) -> Result<()> {
            check(unsafe { raw::obj_remove_flag(self.handle, flag) })?;
            Ok(())
        }

        pub fn set_flex_flow(self, flow: FlexFlow) -> Result<()> {
            check(unsafe { raw::obj_set_flex_flow(self.handle, flow as i32) })?;
            Ok(())
        }

        pub fn set_flex_align(self, m: FlexAlign, c: FlexAlign, t: FlexAlign) -> Result<()> {
            check(unsafe { raw::obj_set_flex_align(self.handle, m as i32, c as i32, t as i32) })?;
            Ok(())
        }

        pub fn set_flex_grow(self, grow: u8) -> Result<()> {
            check(unsafe { raw::obj_set_flex_grow(self.handle, grow as i32) })?;
            Ok(())
        }

        pub fn set_style(self, prop: Prop, val: i32, selector: i32) -> Result<()> {
            check(unsafe { raw::obj_set_style_i32(self.handle, prop as i32, val, selector) })?;
            Ok(())
        }

        pub fn set_font(self, font: FontId, selector: i32) -> Result<()> {
            self.set_style(Prop::TextFontId, font as i32, selector)
        }

        pub fn add_event(self, code: EventCode, cb_id: i32) -> Result<()> {
            check(unsafe { raw::obj_add_event(self.handle, code as i32, cb_id) })?;
            Ok(())
        }
    }

    #[derive(Clone, Copy)]
    pub struct Label {
        pub obj: Obj,
    }

    impl Label {
        pub fn create(parent: Obj) -> Result<Self> {
            Ok(Self {
                obj: Obj {
                    handle: check(unsafe { raw::label_create(parent.handle) })?,
                },
            })
        }

        pub fn set_text(self, text: &str) -> Result<()> {
            check(unsafe { raw::label_set_text(self.obj.handle, text.as_ptr(), text.len() as i32) })?;
            Ok(())
        }
    }

    #[derive(Clone, Copy)]
    pub struct Bar {
        pub obj: Obj,
    }

    impl Bar {
        pub fn create(parent: Obj) -> Result<Self> {
            Ok(Self {
                obj: Obj {
                    handle: check(unsafe { raw::bar_create(parent.handle) })?,
                },
            })
        }

        pub fn set_range(self, min_v: i32, max_v: i32) -> Result<()> {
            check(unsafe { raw::bar_set_range(self.obj.handle, min_v, max_v) })?;
            Ok(())
        }

        pub fn set_value(self, val: i32, anim: bool) -> Result<()> {
            check(unsafe { raw::bar_set_value(self.obj.handle, val, if anim { 1 } else { 0 }) })?;
            Ok(())
        }
    }

    #[derive(Clone, Copy)]
    pub struct Chart {
        pub obj: Obj,
    }

    impl Chart {
        pub fn create(parent: Obj) -> Result<Self> {
            Ok(Self {
                obj: Obj {
                    handle: check(unsafe { raw::chart_create(parent.handle) })?,
                },
            })
        }

        pub fn set_type(self, t: ChartType) -> Result<()> {
            check(unsafe { raw::chart_set_type(self.obj.handle, t as i32) })?;
            Ok(())
        }

        pub fn set_point_count(self, cnt: i32) -> Result<()> {
            check(unsafe { raw::chart_set_point_count(self.obj.handle, cnt) })?;
            Ok(())
        }

        pub fn set_range(self, axis: ChartAxis, min_v: i32, max_v: i32) -> Result<()> {
            check(unsafe { raw::chart_set_range(self.obj.handle, axis as i32, min_v, max_v) })?;
            Ok(())
        }

        pub fn add_series(self, rgb: i32, axis: ChartAxis) -> Result<i32> {
            check(unsafe { raw::chart_add_series(self.obj.handle, rgb, axis as i32) })
        }

        pub fn set_next_value(self, series: i32, value: i32) -> Result<()> {
            check(unsafe { raw::chart_set_next_value(self.obj.handle, series, value) })?;
            Ok(())
        }
    }

    #[derive(Clone, Copy)]
    pub struct Led {
        pub obj: Obj,
    }

    impl Led {
        pub fn create(parent: Obj) -> Result<Self> {
            Ok(Self {
                obj: Obj {
                    handle: check(unsafe { raw::led_create(parent.handle) })?,
                },
            })
        }

        pub fn set(self, rgb: i32, brightness: u8) -> Result<()> {
            check(unsafe { raw::led_set(self.obj.handle, rgb, brightness as i32) })?;
            Ok(())
        }
    }
}
