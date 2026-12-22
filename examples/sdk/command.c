/* Link with wasmz-wasi and wasmz-engine. Pass a command component. */
#include <wasmz.h>
#include <stdio.h>
#include <stdlib.h>
static int output(void *ctx, const uint8_t *p, size_t n) {
    return fwrite(p,1,n,(FILE *)ctx)==n ? 0 : -1;
}
static int check(wasmz_error_t *err) {
    if (!err) return 0;
    fprintf(stderr,"%s\n",wasmz_error_message(err));
    wasmz_error_delete(err);
    return 1;
}
int main(int argc, char **argv) {
    if (argc != 2) return 2;
    FILE *file=fopen(argv[1],"rb");
    if (!file) return 2;
    static uint8_t bytes[1024*1024];
    size_t len=fread(bytes,1,sizeof bytes,file);
    fclose(file);
    wasmz_engine_t *engine=wasmz_engine_new();
    wasmz_component_t *component=NULL;
    wasmz_component_instance_t *inst=NULL;
    wasmz_wasi2_host_t *host=wasmz_wasi2_host_new();
    wasmz_wasi2_stdio_t io={stdout,NULL,output,NULL};
    const char *args[]={"command","sdk"};
    uint8_t status=1;
    if (engine && host && !check(wasmz_component_new(engine,bytes,len,&component)) &&
        !check(wasmz_wasi2_set_stdio(host,&io)) &&
        !check(wasmz_wasi2_set_args(host,args,2)) &&
        !check(wasmz_component_instantiate(component,host,&inst)))
        check(wasmz_component_run_command(inst,&status));
    wasmz_component_instance_delete(inst);
    wasmz_wasi2_host_delete(host);
    wasmz_component_delete(component);
    wasmz_engine_delete(engine);
    return status;
}
