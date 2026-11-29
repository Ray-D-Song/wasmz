#include <string.h>
#include "driver/gpio.h"
#include "driver/spi_master.h"
#include "esp_heap_caps.h"
#include "esp_lcd_panel_io.h"
#include "esp_lcd_panel_ops.h"
#include "esp_lcd_panel_st7789.h"
#include "esp_log.h"
#include "esp_timer.h"
#include "freertos/FreeRTOS.h"
#include "freertos/semphr.h"
#include "freertos/task.h"
#include "wasmkit_lvgl.h"
#include "wasmkit_priv.h"

static const char *TAG = "wasmkit_lvgl";

typedef struct {
    SemaphoreHandle_t mutex;
    SemaphoreHandle_t sem;
} esp32_evt_sync_t;

static SemaphoreHandle_t s_lvgl_mux = NULL;
static esp_lcd_panel_handle_t s_panel = NULL;
static lv_display_t *s_disp = NULL;

void wasmkit_lvgl_port_lock(void)
{
    if (s_lvgl_mux) {
        xSemaphoreTakeRecursive(s_lvgl_mux, portMAX_DELAY);
    }
}

void wasmkit_lvgl_port_unlock(void)
{
    if (s_lvgl_mux) {
        xSemaphoreGiveRecursive(s_lvgl_mux);
    }
}

void *wasmkit_lvgl_evt_sync_create(void)
{
    esp32_evt_sync_t *s = (esp32_evt_sync_t *)calloc(1, sizeof(esp32_evt_sync_t));
    if (!s) {
        return NULL;
    }
    s->mutex = xSemaphoreCreateMutex();
    s->sem = xSemaphoreCreateBinary();
    if (!s->mutex || !s->sem) {
        if (s->mutex) vSemaphoreDelete(s->mutex);
        if (s->sem) vSemaphoreDelete(s->sem);
        free(s);
        return NULL;
    }
    return s;
}

void wasmkit_lvgl_evt_sync_destroy(void *sync)
{
    esp32_evt_sync_t *s = (esp32_evt_sync_t *)sync;
    if (!s) {
        return;
    }
    if (s->mutex) vSemaphoreDelete(s->mutex);
    if (s->sem) vSemaphoreDelete(s->sem);
    free(s);
}

void wasmkit_lvgl_evt_sync_lock(void *sync)
{
    esp32_evt_sync_t *s = (esp32_evt_sync_t *)sync;
    if (s && s->mutex) {
        xSemaphoreTake(s->mutex, portMAX_DELAY);
    }
}

void wasmkit_lvgl_evt_sync_unlock(void *sync)
{
    esp32_evt_sync_t *s = (esp32_evt_sync_t *)sync;
    if (s && s->mutex) {
        xSemaphoreGive(s->mutex);
    }
}

void wasmkit_lvgl_evt_sync_signal(void *sync)
{
    esp32_evt_sync_t *s = (esp32_evt_sync_t *)sync;
    if (s && s->sem) {
        xSemaphoreGive(s->sem);
    }
}

bool wasmkit_lvgl_evt_sync_wait(void *sync, int32_t timeout_ms)
{
    esp32_evt_sync_t *s = (esp32_evt_sync_t *)sync;
    if (!s || !s->sem) {
        return false;
    }
    TickType_t ticks = (timeout_ms < 0) ? portMAX_DELAY : pdMS_TO_TICKS((uint32_t)timeout_ms);
    return xSemaphoreTake(s->sem, ticks) == pdTRUE;
}

static uint32_t lvgl_tick_ms_cb(void)
{
    return (uint32_t)(esp_timer_get_time() / 1000LL);
}

static bool IRAM_ATTR lcd_trans_done_cb(esp_lcd_panel_io_handle_t io,
                                        esp_lcd_panel_io_event_data_t *edata,
                                        void *user_ctx)
{
    (void)io;
    (void)edata;
    lv_display_t *disp = (lv_display_t *)user_ctx;
    lv_display_flush_ready(disp);
    return false;
}

static void lvgl_flush_cb(lv_display_t *disp, const lv_area_t *area, uint8_t *px_map)
{
    if (wasmkit_is_qemu() || !s_panel) {
        lv_display_flush_ready(disp);
        return;
    }

    uint32_t w = (uint32_t)(area->x2 - area->x1 + 1);
    uint32_t h = (uint32_t)(area->y2 - area->y1 + 1);
    lv_draw_sw_rgb565_swap(px_map, w * h);
    esp_lcd_panel_draw_bitmap(s_panel, area->x1, area->y1, area->x2 + 1, area->y2 + 1, px_map);
}

static void lvgl_render_task(void *arg)
{
    (void)arg;
    for (;;) {
        wasmkit_lvgl_port_lock();
        uint32_t next_ms = lv_timer_handler();
        wasmkit_lvgl_port_unlock();

        if (next_ms < 5) next_ms = 5;
        if (next_ms > 33) next_ms = 33;
        vTaskDelay(pdMS_TO_TICKS(next_ms));
    }
}

