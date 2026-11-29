const wk = @import("wasmkit");

/// Common onboard WS2818 / WS2812 pin on ESP32-S3 DevKitC boards (change to 38 if needed).
const RGB_PIN: i32 = 48;
const TEST_GPIO_PIN: i32 = 2;
const TEST_PWM_PIN: i32 = 4;

export fn run_hw_demo() i32 {
    wk.wasi.printf("      [wasm-guest] Hello from Zig Wasm! internal={d} psram={d}\n", .{
        wk.sys.heapFree(),
        wk.sys.psramFree(),
    });
    wk.sys.logMsg(.info, "esp_sys.log from wasm guest");

    // 1. Timer + sleep_ms + RNG
    const t0 = wk.sys.uptimeUs();
    wk.sys.sleepMs(20);
    const t1 = wk.sys.uptimeUs();
    if (t1 <= t0) return -101;

    var rand_buf: [16]u8 = @splat(0);
    wk.sys.randomBytes(&rand_buf) catch return -102;
    var any_nonzero = false;
    for (rand_buf) |b| {
        if (b != 0) any_nonzero = true;
    }
    if (!any_nonzero) return -103;

    // 2. Sandbox policy: Flash/PSRAM pins (26..37) and UART0 (43..44) MUST be denied
    if (wk.gpio.configure(33, .output, .none)) |_| return -201 else |err| {
        if (err != error.Denied) return -202;
    }
    if (wk.gpio.configure(26, .output, .none)) |_| return -203 else |err| {
        if (err != error.Denied) return -204;
    }
    if (wk.gpio.configure(43, .output, .none)) |_| return -205 else |err| {
        if (err != error.Denied) return -206;
    }

    // 3. ADC Oneshot (ADC1_CH0 == GPIO1) — also tells us whether we're on QEMU (no SAR ADC)
    var in_qemu = false;
    {
        const ch = wk.adc.Channel.init(1, 0, .db_12) catch return -501;
        defer ch.deinit();
        if (ch.readRaw()) |raw| {
            const mv = ch.readMv() catch return -503;
            wk.wasi.printf("      [wasm-guest] ADC1_CH0 raw={d} mv={d}\n", .{ raw, mv });
        } else |err| switch (err) {
            error.Unsupported => {
                in_qemu = true;
                wk.wasi.print("      [wasm-guest] ADC1_CH0 skipped (unemulated in QEMU)\n");
            },
            else => return -502,
        }
    }

    // 4. Safe GPIO input/output loopback on pad
    wk.gpio.configure(TEST_GPIO_PIN, .input_output, .none) catch return -301;
    wk.gpio.setLevel(TEST_GPIO_PIN, true) catch return -302;
    const high = wk.gpio.getLevel(TEST_GPIO_PIN) catch return -303;
    if (!in_qemu and !high) return -304;
    wk.gpio.setLevel(TEST_GPIO_PIN, false) catch return -305;
    const low = wk.gpio.getLevel(TEST_GPIO_PIN) catch return -306;
    if (!in_qemu and low) return -307;

    // 5. PWM (LEDC)
    const p = wk.pwm.Pwm.init(TEST_PWM_PIN, 1000, 8) catch return -401;
    p.setDuty(128) catch {
        p.deinit();
        return -402;
    };
    p.setFreq(2000) catch {
        p.deinit();
        return -403;
    };
    p.deinit();

    // 6. WS2818 / WS2812 RGB LED via RMT
    const strip = wk.rgb.Strip.init(RGB_PIN, 1) catch return -601;
    defer strip.deinit();

    const colors = [_][3]u8{
        .{ 0x18, 0x00, 0x00 }, // Red
        .{ 0x00, 0x18, 0x00 }, // Green
        .{ 0x00, 0x00, 0x18 }, // Blue
        .{ 0x04, 0x10, 0x06 }, // Soft mint (left latched on physical board)
    };
    var rgb_timeouts: u32 = 0;
    for (colors) |c| {
        strip.setPixel(0, c[0], c[1], c[2]) catch return -602;
        strip.showPixels() catch |err| switch (err) {
            error.Timeout => {
                if (!in_qemu) return -604;
                rgb_timeouts += 1;
            },
            else => return -603,
        };
        wk.sys.sleepMs(120);
    }
    wk.wasi.printf("      [wasm-guest] WS2818 GPIO{d} cycle done (timeouts={d})\n", .{
        RGB_PIN,
        rgb_timeouts,
    });

    // 7. NVS persistent key/value + blob + erase + NotFound check
    {
        const store = wk.nvs.Store.init("wasmz_test", false) catch return -701;
        const prev = store.getI32("boot_cnt") catch |err| switch (err) {
            error.NotFound => @as(i32, 0),
            else => {
                store.deinit();
                return -702;
            },
        };
        const next_cnt = prev + 1;
        store.setI32("boot_cnt", next_cnt) catch {
            store.deinit();
            return -703;
        };
        const blob_in = [_]u8{ 0x57, 0x41, 0x53, 0x4D, 0x33, 0x32 }; // "WASM32"
        store.setBlob("magic", &blob_in) catch {
            store.deinit();
            return -704;
        };
        store.flush() catch {
            store.deinit();
            return -705;
        };
        store.deinit();

        const ro = wk.nvs.Store.init("wasmz_test", true) catch return -706;
        defer ro.deinit();
        const check_cnt = ro.getI32("boot_cnt") catch return -707;
        if (check_cnt != next_cnt) return -708;

        var blob_out: [16]u8 = undefined;
        const got_blob = ro.getBlob("magic", &blob_out) catch return -709;
        if (got_blob.len != blob_in.len) return -710;
        for (blob_in, got_blob) |a, b| {
            if (a != b) return -711;
        }
        if (ro.getI32("missing_k")) |_| return -712 else |err| {
            if (err != error.NotFound) return -713;
        }
        wk.wasi.printf("      [wasm-guest] NVS ok (boot_cnt={d}, blob={d}B)\n", .{
            check_cnt,
            got_blob.len,
        });
    }

    // 8. I2C bus policy + probe test
    {
        if (wk.i2c.Bus.init(0, 26, 9, 7)) |bad| {
            bad.deinit();
            return -801;
        } else |err| {
            if (err != error.Denied) return -802;
        }

        const bus = wk.i2c.Bus.init(0, 8, 9, 7) catch return -803;
        defer bus.deinit();

        const found_3c = bus.probeAddr(0x3C, 20) catch |err| switch (err) {
            error.Timeout => false,
            else => return -804,
        };
        wk.wasi.printf("      [wasm-guest] I2C probe 0x3C={s}\n", .{if (found_3c) "ACK" else "NACK"});
    }

    // 9. UART1 open + console UART0 denial check (avoid ST7789 RES=17)
    {
        if (wk.uart.Port.init(0, 43, 44, 115200)) |bad| {
            bad.deinit();
            return -901;
        } else |err| {
            if (err != error.Denied) return -902;
        }

        const port = wk.uart.Port.init(1, 18, 7, 115200) catch return -903;
        defer port.deinit();
        const sent = port.writeBytes("wasmkit-uart1\n") catch return -904;
        var rx: [8]u8 = undefined;
        const recvd = port.readBytes(&rx, 5) catch return -905;
        wk.wasi.printf("      [wasm-guest] UART1 tx={d} rx={d}\n", .{ sent, recvd });
    }

    // 10. SPI3 bus + device + 16-byte DMA/polling TX test (keep SPI2 dedicated to ST7789 LVGL)
    {
        if (wk.spi.Bus.init(3, 26, 6, -1, 4096)) |bad| {
            bad.deinit();
            return -1001;
        } else |err| {
            if (err != error.Denied) return -1002;
        }

        const bus = wk.spi.Bus.init(3, 5, 6, -1, 4096) catch return -1003;
        defer bus.deinit();
        const dev = bus.addDevice(15, 1_000_000, 0) catch return -1004;
        defer dev.deinit();
        const payload = [_]u8{ 0xAA, 0x55, 0x01, 0x02, 0x03, 0x04, 0xDE, 0xAD, 0xBE, 0xEF, 0x11, 0x22, 0x33, 0x44, 0x55, 0x66 };
        if (dev.tx(&payload)) |_| {
            wk.wasi.print("      [wasm-guest] SPI3 tx 16B ok\n");
        } else |err| switch (err) {
            error.Unsupported => {
                if (!in_qemu) return -1006;
                wk.wasi.print("      [wasm-guest] SPI3 tx skipped (unemulated in QEMU)\n");
            },
            else => return -1005,
        }
    }

    return 0;
}

