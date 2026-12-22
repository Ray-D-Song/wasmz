/* Compile with the 0.2.0 header to check both the old and new libraries. */
#include <wasmz.h>
#include <assert.h>
#include <stdio.h>
int main(void) {
    /* args_sizes_get(0, 4) then proc_exit(42) */
    static const uint8_t bytes[] = {
        0,97,115,109,1,0,0,0,1,14,3,96,2,127,127,1,127,96,1,127,0,96,0,0,2,76,2,
        22,'w','a','s','i','_','s','n','a','p','s','h','o','t','_','p','r','e','v','i','e','w','1',
        14,'a','r','g','s','_','s','i','z','e','s','_','g','e','t',0,0,
        22,'w','a','s','i','_','s','n','a','p','s','h','o','t','_','p','r','e','v','i','e','w','1',
        9,'p','r','o','c','_','e','x','i','t',0,1,3,2,1,2,5,3,1,0,1,7,19,2,6,
        'm','e','m','o','r','y',2,0,6,'_','s','t','a','r','t',0,2,10,15,1,13,0,
        65,0,65,4,16,0,26,65,42,16,1,11
    };
    wasmz_engine_t *engine=wasmz_engine_new();
    wasmz_module_t *module=NULL;
    assert(!wasmz_module_new(engine,bytes,sizeof bytes,&module));
    wasmz_store_t *store=wasmz_store_new(engine);
    wasmz_linker_t *linker=wasmz_linker_new();
    wasmz_wasi_host_t *host=wasmz_wasi_host_new();
    const char *args[]={"test","abc"};
    wasmz_wasi_host_set_return_on_exit(host,1);
    assert(!wasmz_wasi_host_set_args(host,args,2));
    assert(!wasmz_linker_add_wasi(linker,host));
    wasmz_instance_t *instance=NULL;
    assert(!wasmz_instance_new_with_linker(store,module,linker,&instance));
    wasmz_error_t *e=wasmz_instance_call_start(instance);
    uint32_t exit_code=0;
    assert(e && wasmz_wasi_host_exit_code(host,&exit_code) && exit_code==42);
    assert(wasmz_instance_memory(instance)[0]==2);
    wasmz_error_delete(e);
    wasmz_instance_delete(instance);
    wasmz_linker_delete(linker);
    wasmz_wasi_host_delete(host);
    wasmz_store_delete(store);
    wasmz_module_delete(module);
    wasmz_engine_delete(engine);
    puts("preview1 ok");
}
