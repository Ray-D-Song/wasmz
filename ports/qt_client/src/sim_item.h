#pragma once

#include <QImage>
#include <QMutex>
#include <QQuickPaintedItem>
#include <QThread>
#include <QTimer>
#include "lvgl.h"

class SimWorkerThread;

class SimViewportItem : public QQuickPaintedItem {
    Q_OBJECT
    Q_PROPERTY(bool running READ running NOTIFY stateChanged)
    Q_PROPERTY(QString wasmPath READ wasmPath NOTIFY stateChanged)
    Q_PROPERTY(int eventsDispatched READ eventsDispatched NOTIFY statsChanged)
    Q_PROPERTY(QString statusText READ statusText NOTIFY stateChanged)
    Q_PROPERTY(qint64 wasmFileBytes READ wasmFileBytes NOTIFY memStatsChanged)
    Q_PROPERTY(qint64 peakLinearBytes READ peakLinearBytes NOTIFY memStatsChanged)
    Q_PROPERTY(bool hasRuntimeMemSample READ hasRuntimeMemSample NOTIFY memStatsChanged)

public:
    explicit SimViewportItem(QQuickItem *parent = nullptr);
    ~SimViewportItem() override;

    bool running() const { return m_running; }
    QString wasmPath() const { return m_wasmPath; }
    int eventsDispatched() const { return m_eventsDispatched; }
    QString statusText() const { return m_statusText; }
    qint64 wasmFileBytes() const { return m_wasmFileBytes; }
    qint64 peakLinearBytes() const { return m_peakLinearBytes; }
    bool hasRuntimeMemSample() const { return m_hasRuntimeMemSample; }

    Q_INVOKABLE bool loadAndStart(const QString &filePath);
    Q_INVOKABLE void stopSim();
    Q_INVOKABLE bool reloadSim();
    Q_INVOKABLE bool hasRenderedContent() const;

    void paint(QPainter *painter) override;

signals:
    void stateChanged();
    void statsChanged();
    void memStatsChanged();
    void logLine(const QString &line);

protected:
    void mousePressEvent(QMouseEvent *event) override;
    void mouseMoveEvent(QMouseEvent *event) override;
    void mouseReleaseEvent(QMouseEvent *event) override;

private slots:
    void onLvglTick();
    void onWorkerFinished();
    void requestRepaint();

private:
    static void lvglFlushCb(lv_display_t *disp, const lv_area_t *area, uint8_t *px_map);
    static void lvglIndevReadCb(lv_indev_t *indev, lv_indev_data_t *data);
    void updatePointerFromEvent(const QPointF &pos, bool pressed);

    QImage m_fb;
    QMutex m_fbMutex;
    QTimer m_tickTimer;
    lv_display_t *m_disp = nullptr;
    lv_indev_t *m_indev = nullptr;

    int32_t m_ptrX = 0;
    int32_t m_ptrY = 0;
    bool m_ptrPressed = false;

    SimWorkerThread *m_worker = nullptr;
    bool m_running = false;
    QString m_wasmPath;
    int m_eventsDispatched = 0;
    QString m_statusText = QStringLiteral("Idle");
    qint64 m_wasmFileBytes = 0;
    qint64 m_peakLinearBytes = 0;
    bool m_hasRuntimeMemSample = false;
};