/// Renders an acceptance UI onto the 240x240 ST7789 SPI display.
export fn draw_st7789_demo(
    sclk: i32,
    mosi: i32,
    cs: i32,
    dc: i32,
    res: i32,
    bl: i32,
) i32 {
    const C = wk.st7789.Color;
    const disp = wk.st7789.Display.init(.{
        .spi_host = 2,
        .sclk_pin = sclk,
        .mosi_pin = mosi,
        .cs_pin = cs,
        .dc_pin = dc,
        .res_pin = res,
        .bl_pin = bl,
        .clock_hz = 10_000_000,
    }) catch |err| switch (err) {
        error.Unsupported => {
            wk.wasi.print("      [wasm-guest] ST7789 demo skipped (SPI unemulated in QEMU)\n");
            return 0;
        },
        else => return -1101,
    };
    defer disp.deinit();

    disp.fillScreen(C.navy) catch return -1102;
    disp.fillRect(0, 0, 240, 44, C.panel) catch return -1103;
    disp.fillRect(0, 44, 240, 3, C.cyan) catch return -1103;
    disp.drawText(16, 12, "WASMZ ESP32-S3", C.cyan, C.panel, 2) catch return -1104;

    disp.fillRect(14, 62, 212, 114, C.panel) catch return -1105;
    disp.drawText(26, 76, "ZIG WASM GUEST", C.white, C.panel, 2) catch return -1106;
    disp.drawText(26, 106, "ST7789 SPI OK!", C.mint, C.panel, 2) catch return -1106;

    const heap_kb = @divTrunc(wk.sys.heapFree(), 1024);
    const psram_kb = @divTrunc(wk.sys.psramFree(), 1024);
    var stat_buf: [32]u8 = undefined;
    const line1 = fmtStat(&stat_buf, "RAM:", heap_kb, "K");
    disp.drawText(26, 136, line1, C.yellow, C.panel, 2) catch return -1106;
    const line2 = fmtStat(&stat_buf, "PSRAM:", psram_kb, "K");
    disp.drawText(26, 156, line2, C.slate, C.panel, 2) catch return -1106;

    // Color calibration bar at bottom
    const bars = [_]u16{ C.red, C.orange, C.yellow, C.green, C.cyan, C.blue, C.magenta, C.white };
    const bw: u16 = 240 / bars.len;
    for (bars, 0..) |col, idx| {
        disp.fillRect(@intCast(idx * bw), 194, bw, 32, col) catch return -1107;
    }

    wk.wasi.print("      [wasm-guest] ST7789 240x240 demo rendered!\n");
    return 0;
}

