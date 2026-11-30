#include "sim_item.h"

#include <QFile>
#include <QMetaObject>
#include <QMouseEvent>
#include <QPainter>
#include <QPointer>
#include <atomic>
#include <chrono>
#include <cstring>
#include <mutex>
#include <condition_variable>

extern "C" {
#include "wasmkit_lvgl.h"
#include "wasmz.h"
}

/* ── Platform Lock / Event Sync for Qt Simulation ── */

static std::recursive_mutex &qt_lvgl_mux()
{
    static auto *mux = new std::recursive_mutex();
    return *mux;
}
static std::atomic<SimViewportItem *> g_active_sim_item{nullptr};

extern "C" {
void wasmkit_lvgl_port_lock(void)   { qt_lvgl_mux().lock(); }
void wasmkit_lvgl_port_unlock(void) { qt_lvgl_mux().unlock(); }

struct qt_evt_sync_t {
    std::mutex mu;
    std::condition_variable cv;
    bool signaled = false;
};

void *wasmkit_lvgl_evt_sync_create(void)
{
    return new qt_evt_sync_t();
}

void wasmkit_lvgl_evt_sync_destroy(void *sync)
{
    delete static_cast<qt_evt_sync_t *>(sync);
}

void wasmkit_lvgl_evt_sync_lock(void *sync)
{
    if (sync) static_cast<qt_evt_sync_t *>(sync)->mu.lock();
}

void wasmkit_lvgl_evt_sync_unlock(void *sync)
{
    if (sync) static_cast<qt_evt_sync_t *>(sync)->mu.unlock();
}

void wasmkit_lvgl_evt_sync_signal(void *sync)
{
    if (!sync) return;
    auto *s = static_cast<qt_evt_sync_t *>(sync);
    s->signaled = true;
    s->cv.notify_one();
}

bool wasmkit_lvgl_evt_sync_wait(void *sync, int32_t timeout_ms)
{
    if (!sync) return false;
    auto *s = static_cast<qt_evt_sync_t *>(sync);
    std::unique_lock<std::mutex> lk(s->mu);
    if (s->signaled) {
        s->signaled = false;
        return true;
    }
    if (timeout_ms < 0) {
        s->cv.wait(lk, [s] { return s->signaled; });
        s->signaled = false;
        return true;
    }
    bool ok = s->cv.wait_for(lk, std::chrono::milliseconds(timeout_ms), [s] { return s->signaled; });
    if (ok) {
        s->signaled = false;
    }
    return ok;
}
} /* extern "C" */

/* ── Minimal WASI + esp_sys Shims forwarding logs to Qt SimViewportItem ── */

static uint64_t qt_monotonic_us()
{
    using namespace std::chrono;
    return static_cast<uint64_t>(duration_cast<microseconds>(steady_clock::now().time_since_epoch()).count());
}

static uint32_t qt_tick_ms()
{
    return static_cast<uint32_t>(qt_monotonic_us() / 1000ULL);
}

static void emit_sim_log(const QString &msg)
{
    SimViewportItem *item = g_active_sim_item.load();
    if (!item) return;
    QMetaObject::invokeMethod(item, [item, msg]() {
        emit item->logLine(msg);
    }, Qt::QueuedConnection);
}

