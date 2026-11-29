const wk = @import("wasmkit.zig");

pub const WIDTH: u16 = 240;
pub const HEIGHT: u16 = 240;

pub fn rgb565(r: u8, g: u8, b: u8) u16 {
    return (@as(u16, r >> 3) << 11) | (@as(u16, g >> 2) << 5) | @as(u16, b >> 3);
}

pub const Color = struct {
    pub const black: u16 = 0x0000;
    pub const white: u16 = 0xFFFF;
    pub const red: u16 = 0xF800;
    pub const green: u16 = 0x07E0;
    pub const blue: u16 = 0x001F;
    pub const cyan: u16 = 0x07FF;
    pub const yellow: u16 = 0xFFE0;
    pub const magenta: u16 = 0xF81F;
    pub const navy: u16 = rgb565(12, 24, 48);
    pub const panel: u16 = rgb565(22, 36, 66);
    pub const orange: u16 = rgb565(255, 140, 0);
    pub const mint: u16 = rgb565(64, 235, 175);
    pub const slate: u16 = rgb565(145, 165, 195);
};

pub const Config = struct {
    spi_host: i32 = 2,
    sclk_pin: i32,
    mosi_pin: i32,
    cs_pin: i32,
    dc_pin: i32,
    res_pin: i32 = -1,
    bl_pin: i32 = -1,
    clock_hz: i32 = 20_000_000,
};