fn fmtStat(buf: []u8, prefix: []const u8, val: i32, suffix: []const u8) []const u8 {
    var pos: usize = 0;
    for (prefix) |c| {
        if (pos < buf.len) {
            buf[pos] = c;
            pos += 1;
        }
    }
    var digits: [12]u8 = undefined;
    var dlen: usize = 0;
    var v: u32 = if (val < 0) 0 else @intCast(val);
    if (v == 0) {
        digits[0] = '0';
        dlen = 1;
    } else {
        while (v > 0 and dlen < digits.len) : (v /= 10) {
            digits[dlen] = '0' + @as(u8, @intCast(v % 10));
            dlen += 1;
        }
    }
    while (dlen > 0 and pos < buf.len) {
        dlen -= 1;
        buf[pos] = digits[dlen];
        pos += 1;
    }
    for (suffix) |c| {
        if (pos < buf.len) {
            buf[pos] = c;
            pos += 1;
        }
    }
    return buf[0..pos];
}

/// Intentionally leaks Phase 1 + Phase 2 handles and traps to test host auto-cleanup.
export fn leak_and_trap() void {
    _ = wk.pwm.open(TEST_PWM_PIN, 1000, 8);
    _ = wk.rgb.open(RGB_PIN, 1);
    _ = wk.nvs.Store.init("wasmz_test", true) catch unreachable;
    _ = wk.i2c.Bus.init(0, 8, 9, 7) catch unreachable;
    _ = wk.spi.Bus.init(3, 5, 6, -1, 4096) catch unreachable;
    _ = wk.uart.Port.init(1, 18, 7, 115200) catch unreachable;
    @trap();
}
