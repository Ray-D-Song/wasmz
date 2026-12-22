/* Negative tests for the component ABI and callback lifetime. */
#include <wasmz.h>
#include <assert.h>
#include <stdio.h>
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
int main(void) {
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
