/* Included by main.c to share the CHECK and check_ok helpers. */
struct capture {
    uint8_t bytes[128];
    size_t len;
    int status, finished, read;
};

static int capture_write(void *ctx, const uint8_t *data, size_t n)
{
    struct capture *c = ctx;
    if (n > sizeof c->bytes - c->len) return -1;
    memcpy(c->bytes + c->len, data, n);
    c->len += n;
    return 0;
}

static ptrdiff_t capture_read(void *ctx, uint8_t *buf, size_t n)
{
    struct capture *c = ctx;
    if (c->read) return 0;
    if (n < 3) return -1;
    memcpy(buf, "abc", 3);
    c->read = 1;
    return 3;
}

static int capture_head(void *ctx, uint16_t status, const wasmz_wasi2_field_t *fields, size_t n)
{
    struct capture *c = ctx;
    c->status = status;
    CHECK(n == 1 && fields[0].value_len == 2 && !memcmp(fields[0].value, "/x", 2), "proxy headers");
    return 0;
}

static int capture_finish(void *ctx, const wasmz_wasi2_field_t *fields, size_t n)
{
    (void)fields;
    struct capture *c = ctx;
    c->finished++;
    return n ? -1 : 0;
}

static void test_preview2(void)
{
    static const char *names[] = {"command", "adapted", "exit-code", "proxy"};
    static uint8_t data[256 * 1024];
    for (size_t i = 0; i < 4; ++i) {
        char path[128];
        snprintf(path, sizeof path, "tests/wasi/preview2/%s.wasm", names[i]);
        FILE *file = fopen(path, "rb");
        CHECK(file != NULL, "cannot open %s", path);
        if (!file) continue;
        size_t len = fread(data, 1, sizeof data, file);
        fclose(file);
        wasmz_engine_t *engine = wasmz_engine_new();
        wasmz_component_t *component = NULL;
        wasmz_component_instance_t *instance = NULL;
        wasmz_wasi2_host_t *host = wasmz_wasi2_host_new();
        struct capture c = {0};
        wasmz_wasi2_stdio_t streams = { &c, NULL, capture_write, NULL };
        const char *args[] = {names[i], "abc"};
        check_ok(wasmz_wasi2_set_args(host, args, 2), "args");
        check_ok(wasmz_wasi2_set_stdio(host, &streams), "stdio");
        check_ok(wasmz_component_new(engine, data, len, &component), "component");
        memset(data, 0, len);
        check_ok(wasmz_component_instantiate(component, host, &instance), "instantiate");
        wasmz_engine_delete(engine);
        wasmz_component_delete(component);
        wasmz_wasi2_host_delete(host);
        if (i == 3) {
            wasmz_wasi2_http_t x = {&c, "POST", "/x", "localhost", 0, NULL, 0,
                                    capture_read, capture_head, capture_write, capture_finish};
            for (int j = 0; j < 2; ++j) {
                memset(&c, 0, sizeof c);
                check_ok(wasmz_component_handle_http(instance, &x), "handle");
                CHECK(c.status == 201 && c.finished == 1, "proxy status");
                CHECK(c.len == 8 && !memcmp(c.bytes, "echo:abc", 8), "proxy response");
            }
        } else {
            uint8_t code = 99;
            check_ok(wasmz_component_run_command(instance, &code), "run");
            CHECK(code == (i == 2 ? 7 : 0), "component exit %d", code);
            if (i < 2) CHECK(c.len == 11 && !memcmp(c.bytes, "hello: abc\n", 11), "command output");
        }
        wasmz_component_instance_delete(instance);
    }
}