static int shim_wasi_fd_write(void *, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *r, size_t rc)
{
    if (pc != 4 || rc != 1) return -1;
    uint32_t iovs = static_cast<uint32_t>(p[1].of.i32);
    uint32_t iovs_len = static_cast<uint32_t>(p[2].of.i32);
    uint32_t nwritten_ptr = static_cast<uint32_t>(p[3].of.i32);
    uint32_t total = 0;
    QByteArray acc;
    for (uint32_t i = 0; i < iovs_len; i++) {
        uint32_t vec[2] = {0, 0};
        if (wasmz_context_read_memory(vm, iovs + i * 8U, 8, reinterpret_cast<uint8_t *>(vec)) != 0) return -1;
        if (vec[1] > 0 && vec[1] < 16384) {
            QByteArray tmp(static_cast<int>(vec[1]), '\0');
            if (wasmz_context_read_memory(vm, vec[0], vec[1], reinterpret_cast<uint8_t *>(tmp.data())) != 0) return -1;
            acc.append(tmp);
            total += vec[1];
        }
    }
    if (!acc.isEmpty()) emit_sim_log(QString::fromUtf8(acc).trimmed());
    wasmz_context_write_memory(vm, nwritten_ptr, reinterpret_cast<const uint8_t *>(&total), sizeof(total));
    r[0] = wasmz_val_i32(0);
    return 0;
}

static int shim_wasi_clock_time_get(void *, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *r, size_t rc)
{
    if (pc != 3 || rc != 1) return -1;
    uint64_t ns = qt_monotonic_us() * 1000ULL;
    wasmz_context_write_memory(vm, static_cast<uint32_t>(p[2].of.i32), reinterpret_cast<const uint8_t *>(&ns), sizeof(ns));
    r[0] = wasmz_val_i32(0);
    return 0;
}

static int shim_wasi_random_get(void *, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *r, size_t rc)
{
    if (pc != 2 || rc != 1) return -1;
    uint32_t len = static_cast<uint32_t>(p[1].of.i32);
    QByteArray buf(static_cast<int>(len), '\0');
    for (int i = 0; i < buf.size(); i++) buf[i] = static_cast<char>(rand());
    if (len > 0) wasmz_context_write_memory(vm, static_cast<uint32_t>(p[0].of.i32), reinterpret_cast<const uint8_t *>(buf.constData()), len);
    r[0] = wasmz_val_i32(0);
    return 0;
}

static int shim_wasi_proc_exit(void *, void *vm, const wasmz_val_t *, size_t, wasmz_val_t *, size_t)
{
    wasmz_context_trap(vm, "proc_exit");
    return 1;
}

static int shim_sys_sleep_ms(void *, void *, const wasmz_val_t *p, size_t pc, wasmz_val_t *r, size_t rc)
{
    if (pc != 1 || rc != 1) return -1;
    if (p[0].of.i32 > 0) QThread::msleep(static_cast<unsigned long>(p[0].of.i32));
    r[0] = wasmz_val_i32(0);
    return 0;
}

static int shim_sys_uptime_us(void *, void *, const wasmz_val_t *, size_t, wasmz_val_t *r, size_t rc)
{
    if (rc != 1) return -1;
    r[0] = wasmz_val_i64(static_cast<int64_t>(qt_monotonic_us()));
    return 0;
}

static int shim_sys_const(int32_t v, wasmz_val_t *r, size_t rc)
{
    if (rc != 1) return -1;
    r[0] = wasmz_val_i32(v);
    return 0;
}

static int shim_sys_random_u32(void *, void *, const wasmz_val_t *, size_t, wasmz_val_t *r, size_t rc)
{ return shim_sys_const(static_cast<int32_t>(rand()), r, rc); }

