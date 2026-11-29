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

    return 0;
}

/// Intentionally leaks PWM + RGB handles and traps to test host auto-cleanup.
export fn leak_and_trap() void {
    _ = wk.pwm.open(TEST_PWM_PIN, 1000, 8);
    _ = wk.rgb.open(RGB_PIN, 1);
    @trap();
}
