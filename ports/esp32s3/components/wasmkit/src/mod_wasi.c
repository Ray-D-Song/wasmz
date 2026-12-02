#include <stdio.h>
#include <string.h>
#include "esp_random.h"
#include "esp_timer.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"
#include "wasmkit_priv.h"

#define WASI_ESUCCESS 0
#define WASI_EBADF    8
#define WASI_EFAULT   21
#define WASI_EINVAL   28

static int host_fd_write(void *host_data, void *vm_ctx, const wasmz_val_t *params,
                         size_t param_count, wasmz_val_t *results, size_t result_count)
{
    (void)host_data;
    if (param_count != 4 || result_count != 1) {
        WASMKIT_RET_I32(WASI_EINVAL);
    }

    int32_t fd = params[0].of.i32;
    uint32_t iovs_ptr = (uint32_t)params[1].of.i32;
    uint32_t iovs_len = (uint32_t)params[2].of.i32;
    uint32_t nwritten_ptr = (uint32_t)params[3].of.i32;

    if (fd != 1 && fd != 2) {
        WASMKIT_RET_I32(WASI_EBADF);
    }
    if (iovs_len > 1024) {
        WASMKIT_RET_I32(WASI_EINVAL);
    }

    FILE *out = (fd == 2) ? stderr : stdout;
    uint32_t total = 0;
    uint8_t chunk[256];

    for (uint32_t i = 0; i < iovs_len; i++) {
        uint32_t iov[2] = { 0, 0 };
        if (wasmz_context_read_memory(vm_ctx, iovs_ptr + i * 8U, sizeof(iov), (uint8_t *)iov) != 0) {
            WASMKIT_RET_I32(WASI_EFAULT);
        }
        uint32_t buf_ptr = iov[0];
        uint32_t buf_len = iov[1];
        uint32_t off = 0;
        while (off < buf_len) {
            uint32_t n = buf_len - off;
            if (n > sizeof(chunk)) {
                n = sizeof(chunk);
            }
            if (wasmz_context_read_memory(vm_ctx, buf_ptr + off, n, chunk) != 0) {
                WASMKIT_RET_I32(WASI_EFAULT);
            }
            fwrite(chunk, 1, n, out);
            wasmkit_net_log_append((const char *)chunk, n);
            off += n;
            total += n;
        }
    }
    fflush(out);

    if (wasmkit_write_u32(vm_ctx, nwritten_ptr, total) != 0) {
        WASMKIT_RET_I32(WASI_EFAULT);
    }
    WASMKIT_RET_I32(WASI_ESUCCESS);
}

static int host_clock_time_get(void *host_data, void *vm_ctx, const wasmz_val_t *params,
                               size_t param_count, wasmz_val_t *results, size_t result_count)
{
    (void)host_data;
    (void)params;
    if (param_count != 3 || result_count != 1) {
        WASMKIT_RET_I32(WASI_EINVAL);
    }
    uint32_t out_ptr = (uint32_t)params[2].of.i32;
    uint64_t ns = (uint64_t)esp_timer_get_time() * 1000ULL;
    if (wasmkit_write_u64(vm_ctx, out_ptr, ns) != 0) {
        WASMKIT_RET_I32(WASI_EFAULT);
    }
    WASMKIT_RET_I32(WASI_ESUCCESS);
}

static int host_random_get(void *host_data, void *vm_ctx, const wasmz_val_t *params,
                           size_t param_count, wasmz_val_t *results, size_t result_count)
{
    (void)host_data;
    if (param_count != 2 || result_count != 1) {
        WASMKIT_RET_I32(WASI_EINVAL);
    }
    uint32_t buf_ptr = (uint32_t)params[0].of.i32;
    uint32_t buf_len = (uint32_t)params[1].of.i32;
    uint8_t tmp[256];
    uint32_t off = 0;

    while (off < buf_len) {
        uint32_t n = buf_len - off;
        if (n > sizeof(tmp)) {
            n = sizeof(tmp);
        }
        esp_fill_random(tmp, n);
        if (wasmz_context_write_memory(vm_ctx, buf_ptr + off, tmp, n) != 0) {
            WASMKIT_RET_I32(WASI_EFAULT);
        }
        off += n;
    }
    WASMKIT_RET_I32(WASI_ESUCCESS);
}

static int host_proc_exit(void *host_data, void *vm_ctx, const wasmz_val_t *params,
                          size_t param_count, wasmz_val_t *results, size_t result_count)
{
    (void)results;
    (void)result_count;
    wasmkit_ctx_t *ctx = (wasmkit_ctx_t *)host_data;
    if (ctx && param_count >= 1) {
        ctx->exited = true;
        ctx->exit_code = params[0].of.i32;
    }
    wasmz_context_trap(vm_ctx, "proc_exit");
    return 1;
}