static int shim_sys_heap_free(void *, void *, const wasmz_val_t *, size_t, wasmz_val_t *r, size_t rc)
{
    uint32_t t = static_cast<uint32_t>(qt_monotonic_us() / 500000ULL);
    return shim_sys_const(226 * 1024 - static_cast<int32_t>((t % 8U) * 3072U), r, rc);
}
static int shim_sys_heap_total(void *, void *, const wasmz_val_t *, size_t, wasmz_val_t *r, size_t rc)
{ return shim_sys_const(348 * 1024, r, rc); }
static int shim_sys_heap_min_free(void *, void *, const wasmz_val_t *, size_t, wasmz_val_t *r, size_t rc)
{ return shim_sys_const(198 * 1024, r, rc); }
static int shim_sys_psram_free(void *, void *, const wasmz_val_t *, size_t, wasmz_val_t *r, size_t rc)
{ return shim_sys_const(7244 * 1024, r, rc); }
static int shim_sys_psram_total(void *, void *, const wasmz_val_t *, size_t, wasmz_val_t *r, size_t rc)
{ return shim_sys_const(8192 * 1024, r, rc); }
static int shim_sys_psram_min_free(void *, void *, const wasmz_val_t *, size_t, wasmz_val_t *r, size_t rc)
{ return shim_sys_const(7200 * 1024, r, rc); }
static int shim_sys_task_count(void *, void *, const wasmz_val_t *, size_t, wasmz_val_t *r, size_t rc)
{ return shim_sys_const(11, r, rc); }
static int shim_sys_cpu_temp_mc(void *, void *, const wasmz_val_t *, size_t, wasmz_val_t *r, size_t rc)
{ return shim_sys_const(41500, r, rc); }

static int shim_sys_log(void *, void *vm, const wasmz_val_t *p, size_t pc, wasmz_val_t *r, size_t rc)
{
    if (pc != 3 || rc != 1) return -1;
    int32_t len = p[2].of.i32;
    if (len > 0 && len < 4096) {
        QByteArray buf(len, '\0');
        if (wasmz_context_read_memory(vm, static_cast<uint32_t>(p[1].of.i32), static_cast<size_t>(len), reinterpret_cast<uint8_t *>(buf.data())) == 0) {
            emit_sim_log(QStringLiteral("[esp_sys] ") + QString::fromUtf8(buf));
        }
    }
    r[0] = wasmz_val_i32(0);
    return 0;
}

static void register_sim_shims(wasmz_linker_t *linker)
{
    static const wasmz_val_kind_t k_i32[4] = { WASMZ_VAL_I32, WASMZ_VAL_I32, WASMZ_VAL_I32, WASMZ_VAL_I32 };
    static const wasmz_val_kind_t k_clk[3] = { WASMZ_VAL_I32, WASMZ_VAL_I64, WASMZ_VAL_I32 };
    static const wasmz_val_kind_t k_i64[1] = { WASMZ_VAL_I64 };

    wasmz_linker_define_func(linker, "wasi_snapshot_preview1", "fd_write", k_i32, 4, k_i32, 1, shim_wasi_fd_write, nullptr);
    wasmz_linker_define_func(linker, "wasi_snapshot_preview1", "clock_time_get", k_clk, 3, k_i32, 1, shim_wasi_clock_time_get, nullptr);
    wasmz_linker_define_func(linker, "wasi_snapshot_preview1", "random_get", k_i32, 2, k_i32, 1, shim_wasi_random_get, nullptr);
    wasmz_linker_define_func(linker, "wasi_snapshot_preview1", "proc_exit", k_i32, 1, nullptr, 0, shim_wasi_proc_exit, nullptr);

    wasmz_linker_define_func(linker, "esp_sys", "sleep_ms", k_i32, 1, k_i32, 1, shim_sys_sleep_ms, nullptr);
    wasmz_linker_define_func(linker, "esp_sys", "uptime_us", nullptr, 0, k_i64, 1, shim_sys_uptime_us, nullptr);
    wasmz_linker_define_func(linker, "esp_sys", "random_u32", nullptr, 0, k_i32, 1, shim_sys_random_u32, nullptr);
    wasmz_linker_define_func(linker, "esp_sys", "heap_free", nullptr, 0, k_i32, 1, shim_sys_heap_free, nullptr);
    wasmz_linker_define_func(linker, "esp_sys", "heap_total", nullptr, 0, k_i32, 1, shim_sys_heap_total, nullptr);
    wasmz_linker_define_func(linker, "esp_sys", "heap_min_free", nullptr, 0, k_i32, 1, shim_sys_heap_min_free, nullptr);
    wasmz_linker_define_func(linker, "esp_sys", "psram_free", nullptr, 0, k_i32, 1, shim_sys_psram_free, nullptr);
    wasmz_linker_define_func(linker, "esp_sys", "psram_total", nullptr, 0, k_i32, 1, shim_sys_psram_total, nullptr);
    wasmz_linker_define_func(linker, "esp_sys", "psram_min_free", nullptr, 0, k_i32, 1, shim_sys_psram_min_free, nullptr);
    wasmz_linker_define_func(linker, "esp_sys", "task_count", nullptr, 0, k_i32, 1, shim_sys_task_count, nullptr);
    wasmz_linker_define_func(linker, "esp_sys", "cpu_temp_mc", nullptr, 0, k_i32, 1, shim_sys_cpu_temp_mc, nullptr);
    wasmz_linker_define_func(linker, "esp_sys", "log", k_i32, 3, k_i32, 1, shim_sys_log, nullptr);
}