lv_display_t *wasmkit_lvgl_esp32s3_start(const wasmkit_lvgl_esp32_cfg_t *cfg)
{
    if (s_disp) {
        return s_disp;
    }
    if (!cfg || cfg->width <= 0 || cfg->height <= 0) {
        return NULL;
    }

    if (!s_lvgl_mux) {
        s_lvgl_mux = xSemaphoreCreateRecursiveMutex();
        if (!s_lvgl_mux) {
            return NULL;
        }
    }

    lv_init();
    lv_tick_set_cb(lvgl_tick_ms_cb);
    s_disp = lv_display_create(cfg->width, cfg->height);
    if (!s_disp) {
        return NULL;
    }

    if (cfg->bl_pin >= 0) {
        gpio_config_t bl_cfg = {
            .pin_bit_mask = 1ULL << (uint32_t)cfg->bl_pin,
            .mode = GPIO_MODE_OUTPUT,
        };
        gpio_config(&bl_cfg);
        gpio_set_level((gpio_num_t)cfg->bl_pin, 0);
    }

    size_t lines = 40;
    size_t buf_bytes = (size_t)cfg->width * lines * sizeof(uint16_t);

    if (!wasmkit_is_qemu()) {
        spi_bus_config_t buscfg = {
            .sclk_io_num = cfg->sclk_pin,
            .mosi_io_num = cfg->mosi_pin,
            .miso_io_num = -1,
            .quadwp_io_num = -1,
            .quadhd_io_num = -1,
            .max_transfer_sz = (int)buf_bytes + 64,
        };
        if (spi_bus_initialize((spi_host_device_t)cfg->spi_host, &buscfg, SPI_DMA_CH_AUTO) != ESP_OK) {
            ESP_LOGE(TAG, "spi_bus_initialize failed");
            return NULL;
        }

        esp_lcd_panel_io_handle_t io = NULL;
        esp_lcd_panel_io_spi_config_t io_cfg = {
            .cs_gpio_num = cfg->cs_pin,
            .dc_gpio_num = cfg->dc_pin,
            .spi_mode = (cfg->cs_pin >= 0) ? 0 : 3,
            .pclk_hz = (unsigned int)cfg->clock_hz,
            .trans_queue_depth = 10,
            .lcd_cmd_bits = 8,
            .lcd_param_bits = 8,
        };
        if (esp_lcd_new_panel_io_spi((esp_lcd_spi_bus_handle_t)cfg->spi_host, &io_cfg, &io) != ESP_OK) {
            ESP_LOGE(TAG, "esp_lcd_new_panel_io_spi failed");
            return NULL;
        }

        esp_lcd_panel_dev_config_t panel_cfg = {
            .reset_gpio_num = cfg->res_pin,
            .rgb_ele_order = LCD_RGB_ELEMENT_ORDER_RGB,
            .bits_per_pixel = 16,
        };
        if (esp_lcd_new_panel_st7789(io, &panel_cfg, &s_panel) != ESP_OK) {
            ESP_LOGE(TAG, "esp_lcd_new_panel_st7789 failed");
            return NULL;
        }

        esp_lcd_panel_reset(s_panel);
        esp_lcd_panel_init(s_panel);
        esp_lcd_panel_invert_color(s_panel, true);
        esp_lcd_panel_disp_on_off(s_panel, true);

        esp_lcd_panel_io_callbacks_t cbs = {
            .on_color_trans_done = lcd_trans_done_cb,
        };
        esp_lcd_panel_io_register_event_callbacks(io, &cbs, s_disp);
    }

    uint8_t *buf1 = (uint8_t *)heap_caps_malloc(buf_bytes, MALLOC_CAP_DMA | MALLOC_CAP_INTERNAL);
    uint8_t *buf2 = (uint8_t *)heap_caps_malloc(buf_bytes, MALLOC_CAP_DMA | MALLOC_CAP_INTERNAL);
    if (!buf1 || !buf2) {
        ESP_LOGE(TAG, "DMA draw buffer alloc failed");
        return NULL;
    }

    lv_display_set_color_format(s_disp, LV_COLOR_FORMAT_RGB565);
    lv_display_set_buffers(s_disp, buf1, buf2, (uint32_t)buf_bytes, LV_DISPLAY_RENDER_MODE_PARTIAL);
    lv_display_set_flush_cb(s_disp, lvgl_flush_cb);

    if (cfg->bl_pin >= 0) {
        gpio_set_level((gpio_num_t)cfg->bl_pin, 1);
    }

    xTaskCreatePinnedToCore(lvgl_render_task, "lvgl", 6144, NULL, 4, NULL, 1);
    return s_disp;
}
