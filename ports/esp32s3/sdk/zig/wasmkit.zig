//! wasmkit Guest SDK for Zig (`wasm32-freestanding` / `wasm32-wasi`).
//!
//! Provides typed Zig wrappers over ESP32 host modules (`wasi_snapshot_preview1`,
//! `esp_sys`, `esp_gpio`, `esp_pwm`, `esp_adc`, `esp_rgb`).

const std = @import("std");

pub const Status = enum(i32) {
    ok = 0,
    invalid_arg = -1,
    denied = -2,
    no_handle = -3,
    timeout = -4,
    io = -5,
    mem_oob = -6,
    unsupported = -7,
    _,
};

pub const Error = error{
    InvalidArg,
    Denied,
    NoHandle,
    Timeout,
    Io,
    MemOob,
    Unsupported,
    Unknown,
};

pub fn check(code: i32) Error!i32 {
    if (code >= 0) return code;
    return switch (@as(Status, @enumFromInt(code))) {
        .invalid_arg => error.InvalidArg,
        .denied => error.Denied,
        .no_handle => error.NoHandle,
        .timeout => error.Timeout,
        .io => error.Io,
        .mem_oob => error.MemOob,
        .unsupported => error.Unsupported,
        else => error.Unknown,
    };
}

pub const wasi = struct {
    const Ciovec = extern struct {
        buf: [*]const u8,
        len: usize,
    };

    pub extern "wasi_snapshot_preview1" fn fd_write(fd: i32, iovs: [*]const Ciovec, iovs_len: usize, nwritten: *usize) i32;
    pub extern "wasi_snapshot_preview1" fn clock_time_get(clock_id: i32, precision: u64, out_ns: *u64) i32;
    pub extern "wasi_snapshot_preview1" fn random_get(buf: [*]u8, buf_len: usize) i32;
    pub extern "wasi_snapshot_preview1" fn proc_exit(code: i32) noreturn;

    pub fn print(msg: []const u8) void {
        const iov = Ciovec{ .buf = msg.ptr, .len = msg.len };
        var nwritten: usize = 0;
        _ = fd_write(1, @ptrCast(&iov), 1, &nwritten);
    }

    pub fn printf(comptime fmt: []const u8, args: anytype) void {
        var buf: [256]u8 = undefined;
        const slice = std.fmt.bufPrint(&buf, fmt, args) catch buf[0..];
        print(slice);
    }

    pub fn clockNs() u64 {
        var ns: u64 = 0;
        _ = clock_time_get(1, 0, &ns);
        return ns;
    }

    pub fn randomBytes(buf: []u8) Error!void {
        const rc = random_get(buf.ptr, buf.len);
        if (rc != 0) return error.Io;
    }
};

pub const sys = struct {
    pub const LogLevel = enum(i32) {
        err = 0,
        warn = 1,
        info = 2,
        debug = 3,
    };

    pub extern "esp_sys" fn sleep_ms(ms: i32) i32;
    pub extern "esp_sys" fn uptime_us() i64;
    pub extern "esp_sys" fn random_u32() i32;
    pub extern "esp_sys" fn random_bytes(ptr: [*]u8, len: i32) i32;
    pub extern "esp_sys" fn heap_free() i32;
    pub extern "esp_sys" fn psram_free() i32;
    pub extern "esp_sys" fn log(level: i32, ptr: [*]const u8, len: i32) i32;

    pub fn sleepMs(ms: i32) void {
        _ = sleep_ms(ms);
    }

    pub fn uptimeUs() i64 {
        return uptime_us();
    }

    pub fn randomU32() u32 {
        return @bitCast(random_u32());
    }

    pub fn randomBytes(buf: []u8) Error!void {
        _ = try check(random_bytes(buf.ptr, @intCast(buf.len)));
    }

    pub fn heapFree() i32 {
        return heap_free();
    }

    pub fn psramFree() i32 {
        return psram_free();
    }

    pub fn logMsg(level: LogLevel, msg: []const u8) void {
        _ = log(@intFromEnum(level), msg.ptr, @intCast(msg.len));
    }
};