/* ── Worker Thread (8MB stack for libwasmz interpreter) ── */

class SimWorkerThread : public QThread {
    Q_OBJECT
public:
    SimWorkerThread(QByteArray bytes, lv_display_t *disp, QObject *parent = nullptr)
        : QThread(parent), m_bytes(std::move(bytes)), m_disp(disp) {
        setStackSize(8U * 1024U * 1024U);
    }

    void requestStop() {
        m_stop = true;
        if (m_lv) wasmkit_lvgl_request_stop(m_lv);
    }

signals:
    void eventCountUpdated(int total);
    void statusUpdated(const QString &msg);

protected:
    void run() override {
        wasmz_engine_t *engine = wasmz_engine_new();
        wasmz_store_t *store = wasmz_store_new(engine);
        wasmz_linker_t *linker = wasmz_linker_new();
        wasmz_module_t *mod = nullptr;
        wasmz_instance_t *inst = nullptr;

        wasmkit_lvgl_ctx_t lv;
        wasmkit_lvgl_ctx_init(&lv, true, m_disp);
        m_lv = &lv;

        register_sim_shims(linker);
        wasmz_error_t *err = wasmkit_register_lvgl(linker, &lv);
        if (!err) err = wasmz_module_new(engine, reinterpret_cast<const uint8_t *>(m_bytes.constData()), static_cast<size_t>(m_bytes.size()), &mod);
        if (!err) err = wasmz_instance_new_with_linker(store, mod, linker, &inst);

        if (err) {
            QString msg = QStringLiteral("Load error: ") + QString::fromUtf8(wasmz_error_message(err));
            wasmz_error_delete(err);
            emit_sim_log(msg);
            emit statusUpdated(msg);
            goto cleanup;
        }

        if (wasmz_instance_is_command(inst)) {
            emit statusUpdated(QStringLiteral("Running (_start)"));
            err = wasmz_instance_call_start(inst);
            if (err) {
                QString msg = QStringLiteral("Trap: ") + QString::fromUtf8(wasmz_error_message(err));
                wasmz_error_delete(err);
                emit_sim_log(msg);
                emit statusUpdated(msg);
            } else {
                emit statusUpdated(QStringLiteral("Exited (0)"));
            }
        } else {
            wasmz_val_t init_res = wasmz_val_i32(-1);
            err = wasmz_instance_call(inst, "on_init", nullptr, 0, &init_res, 1);
            if (err || init_res.of.i32 != 0) {
                QString msg = err ? QString::fromUtf8(wasmz_error_message(err))
                                  : QStringLiteral("on_init returned %1").arg(init_res.of.i32);
                if (err) wasmz_error_delete(err);
                emit_sim_log(msg);
                emit statusUpdated(msg);
                goto cleanup;
            }

            emit statusUpdated(QStringLiteral("Running (Reactor)"));
            int total = 0;
            while (!m_stop) {
                int32_t n = 0;
                err = wasmkit_lvgl_pump_reactor(inst, &lv, 25, &n);
                if (err) {
                    QString msg = QStringLiteral("Reactor trap: ") + QString::fromUtf8(wasmz_error_message(err));
                    wasmz_error_delete(err);
                    emit_sim_log(msg);
                    emit statusUpdated(msg);
                    break;
                }
                if (n > 0) {
                    total += n;
                    emit eventCountUpdated(total);
                }
            }
        }

    cleanup:
        m_lv = nullptr;
        wasmkit_lvgl_ctx_cleanup(&lv);
        wasmz_instance_delete(inst);
        wasmz_module_delete(mod);
        wasmz_linker_delete(linker);
        wasmz_store_delete(store);
        wasmz_engine_delete(engine);
    }

private:
    QByteArray m_bytes;
    lv_display_t *m_disp;
    wasmkit_lvgl_ctx_t *volatile m_lv = nullptr;
    std::atomic<bool> m_stop{false};
};

