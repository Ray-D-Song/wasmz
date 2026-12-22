/* Link with wasmz-engine only. Pass composed.wasm as argv[1]. */
#include <wasmz_engine.h>
#include <assert.h>
#include <stdio.h>
#include <string.h>

#define STR(s) ((wasmz_bytes_t){(const uint8_t *)(s), sizeof(s)-1})
static int capture(void *ctx, const wasmz_value_t *result) {
    if (result->kind == WASMZ_NUMBER) *(uint64_t *)ctx = result->number;
    else if (result->kind != WASMZ_BYTES || result->bytes.len != 5 ||
             memcmp(result->bytes.ptr, "hello", 5)) return -1;
    return 0;
}

int main(int argc, char **argv) {
    /* (module (func (export "add") (param i32 i32) (result i32)
                    local.get 0 local.get 1 i32.add)) */
    const uint8_t bytes[] = {
        0,97,115,109,1,0,0,0,1,7,1,96,2,127,127,1,127,3,2,1,0,
        7,7,1,3,97,100,100,0,0,10,9,1,7,0,32,0,32,1,106,11
    };
    wasmz_engine_t *engine = wasmz_engine_new();
    wasmz_store_t *store = wasmz_store_new(engine);
    wasmz_module_t *module = NULL;
    wasmz_instance_t *instance = NULL;
    if (wasmz_module_new(engine,bytes,sizeof bytes,&module) ||
        wasmz_instance_new(store,module,&instance)) return 1;
    wasmz_val_t input[] = {wasmz_val_i32(20), wasmz_val_i32(22)};
    wasmz_val_t output = wasmz_val_i32(0);
    if (wasmz_instance_call(instance,"add",input,2,&output,1) || output.of.i32 != 42) return 2;
    wasmz_instance_delete(instance);
    wasmz_module_delete(module);
    wasmz_store_delete(store);

    if (argc == 2) {
        FILE *file=fopen(argv[1],"rb");
        if (!file) return 3;
        uint8_t buffer[4096];
        size_t len=fread(buffer,1,sizeof buffer,file);
        fclose(file);
        wasmz_component_t *component = NULL;
        wasmz_component_instance_t *guest = NULL;
        if (wasmz_component_new(engine,buffer,len,&component) ||
            wasmz_component_instantiate_with(component,NULL,&guest)) return 4;
        wasmz_component_delete(component);
        wasmz_value_t text = {.kind=WASMZ_BYTES,.bytes=STR("hello")};
        uint64_t count=0;
        if (wasmz_component_call(guest,STR(""),STR("copy"),&text,1,capture,NULL) ||
            wasmz_component_call(guest,STR(""),STR("count"),NULL,0,capture,&count) ||
            count != 2) return 5;
        wasmz_error_t *trap=wasmz_component_call(guest,STR(""),STR("fail"),NULL,0,NULL,NULL);
        if (!trap) return 6;
        wasmz_error_delete(trap);
        wasmz_component_instance_delete(guest);
    }
    wasmz_engine_delete(engine);
    puts("engine ok");
    return 0;
}