static int host_sizes_zero(void *host_data, void *vm_ctx, const wasmz_val_t *params,
                           size_t param_count, wasmz_val_t *results, size_t result_count)
{
    (void)host_data;
    if (param_count != 2 || result_count != 1) {
        WASMKIT_RET_I32(WASI_EINVAL);
    }
    if (wasmkit_write_u32(vm_ctx, (uint32_t)params[0].of.i32, 0) != 0 ||
        wasmkit_write_u32(vm_ctx, (uint32_t)params[1].of.i32, 0) != 0) {
        WASMKIT_RET_I32(WASI_EFAULT);
    }
    WASMKIT_RET_I32(WASI_ESUCCESS);
}

static int host_noop_success(void *host_data, void *vm_ctx, const wasmz_val_t *params,
                             size_t param_count, wasmz_val_t *results, size_t result_count)
{
    (void)host_data;
    (void)vm_ctx;
    (void)params;
    (void)param_count;
    if (result_count >= 1) {
        WASMKIT_RET_I32(WASI_ESUCCESS);
    }
    return 0;
}

static int host_sched_yield(void *host_data, void *vm_ctx, const wasmz_val_t *params,
                            size_t param_count, wasmz_val_t *results, size_t result_count)
{
    (void)host_data; (void)vm_ctx; (void)params; (void)param_count;
    taskYIELD();
    if (result_count >= 1) WASMKIT_RET_I32(WASI_ESUCCESS);
    return 0;
}

static int host_poll_oneoff(void *host_data, void *vm_ctx, const wasmz_val_t *params,
                            size_t param_count, wasmz_val_t *results, size_t result_count)
{
    (void)host_data;
    if (param_count != 4 || result_count != 1) WASMKIT_RET_I32(WASI_EINVAL);

    uint32_t in_ptr = (uint32_t)params[0].of.i32;
    uint32_t out_ptr = (uint32_t)params[1].of.i32;
    uint32_t nsubs = (uint32_t)params[2].of.i32;
    uint32_t nevents_ptr = (uint32_t)params[3].of.i32;

    if (nsubs == 0 || nsubs > 64) {
        wasmkit_write_u32(vm_ctx, nevents_ptr, 0);
        WASMKIT_RET_I32(nsubs == 0 ? WASI_ESUCCESS : WASI_EINVAL);
    }

    uint64_t min_wait_ns = UINT64_MAX;
    uint64_t now_ns = (uint64_t)esp_timer_get_time() * 1000ULL;

    for (uint32_t i = 0; i < nsubs; i++) {
        uint8_t sub[48] = {0};
        if (wasmz_context_read_memory(vm_ctx, in_ptr + i * 48U, sizeof(sub), sub) != 0) {
            WASMKIT_RET_I32(WASI_EFAULT);
        }
        uint8_t tag = sub[8];
        if (tag == 0) {
            uint64_t timeout_ns = 0;
            uint16_t flags = 0;
            memcpy(&timeout_ns, sub + 24, sizeof(timeout_ns));
            memcpy(&flags, sub + 40, sizeof(flags));
            uint64_t wait_ns = (flags & 1U) ? ((timeout_ns > now_ns) ? (timeout_ns - now_ns) : 0ULL) : timeout_ns;
            if (wait_ns < min_wait_ns) min_wait_ns = wait_ns;
        } else {
            min_wait_ns = 0;
        }

        uint8_t ev[32] = {0};
        memcpy(ev, sub, 8); /* userdata */
        ev[10] = tag;       /* type */
        if (wasmz_context_write_memory(vm_ctx, out_ptr + i * 32U, ev, sizeof(ev)) != 0) {
            WASMKIT_RET_I32(WASI_EFAULT);
        }
    }

    if (min_wait_ns > 0 && min_wait_ns < UINT64_MAX) {
        uint32_t ms = (uint32_t)(min_wait_ns / 1000000ULL);
        if (ms > 50U) ms = 50U;
        if (ms > 0) vTaskDelay(pdMS_TO_TICKS(ms));
    }

    if (wasmkit_write_u32(vm_ctx, nevents_ptr, nsubs) != 0) {
        WASMKIT_RET_I32(WASI_EFAULT);
    }
    WASMKIT_RET_I32(WASI_ESUCCESS);
}

static int host_fd_close(void *host_data, void *vm_ctx, const wasmz_val_t *params,
                         size_t param_count, wasmz_val_t *results, size_t result_count)
{
    (void)host_data; (void)vm_ctx;
    if (param_count != 1 || result_count != 1) WASMKIT_RET_I32(WASI_EINVAL);
    int32_t fd = params[0].of.i32;
    WASMKIT_RET_I32((fd >= 0 && fd <= 2) ? WASI_ESUCCESS : WASI_EBADF);
}