/* ── SimViewportItem Implementation ── */

static uint8_t g_lvgl_draw_buf[240 * 40 * 2];

SimViewportItem::SimViewportItem(QQuickItem *parent)
    : QQuickPaintedItem(parent), m_fb(240, 240, QImage::Format_RGB16)
{
    setAcceptedMouseButtons(Qt::LeftButton);
    setAcceptHoverEvents(true);
    m_fb.fill(QColor(11, 19, 36));
    g_active_sim_item.store(this);

    if (!lv_is_initialized()) {
        lv_init();
        lv_tick_set_cb(qt_tick_ms);
    }

    m_disp = lv_display_create(240, 240);
    lv_display_set_user_data(m_disp, this);
    lv_display_set_color_format(m_disp, LV_COLOR_FORMAT_RGB565);
    lv_display_set_buffers(m_disp, g_lvgl_draw_buf, nullptr, sizeof(g_lvgl_draw_buf), LV_DISPLAY_RENDER_MODE_PARTIAL);
    lv_display_set_flush_cb(m_disp, lvglFlushCb);

    m_indev = lv_indev_create();
    lv_indev_set_type(m_indev, LV_INDEV_TYPE_POINTER);
    lv_indev_set_user_data(m_indev, this);
    lv_indev_set_read_cb(m_indev, lvglIndevReadCb);

    connect(&m_tickTimer, &QTimer::timeout, this, &SimViewportItem::onLvglTick);
    m_tickTimer.start(16);
}

SimViewportItem::~SimViewportItem()
{
    stopSim();
    m_tickTimer.stop();
    if (g_active_sim_item.load() == this) {
        g_active_sim_item.store(nullptr);
    }
    wasmkit_lvgl_port_lock();
    if (m_indev) {
        lv_indev_delete(m_indev);
        m_indev = nullptr;
    }
    if (m_disp) {
        lv_display_delete(m_disp);
        m_disp = nullptr;
    }
    wasmkit_lvgl_port_unlock();
}

void SimViewportItem::lvglFlushCb(lv_display_t *disp, const lv_area_t *area, uint8_t *px_map)
{
    auto *self = static_cast<SimViewportItem *>(lv_display_get_user_data(disp));
    if (self) {
        int w = area->x2 - area->x1 + 1;
        int h = area->y2 - area->y1 + 1;
        {
            QMutexLocker lk(&self->m_fbMutex);
            for (int y = 0; y < h; y++) {
                uint8_t *dst = self->m_fb.scanLine(area->y1 + y) + area->x1 * 2;
                std::memcpy(dst, px_map + y * w * 2, static_cast<size_t>(w) * 2U);
            }
        }
        QMetaObject::invokeMethod(self, &SimViewportItem::requestRepaint, Qt::QueuedConnection);
    }
    lv_display_flush_ready(disp);
}

void SimViewportItem::lvglIndevReadCb(lv_indev_t *indev, lv_indev_data_t *data)
{
    auto *self = static_cast<SimViewportItem *>(lv_indev_get_user_data(indev));
    if (!self) return;
    data->point.x = self->m_ptrX;
    data->point.y = self->m_ptrY;
    data->state = self->m_ptrPressed ? LV_INDEV_STATE_PRESSED : LV_INDEV_STATE_RELEASED;
}