pub const gpio = struct {
    pub const Mode = enum(i32) {
        disable = 0,
        input = 1,
        output = 2,
        input_output = 3,
        output_od = 4,
    };

    pub const Pull = enum(i32) {
        none = 0,
        up = 1,
        down = 2,
    };

    pub const Intr = enum(i32) {
        posedge = 1,
        negedge = 2,
        anyedge = 3,
    };

    pub extern "esp_gpio" fn config(pin: i32, mode: i32, pull: i32) i32;
    pub extern "esp_gpio" fn write(pin: i32, level: i32) i32;
    pub extern "esp_gpio" fn read(pin: i32) i32;
    pub extern "esp_gpio" fn irq_enable(pin: i32, intr_type: i32) i32;
    pub extern "esp_gpio" fn irq_disable(pin: i32) i32;
    pub extern "esp_gpio" fn wait_event(out_pin: *i32, out_level: *i32, timeout_ms: i32) i32;

    pub fn configure(pin: i32, mode: Mode, pull: Pull) Error!void {
        _ = try check(config(pin, @intFromEnum(mode), @intFromEnum(pull)));
    }

    pub fn setLevel(pin: i32, high: bool) Error!void {
        _ = try check(write(pin, if (high) 1 else 0));
    }

    pub fn getLevel(pin: i32) Error!bool {
        return (try check(read(pin))) != 0;
    }

    pub fn enableIrq(pin: i32, intr: Intr) Error!void {
        _ = try check(irq_enable(pin, @intFromEnum(intr)));
    }

    pub fn disableIrq(pin: i32) Error!void {
        _ = try check(irq_disable(pin));
    }

    pub const Event = struct {
        pin: i32,
        level: bool,
    };

    pub fn waitEvent(timeout_ms: i32) Error!?Event {
        var pin: i32 = 0;
        var level: i32 = 0;
        const rc = try check(wait_event(&pin, &level, timeout_ms));
        if (rc == 0) return null;
        return .{ .pin = pin, .level = level != 0 };
    }
};

pub const pwm = struct {
    pub extern "esp_pwm" fn open(pin: i32, freq_hz: i32, duty_res_bits: i32) i32;
    pub extern "esp_pwm" fn set_duty(handle: i32, duty: i32) i32;
    pub extern "esp_pwm" fn set_freq(handle: i32, freq_hz: i32) i32;
    pub extern "esp_pwm" fn close(handle: i32) i32;

    pub const Pwm = struct {
        handle: i32,

        pub fn init(pin: i32, freq_hz: i32, duty_res_bits: i32) Error!Pwm {
            return .{ .handle = try check(open(pin, freq_hz, duty_res_bits)) };
        }

        pub fn setDuty(self: Pwm, duty: i32) Error!void {
            _ = try check(set_duty(self.handle, duty));
        }

        pub fn setFreq(self: Pwm, freq_hz: i32) Error!void {
            _ = try check(set_freq(self.handle, freq_hz));
        }

        pub fn deinit(self: Pwm) void {
            _ = close(self.handle);
        }
    };
};

pub const adc = struct {
    pub const Atten = enum(i32) {
        db_0 = 0,
        db_2_5 = 1,
        db_6 = 2,
        db_12 = 3,
    };

    pub extern "esp_adc" fn open(unit: i32, channel: i32, atten: i32) i32;
    pub extern "esp_adc" fn read_raw(handle: i32) i32;
    pub extern "esp_adc" fn read_mv(handle: i32) i32;
    pub extern "esp_adc" fn close(handle: i32) i32;

    pub const Channel = struct {
        handle: i32,

        pub fn init(unit: i32, channel: i32, atten: Atten) Error!Channel {
            return .{ .handle = try check(open(unit, channel, @intFromEnum(atten))) };
        }

        pub fn readRaw(self: Channel) Error!i32 {
            return try check(read_raw(self.handle));
        }

        pub fn readMv(self: Channel) Error!i32 {
            return try check(read_mv(self.handle));
        }

        pub fn deinit(self: Channel) void {
            _ = close(self.handle);
        }
    };
};

pub const rgb = struct {
    pub extern "esp_rgb" fn open(pin: i32, num_leds: i32) i32;
    pub extern "esp_rgb" fn set_pixel(handle: i32, index: i32, r: i32, g: i32, b: i32) i32;
    pub extern "esp_rgb" fn show(handle: i32) i32;
    pub extern "esp_rgb" fn clear(handle: i32) i32;
    pub extern "esp_rgb" fn close(handle: i32) i32;

    pub const Strip = struct {
        handle: i32,

        pub fn init(pin: i32, num_leds: i32) Error!Strip {
            return .{ .handle = try check(open(pin, num_leds)) };
        }

        pub fn setPixel(self: Strip, index: i32, r: u8, g: u8, b: u8) Error!void {
            _ = try check(set_pixel(self.handle, index, r, g, b));
        }

        pub fn showPixels(self: Strip) Error!void {
            _ = try check(show(self.handle));
        }

        pub fn clearPixels(self: Strip) Error!void {
            _ = try check(clear(self.handle));
        }

        pub fn deinit(self: Strip) void {
            _ = close(self.handle);
        }
    };
};