static int host_fd_fdstat_get(void *host_data, void *vm_ctx, const wasmz_val_t *params,
                              size_t param_count, wasmz_val_t *results, size_t result_count)
{
    (void)host_data;
    if (param_count != 2 || result_count != 1) WASMKIT_RET_I32(WASI_EINVAL);
    int32_t fd = params[0].of.i32;
    uint32_t stat_ptr = (uint32_t)params[1].of.i32;
    if (fd < 0 || fd > 2) WASMKIT_RET_I32(WASI_EBADF);
    uint8_t st[24] = {0};
    st[0] = 2; /* __WASI_FILETYPE_CHARACTER_DEVICE */
    if (wasmz_context_write_memory(vm_ctx, stat_ptr, st, sizeof(st)) != 0) {
        WASMKIT_RET_I32(WASI_EFAULT);
    }
    WASMKIT_RET_I32(WASI_ESUCCESS);
}

static int host_ret_ebadf(void *host_data, void *vm_ctx, const wasmz_val_t *params,
                          size_t param_count, wasmz_val_t *results, size_t result_count)
{
    (void)host_data; (void)vm_ctx; (void)params; (void)param_count;
    if (result_count >= 1) WASMKIT_RET_I32(WASI_EBADF);
    return 0;
}

wasmz_error_t *wasmkit_register_wasi(wasmz_linker_t *linker, wasmkit_ctx_t *ctx)
{
    static const char *MOD = "wasi_snapshot_preview1";
    static const wasmz_val_kind_t fd_write_p[4] = {
        WASMZ_VAL_I32, WASMZ_VAL_I32, WASMZ_VAL_I32, WASMZ_VAL_I32
    };
    static const wasmz_val_kind_t clock_p[3] = {
        WASMZ_VAL_I32, WASMZ_VAL_I64, WASMZ_VAL_I32
    };
    static const wasmz_val_kind_t two_i32[2] = { WASMZ_VAL_I32, WASMZ_VAL_I32 };
    static const wasmz_val_kind_t one_i32[1] = { WASMZ_VAL_I32 };

    wasmz_error_t *err = NULL;
    if ((err = wasmz_linker_define_func(linker, MOD, "fd_write",
                                        fd_write_p, 4, one_i32, 1,
                                        host_fd_write, ctx)) != NULL) return err;
    if ((err = wasmz_linker_define_func(linker, MOD, "clock_time_get",
                                        clock_p, 3, one_i32, 1,
                                        host_clock_time_get, ctx)) != NULL) return err;
    if ((err = wasmz_linker_define_func(linker, MOD, "random_get",
                                        two_i32, 2, one_i32, 1,
                                        host_random_get, ctx)) != NULL) return err;
    if ((err = wasmz_linker_define_func(linker, MOD, "proc_exit",
                                        one_i32, 1, NULL, 0,
                                        host_proc_exit, ctx)) != NULL) return err;
    if ((err = wasmz_linker_define_func(linker, MOD, "args_sizes_get",
                                        two_i32, 2, one_i32, 1,
                                        host_sizes_zero, ctx)) != NULL) return err;
    if ((err = wasmz_linker_define_func(linker, MOD, "args_get",
                                        two_i32, 2, one_i32, 1,
                                        host_noop_success, ctx)) != NULL) return err;
    if ((err = wasmz_linker_define_func(linker, MOD, "environ_sizes_get",
                                        two_i32, 2, one_i32, 1,
                                        host_sizes_zero, ctx)) != NULL) return err;
    if ((err = wasmz_linker_define_func(linker, MOD, "environ_get",
                                        two_i32, 2, one_i32, 1,
                                        host_noop_success, ctx)) != NULL) return err;
    if ((err = wasmz_linker_define_func(linker, MOD, "sched_yield",
                                        NULL, 0, one_i32, 1,
                                        host_sched_yield, ctx)) != NULL) return err;
    if ((err = wasmz_linker_define_func(linker, MOD, "poll_oneoff",
                                        fd_write_p, 4, one_i32, 1,
                                        host_poll_oneoff, ctx)) != NULL) return err;
    if ((err = wasmz_linker_define_func(linker, MOD, "fd_close",
                                        one_i32, 1, one_i32, 1,
                                        host_fd_close, ctx)) != NULL) return err;
    if ((err = wasmz_linker_define_func(linker, MOD, "fd_fdstat_get",
                                        two_i32, 2, one_i32, 1,
                                        host_fd_fdstat_get, ctx)) != NULL) return err;
    if ((err = wasmz_linker_define_func(linker, MOD, "fd_fdstat_set_flags",
                                        two_i32, 2, one_i32, 1,
                                        host_noop_success, ctx)) != NULL) return err;
    if ((err = wasmz_linker_define_func(linker, MOD, "fd_prestat_get",
                                        two_i32, 2, one_i32, 1,
                                        host_ret_ebadf, ctx)) != NULL) return err;
    if ((err = wasmz_linker_define_func(linker, MOD, "fd_prestat_dir_name",
                                        fd_write_p, 3, one_i32, 1,
                                        host_ret_ebadf, ctx)) != NULL) return err;
    return NULL;
}