void SimViewportItem::requestRepaint()
{
    update();
}

void SimViewportItem::onLvglTick()
{
    wasmkit_lvgl_port_lock();
    lv_timer_handler();
    wasmkit_lvgl_port_unlock();
}

void SimViewportItem::paint(QPainter *painter)
{
    QMutexLocker lk(&m_fbMutex);
    painter->setRenderHint(QPainter::SmoothPixmapTransform, false);
    painter->drawImage(boundingRect(), m_fb);
}

void SimViewportItem::updatePointerFromEvent(const QPointF &pos, bool pressed)
{
    const qreal w = width() > 1 ? width() : 240.0;
    const qreal h = height() > 1 ? height() : 240.0;
    m_ptrX = qBound(0, static_cast<int>(pos.x() * 240.0 / w), 239);
    m_ptrY = qBound(0, static_cast<int>(pos.y() * 240.0 / h), 239);
    m_ptrPressed = pressed;
}

void SimViewportItem::mousePressEvent(QMouseEvent *event)
{
    updatePointerFromEvent(event->position(), true);
    event->accept();
}

void SimViewportItem::mouseMoveEvent(QMouseEvent *event)
{
    updatePointerFromEvent(event->position(), event->buttons().testFlag(Qt::LeftButton));
}

void SimViewportItem::mouseReleaseEvent(QMouseEvent *event)
{
    updatePointerFromEvent(event->position(), false);
    event->accept();
}

bool SimViewportItem::loadAndStart(const QString &filePath)
{
    stopSim();

    QFile f(filePath);
    if (!f.open(QIODevice::ReadOnly)) {
        m_statusText = QStringLiteral("Failed to open %1").arg(filePath);
        emit logLine(m_statusText);
        emit stateChanged();
        return false;
    }
    QByteArray bytes = f.readAll();
    if (bytes.size() < 8) {
        m_statusText = QStringLiteral("Invalid .wasm file");
        emit stateChanged();
        return false;
    }

    m_wasmPath = filePath;
    m_eventsDispatched = 0;
    m_running = true;
    m_statusText = QStringLiteral("Starting...");

    m_worker = new SimWorkerThread(bytes, m_disp, this);
    connect(m_worker, &SimWorkerThread::eventCountUpdated, this, [this](int total) {
        m_eventsDispatched = total;
        emit statsChanged();
    });
    connect(m_worker, &SimWorkerThread::statusUpdated, this, [this](const QString &s) {
        m_statusText = s;
        emit stateChanged();
    });
    connect(m_worker, &QThread::finished, this, &SimViewportItem::onWorkerFinished);
    m_worker->start();

    emit stateChanged();
    emit statsChanged();
    return true;
}

void SimViewportItem::stopSim()
{
    if (!m_worker) return;
    m_worker->requestStop();
    m_worker->wait(3000);
    delete m_worker;
    m_worker = nullptr;
    m_running = false;
    m_statusText = QStringLiteral("Stopped");
    emit stateChanged();
}

bool SimViewportItem::reloadSim()
{
    if (m_wasmPath.isEmpty()) return false;
    return loadAndStart(m_wasmPath);
}

bool SimViewportItem::hasRenderedContent() const
{
    QMutexLocker lk(const_cast<QMutex *>(&m_fbMutex));
    const QRgb bg = QColor(11, 19, 36).rgb();
    for (int y = 0; y < m_fb.height(); y += 4) {
        for (int x = 0; x < m_fb.width(); x += 4) {
            if (m_fb.pixel(x, y) != bg) {
                return true;
            }
        }
    }
    return false;
}

void SimViewportItem::onWorkerFinished()
{
    m_running = false;
    emit stateChanged();
}

#include "sim_item.moc"
