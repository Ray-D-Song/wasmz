/* Negative tests for the component ABI and callback lifetime. */
#include <wasmz.h>
#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static void failed(wasmz_error_t *err,const char *detail) {
    assert(err && strstr(wasmz_error_message(err),detail));
    wasmz_error_delete(err);
}
static int nested(void *ctx, const wasmz_value_t *v) {
    assert(v->kind == WASMZ_NUMBER);
    wasmz_bytes_t name={(const uint8_t *)"count",5};
    failed(wasmz_component_call(ctx,(wasmz_bytes_t){0},name,NULL,0,NULL,NULL),"CannotEnter");
    return -1;
}
static wasmz_component_t *load(wasmz_engine_t *engine,const char *path) {
    static uint8_t bytes[256*1024];
    FILE *file=fopen(path,"rb");
    assert(file);
    size_t n=fread(bytes,1,sizeof bytes,file);
    fclose(file);
    wasmz_component_t *c=NULL;
    assert(!wasmz_component_new(engine,bytes,n,&c));
    return c;
}
/* No imports. Initialization of the second inner module must fail after
 * the provider has acquired its state. The engine must release it once. */
static int verify(void *ctx, wasmz_bytes_t iface, wasmz_bytes_t member,
                  wasmz_bytes_t type, uint32_t *id) { abort(); }
static void *acquire(void *ctx) { (*(int *)ctx)++; return ctx; }
static void release(void *ctx) { (*(int *)ctx)++; }
static int dispatch(void *ctx, uint32_t id, const wasmz_value_t *args,
                    size_t n, wasmz_result_sink_t sink, void *user) { abort(); }
static int drop(void *ctx, wasmz_bytes_t type, uint32_t rep, bool borrow) { abort(); }

static void failed_initialization(void) {
    int calls = 0;
    wasmz_provider_t provider = {
        WASMZ_PROVIDER_ABI, sizeof provider, &calls,
        verify, acquire, release, dispatch, drop
    };
    wasmz_engine_t *engine = wasmz_engine_new_with_limit(1024);
    wasmz_component_t *component = load(engine, "tests/wasi/preview2/composed.wasm");
    wasmz_component_instance_t *instance = NULL;
    failed(wasmz_component_instantiate_with(component, &provider, &instance), "MemoryLimitExceeded");
    assert(calls == 2 && !instance);
    wasmz_component_delete(component);
    wasmz_engine_delete(engine);
}

int main(void) {
    failed_initialization();
    wasmz_engine_t *engine=wasmz_engine_new();
    wasmz_component_t *c=load(engine,"tests/wasi/preview2/composed.wasm");
    wasmz_component_instance_t *inst=NULL;
    wasmz_provider_t bad={.abi_version=999,.struct_size=sizeof bad};
    failed(wasmz_component_instantiate_with(c,&bad,&inst),"ABI");
    bad.abi_version=WASMZ_PROVIDER_ABI;
    bad.struct_size=8;
    failed(wasmz_component_instantiate_with(c,&bad,&inst),"ABI");
    bad.struct_size=sizeof bad;
    failed(wasmz_component_instantiate_with(c,&bad,&inst),"incomplete");
    assert(!inst);
    assert(!wasmz_component_instantiate_with(c,NULL,&inst));
    wasmz_bytes_t name={(const uint8_t *)"count",5};
    failed(wasmz_component_call(inst,(wasmz_bytes_t){0},name,NULL,0,nested,inst),"CallbackFailed");
    assert(!wasmz_component_call(inst,(wasmz_bytes_t){0},name,NULL,0,NULL,NULL));
    uint8_t code;
    failed(wasmz_component_run_command(inst,&code),"CannotEnter");
    wasmz_component_instance_delete(inst);
    wasmz_component_delete(c);
    c=load(engine,"tests/wasi/preview2/command.wasm");
    failed(wasmz_component_instantiate_with(c,NULL,&inst),"wasi:");
    assert(!inst);
    wasmz_component_delete(c);
    wasmz_engine_delete(engine);
}