pub const Display = struct {
    bus: wk.spi.Bus,
    dev: wk.spi.Device,
    dc_pin: i32,
    res_pin: i32,
    bl_pin: i32,

    /// Initializes the ST7789 240x240 IPS TFT over `esp_spi` + `esp_gpio`.
    pub fn init(cfg: Config) wk.Error!Display {
        try wk.gpio.configure(cfg.dc_pin, .output, .none);
        if (cfg.res_pin >= 0) try wk.gpio.configure(cfg.res_pin, .output, .none);
        if (cfg.bl_pin >= 0) {
            try wk.gpio.configure(cfg.bl_pin, .output, .none);
            // Keep backlight off during panel reset/init to avoid power-on flicker.
            try wk.gpio.setLevel(cfg.bl_pin, false);
        }

        // Mode 3 when CS is tied low/unconnected, Mode 0 when hardware CS is wired.
        const mode: u2 = if (cfg.cs_pin >= 0) 0 else 3;
        const bus = try wk.spi.Bus.init(cfg.spi_host, cfg.sclk_pin, cfg.mosi_pin, -1, 4096);
        errdefer bus.deinit();

        const dev = try bus.addDevice(cfg.cs_pin, cfg.clock_hz, mode);
        errdefer dev.deinit();

        var self = Display{
            .bus = bus,
            .dev = dev,
            .dc_pin = cfg.dc_pin,
            .res_pin = cfg.res_pin,
            .bl_pin = cfg.bl_pin,
        };

        try self.resetAndInit();
        if (self.bl_pin >= 0) try wk.gpio.setLevel(self.bl_pin, true);
        return self;
    }

    pub fn deinit(self: Display) void {
        self.dev.deinit();
        self.bus.deinit();
    }

    pub fn setBacklight(self: Display, on: bool) wk.Error!void {
        if (self.bl_pin >= 0) try wk.gpio.setLevel(self.bl_pin, on);
    }

    fn writeCmd(self: Display, cmd: u8) wk.Error!void {
        try wk.gpio.setLevel(self.dc_pin, false);
        const buf = [1]u8{cmd};
        try self.dev.tx(&buf);
    }

    fn writeData(self: Display, data: []const u8) wk.Error!void {
        if (data.len == 0) return;
        try wk.gpio.setLevel(self.dc_pin, true);
        try self.dev.tx(data);
    }

    fn resetAndInit(self: *Display) wk.Error!void {
        if (self.res_pin >= 0) {
            try wk.gpio.setLevel(self.res_pin, true);
            wk.sys.sleepMs(10);
            try wk.gpio.setLevel(self.res_pin, false);
            wk.sys.sleepMs(20);
            try wk.gpio.setLevel(self.res_pin, true);
            wk.sys.sleepMs(120);
        }

        try self.writeCmd(0x01); // SWRESET
        wk.sys.sleepMs(150);

        try self.writeCmd(0x11); // SLPOUT
        wk.sys.sleepMs(120);

        try self.writeCmd(0x3A); // COLMOD
        try self.writeData(&.{0x55}); // 16-bit RGB565

        try self.writeCmd(0x36); // MADCTL
        try self.writeData(&.{0x00}); // RGB portrait (0..239, 0..239)

        try self.writeCmd(0x21); // INVON (required for 1.54" IPS ST7789)
        try self.writeCmd(0x13); // NORON
        wk.sys.sleepMs(10);

        try self.setWindow(0, 0, WIDTH - 1, HEIGHT - 1);
        try self.writeCmd(0x29); // DISPON
        wk.sys.sleepMs(50);
    }

    pub fn setWindow(self: Display, x0: u16, y0: u16, x1: u16, y1: u16) wk.Error!void {
        try self.writeCmd(0x2A); // CASET
        try self.writeData(&.{
            @truncate(x0 >> 8),
            @truncate(x0),
            @truncate(x1 >> 8),
            @truncate(x1),
        });

        try self.writeCmd(0x2B); // RASET
        try self.writeData(&.{
            @truncate(y0 >> 8),
            @truncate(y0),
            @truncate(y1 >> 8),
            @truncate(y1),
        });

        try self.writeCmd(0x2C); // RAMWR
    }

    pub fn fillRect(self: Display, x: u16, y: u16, w: u16, h: u16, color: u16) wk.Error!void {
        if (w == 0 or h == 0 or x >= WIDTH or y >= HEIGHT) return;
        const cw = @min(w, WIDTH - x);
        const ch = @min(h, HEIGHT - y);

        try self.setWindow(x, y, x + cw - 1, y + ch - 1);
        try wk.gpio.setLevel(self.dc_pin, true);

        var chunk: [2048]u8 = undefined; // 1024 RGB565 pixels per SPI DMA transfer
        const hi: u8 = @truncate(color >> 8);
        const lo: u8 = @truncate(color);
        var i: usize = 0;
        while (i < chunk.len) : (i += 2) {
            chunk[i] = hi;
            chunk[i + 1] = lo;
        }

        var remaining: usize = @as(usize, cw) * @as(usize, ch);
        while (remaining > 0) {
            const pixels = @min(remaining, chunk.len / 2);
            try self.dev.tx(chunk[0 .. pixels * 2]);
            remaining -= pixels;
        }
    }

    pub fn fillScreen(self: Display, color: u16) wk.Error!void {
        try self.fillRect(0, 0, WIDTH, HEIGHT, color);
    }

    pub fn drawChar(self: Display, x: u16, y: u16, ch: u8, fg: u16, bg: u16, scale: u8) wk.Error!void {
        const s: u16 = if (scale == 0) 1 else scale;
        const cols = glyphCols(ch);
        const fg_hi: u8 = @truncate(fg >> 8);
        const fg_lo: u8 = @truncate(fg);
        const bg_hi: u8 = @truncate(bg >> 8);
        const bg_lo: u8 = @truncate(bg);

        // Max supported scale into stack buffer is 4 => (5*4)*(7*4)*2 = 1120 bytes.
        const eff_s: u16 = @min(s, 4);
        const gw: u16 = 5 * eff_s;
        const gh: u16 = 7 * eff_s;
        if (x + gw > WIDTH or y + gh > HEIGHT) return;

        var buf: [1120]u8 = undefined;
        var row: u16 = 0;
        while (row < 7) : (row += 1) {
            var sy: u16 = 0;
            while (sy < eff_s) : (sy += 1) {
                var col: u16 = 0;
                while (col < 5) : (col += 1) {
                    const bit = (cols[col] >> @as(u3, @intCast(row))) & 1;
                    const hi = if (bit == 1) fg_hi else bg_hi;
                    const lo = if (bit == 1) fg_lo else bg_lo;
                    var sx: u16 = 0;
                    while (sx < eff_s) : (sx += 1) {
                        const py = row * eff_s + sy;
                        const px = col * eff_s + sx;
                        const idx = (py * gw + px) * 2;
                        buf[idx] = hi;
                        buf[idx + 1] = lo;
                    }
                }
            }
        }

        try self.setWindow(x, y, x + gw - 1, y + gh - 1);
        try self.writeData(buf[0 .. @as(usize, gw) * @as(usize, gh) * 2]);
    }

    pub fn drawText(self: Display, x: u16, y: u16, text: []const u8, fg: u16, bg: u16, scale: u8) wk.Error!void {
        const eff_s: u16 = @min(@max(scale, 1), 4);
        const advance: u16 = 6 * eff_s;
        var cx = x;
        for (text) |c| {
            if (cx + 5 * eff_s > WIDTH) break;
            try self.drawChar(cx, y, c, fg, bg, @intCast(eff_s));
            cx += advance;
        }
    }
};

fn glyphCols(raw: u8) [5]u8 {
    // Uppercase fold lowercase ASCII letters so status labels always render cleanly.
    const c: u8 = if (raw >= 'a' and raw <= 'z') raw - ('a' - 'A') else raw;
    return switch (c) {
        ' ' => .{ 0x00, 0x00, 0x00, 0x00, 0x00 },
        '!' => .{ 0x00, 0x00, 0x5F, 0x00, 0x00 },
        '%' => .{ 0x23, 0x13, 0x08, 0x64, 0x62 },
        '(' => .{ 0x00, 0x1C, 0x22, 0x41, 0x00 },
        ')' => .{ 0x00, 0x41, 0x22, 0x1C, 0x00 },
        '+' => .{ 0x08, 0x08, 0x3E, 0x08, 0x08 },
        ',' => .{ 0x00, 0x50, 0x30, 0x00, 0x00 },
        '-' => .{ 0x08, 0x08, 0x08, 0x08, 0x08 },
        '.' => .{ 0x00, 0x60, 0x60, 0x00, 0x00 },
        '/' => .{ 0x20, 0x10, 0x08, 0x04, 0x02 },
        '0' => .{ 0x3E, 0x51, 0x49, 0x45, 0x3E },
        '1' => .{ 0x00, 0x42, 0x7F, 0x40, 0x00 },
        '2' => .{ 0x42, 0x61, 0x51, 0x49, 0x46 },
        '3' => .{ 0x21, 0x41, 0x45, 0x4B, 0x31 },
        '4' => .{ 0x18, 0x14, 0x12, 0x7F, 0x10 },
        '5' => .{ 0x27, 0x45, 0x45, 0x45, 0x39 },
        '6' => .{ 0x3C, 0x4A, 0x49, 0x49, 0x30 },
        '7' => .{ 0x01, 0x71, 0x09, 0x05, 0x03 },
        '8' => .{ 0x36, 0x49, 0x49, 0x49, 0x36 },
        '9' => .{ 0x06, 0x49, 0x49, 0x29, 0x1E },
        ':' => .{ 0x00, 0x36, 0x36, 0x00, 0x00 },
        '=' => .{ 0x14, 0x14, 0x14, 0x14, 0x14 },
        '_' => .{ 0x40, 0x40, 0x40, 0x40, 0x40 },
        'A' => .{ 0x7E, 0x11, 0x11, 0x11, 0x7E },
        'B' => .{ 0x7F, 0x49, 0x49, 0x49, 0x36 },
        'C' => .{ 0x3E, 0x41, 0x41, 0x41, 0x22 },
        'D' => .{ 0x7F, 0x41, 0x41, 0x22, 0x1C },
        'E' => .{ 0x7F, 0x49, 0x49, 0x49, 0x41 },
        'F' => .{ 0x7F, 0x09, 0x09, 0x09, 0x01 },
        'G' => .{ 0x3E, 0x41, 0x49, 0x49, 0x7A },
        'H' => .{ 0x7F, 0x08, 0x08, 0x08, 0x7F },
        'I' => .{ 0x00, 0x41, 0x7F, 0x41, 0x00 },
        'J' => .{ 0x20, 0x40, 0x41, 0x3F, 0x01 },
        'K' => .{ 0x7F, 0x08, 0x14, 0x22, 0x41 },
        'L' => .{ 0x7F, 0x40, 0x40, 0x40, 0x40 },
        'M' => .{ 0x7F, 0x02, 0x0C, 0x02, 0x7F },
        'N' => .{ 0x7F, 0x04, 0x08, 0x10, 0x7F },
        'O' => .{ 0x3E, 0x41, 0x41, 0x41, 0x3E },
        'P' => .{ 0x7F, 0x09, 0x09, 0x09, 0x06 },
        'Q' => .{ 0x3E, 0x41, 0x51, 0x21, 0x5E },
        'R' => .{ 0x7F, 0x09, 0x19, 0x29, 0x46 },
        'S' => .{ 0x46, 0x49, 0x49, 0x49, 0x31 },
        'T' => .{ 0x01, 0x01, 0x7F, 0x01, 0x01 },
        'U' => .{ 0x3F, 0x40, 0x40, 0x40, 0x3F },
        'V' => .{ 0x1F, 0x20, 0x40, 0x20, 0x1F },
        'W' => .{ 0x3F, 0x40, 0x38, 0x40, 0x3F },
        'X' => .{ 0x63, 0x14, 0x08, 0x14, 0x63 },
        'Y' => .{ 0x07, 0x08, 0x70, 0x08, 0x07 },
        'Z' => .{ 0x61, 0x51, 0x49, 0x45, 0x43 },
        else => .{ 0x55, 0x2A, 0x55, 0x2A, 0x55 },
    };
}
