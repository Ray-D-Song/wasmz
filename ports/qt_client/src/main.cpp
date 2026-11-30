#include <QCommandLineParser>
#include <QCoreApplication>
#include <QElapsedTimer>
#include <QEventLoop>
#include <QGuiApplication>
#include <QPalette>
#include <QQmlApplicationEngine>
#include <QQmlContext>
#include <QQuickStyle>
#include <QQuickWindow>
#include <QStyleHints>
#include <QThread>
#include <iostream>

#include "lan_manager.h"
#include "sim_item.h"
#include "usb_flasher.h"

class ThemeController : public QObject {
    Q_OBJECT
    Q_PROPERTY(bool darkMode READ darkMode WRITE setDarkMode NOTIFY darkModeChanged)

public:
    explicit ThemeController(QObject *parent = nullptr)
        : QObject(parent) {
        applyScheme();
    }

    bool darkMode() const { return m_darkMode; }

    void setDarkMode(bool dark) {
        if (m_darkMode != dark) {
            m_darkMode = dark;
            applyScheme();
            emit darkModeChanged();
        }
    }

signals:
    void darkModeChanged();

private:
    void applyScheme() const {
        if (auto *hints = QGuiApplication::styleHints()) {
            hints->setColorScheme(m_darkMode ? Qt::ColorScheme::Dark : Qt::ColorScheme::Light);
        }
        QPalette pal;
        if (m_darkMode) {
            pal.setColor(QPalette::Window, QColor(0x20, 0x20, 0x20));
            pal.setColor(QPalette::WindowText, QColor(0xFF, 0xFF, 0xFF));
            pal.setColor(QPalette::Base, QColor(0x27, 0x27, 0x27));
            pal.setColor(QPalette::AlternateBase, QColor(0x2F, 0x2F, 0x2F));
            pal.setColor(QPalette::Text, QColor(0xFF, 0xFF, 0xFF));
            pal.setColor(QPalette::PlaceholderText, QColor(0x9E, 0x9E, 0x9E));
            pal.setColor(QPalette::Button, QColor(0x32, 0x32, 0x32));
            pal.setColor(QPalette::ButtonText, QColor(0xFF, 0xFF, 0xFF));
            pal.setColor(QPalette::Highlight, QColor(0x60, 0xCD, 0xFF));
            pal.setColor(QPalette::HighlightedText, QColor(0x08, 0x14, 0x1E));
            pal.setColor(QPalette::Disabled, QPalette::ButtonText, QColor(0x78, 0x78, 0x78));
            pal.setColor(QPalette::Disabled, QPalette::HighlightedText, QColor(0x90, 0x90, 0x90));
            pal.setColor(QPalette::Disabled, QPalette::Text, QColor(0x78, 0x78, 0x78));
        } else {
            pal.setColor(QPalette::Window, QColor(0xF3, 0xF3, 0xF3));
            pal.setColor(QPalette::WindowText, QColor(0x1A, 0x1A, 0x1A));
            pal.setColor(QPalette::Base, QColor(0xFF, 0xFF, 0xFF));
            pal.setColor(QPalette::AlternateBase, QColor(0xF9, 0xF9, 0xF9));
            pal.setColor(QPalette::Text, QColor(0x1A, 0x1A, 0x1A));
            pal.setColor(QPalette::PlaceholderText, QColor(0x76, 0x76, 0x76));
            pal.setColor(QPalette::Button, QColor(0xFB, 0xFB, 0xFB));
            pal.setColor(QPalette::ButtonText, QColor(0x1A, 0x1A, 0x1A));
            pal.setColor(QPalette::Highlight, QColor(0x00, 0x67, 0xC0));
            pal.setColor(QPalette::HighlightedText, QColor(0xFF, 0xFF, 0xFF));
            pal.setColor(QPalette::Disabled, QPalette::ButtonText, QColor(0x88, 0x88, 0x88));
            pal.setColor(QPalette::Disabled, QPalette::HighlightedText, QColor(0x70, 0x70, 0x70));
            pal.setColor(QPalette::Disabled, QPalette::Text, QColor(0x88, 0x88, 0x88));
        }
        QGuiApplication::setPalette(pal);
    }

    bool m_darkMode = true;
};

namespace {
int runHeadlessSelfTest(QGuiApplication &app, const QString &wasmPath)
{
    SimViewportItem sim;
    LanManager lan;
    UsbFlasher usb;
    ThemeController theme;

    // 1. Check USB port enumeration runs cleanly.
    usb.refreshPorts();
    std::cout << "[qt-test] USB ports scanned: " << usb.ports().size() << "\n";

    // 2. Check LAN discovery JSON beacon ingestion + auth_required field.
    const QByteArray sampleBeacon =
        R"({"proto":"wasmz-runtime/1","id":"AABBCCDDEEFF","name":"esp32-lab","chip":"esp32s3","ip":"192.168.1.88","ap_mode":false,"http_port":8080,"auth_required":true,"active_app":"@sysmon_rust.wasm","running":true,"heap_free":198000,"psram_free":7800000,"uptime_s":42,"last_error":"","runtime_ver":"0.2.0"})";
    if (!lan.ingestBeaconJson(sampleBeacon, QStringLiteral("192.168.1.88"))) {
        std::cerr << "[qt-test] FAIL: beacon ingest rejected valid JSON\n";
        return 1;
    }
    const QVariantList devs = lan.devices();
    if (devs.size() != 1 || devs.first().toMap().value(QStringLiteral("authRequired")).toBool() != true) {
        std::cerr << "[qt-test] FAIL: parsed LAN device list mismatch\n";
        return 1;
    }
    std::cout << "[qt-test] LAN beacon parse OK (name="
              << devs.first().toMap().value(QStringLiteral("name")).toString().toStdString()
              << ", authRequired=true)\n";

    // 3. Check embedded LVGL9 + wasmz simulator renders sysmon_rust.wasm cleanly.
    if (!sim.loadAndStart(wasmPath)) {
        std::cerr << "[qt-test] FAIL: SimViewportItem failed to load " << wasmPath.toStdString() << "\n";
        return 1;
    }

    QElapsedTimer t;
    t.start();
    while (t.elapsed() < 2200) {
        app.processEvents(QEventLoop::AllEvents, 20);
        if (sim.eventsDispatched() >= 2 && sim.hasRenderedContent()) {
            break;
        }
        QThread::msleep(15);
    }

    const int ev = sim.eventsDispatched();
    const bool rendered = sim.hasRenderedContent();
    sim.stopSim();

    std::cout << "[qt-test] SimViewport eventsDispatched=" << ev
              << ", hasRenderedContent=" << (rendered ? "true" : "false") << "\n";

    if (ev < 2 || !rendered) {
        std::cerr << "[qt-test] FAIL: Simulator did not dispatch >=2 events or produce rendered pixels\n";
        return 1;
    }

    // 4. Verify Main.qml compiles and instantiates cleanly with FluentWinUI3 bindings.
    QQmlApplicationEngine qmlEngine;
    qmlRegisterType<SimViewportItem>("WasmzStudio", 1, 0, "SimViewport");
    qmlEngine.rootContext()->setContextProperty(QStringLiteral("usbFlasher"), &usb);
    qmlEngine.rootContext()->setContextProperty(QStringLiteral("lanManager"), &lan);
    qmlEngine.rootContext()->setContextProperty(QStringLiteral("theme"), &theme);
    bool qmlFailed = false;
    QObject::connect(&qmlEngine, &QQmlApplicationEngine::objectCreationFailed, &app,
                     [&qmlFailed]() { qmlFailed = true; }, Qt::DirectConnection);
    qmlEngine.loadFromModule("WasmzStudio", "Main");
    if (qmlFailed || qmlEngine.rootObjects().isEmpty()) {
        std::cerr << "[qt-test] FAIL: QML Main failed to instantiate\n";
        return 1;
    }
    std::cout << "[qt-test] QML Main.qml (FluentWinUI3) instantiated OK (" << qmlEngine.rootObjects().size() << " root)\n";
    std::cout << "=== QT6 WORKSTATION HEADLESS TESTS PASSED ===\n";
    return 0;
}
} // namespace

int main(int argc, char *argv[])
{
    QQuickStyle::setStyle(QStringLiteral("FluentWinUI3"));
    QGuiApplication app(argc, argv);
    app.setApplicationName(QStringLiteral("wasmz Studio"));
    app.setOrganizationName(QStringLiteral("wasmz"));

    ThemeController theme;

    QCommandLineParser parser;
    parser.setApplicationDescription(QStringLiteral("wasmz Studio Qt6 FluentWinUI3 Client"));
    parser.addHelpOption();
    QCommandLineOption headlessOpt(QStringLiteral("headless-test"),
                                   QStringLiteral("Run headless automated verification against a .wasm app."),
                                   QStringLiteral("wasm_path"));
    QCommandLineOption snapshotOpt(QStringLiteral("snapshot"),
                                   QStringLiteral("Render Main.qml and save a window screenshot to png_path."),
                                   QStringLiteral("png_path"));
    QCommandLineOption pageOpt(QStringLiteral("page"),
                               QStringLiteral("Initial page index (0..3) for snapshot."),
                               QStringLiteral("index"), QStringLiteral("0"));
    QCommandLineOption lightOpt(QStringLiteral("light"),
                                QStringLiteral("Start in FluentWinUI3 Light theme."));
    parser.addOption(headlessOpt);
    parser.addOption(snapshotOpt);
    parser.addOption(pageOpt);
    parser.addOption(lightOpt);
    parser.process(app);

    if (parser.isSet(lightOpt)) {
        theme.setDarkMode(false);
    }

    if (parser.isSet(headlessOpt)) {
        return runHeadlessSelfTest(app, parser.value(headlessOpt));
    }

    qmlRegisterType<SimViewportItem>("WasmzStudio", 1, 0, "SimViewport");

    UsbFlasher usbFlasher;
    LanManager lanManager;

    QQmlApplicationEngine engine;
    engine.rootContext()->setContextProperty(QStringLiteral("usbFlasher"), &usbFlasher);
    engine.rootContext()->setContextProperty(QStringLiteral("lanManager"), &lanManager);
    engine.rootContext()->setContextProperty(QStringLiteral("theme"), &theme);

    QObject::connect(
        &engine, &QQmlApplicationEngine::objectCreationFailed,
        &app, []() { QCoreApplication::exit(-1); },
        Qt::QueuedConnection);
    engine.loadFromModule("WasmzStudio", "Main");

    if (parser.isSet(snapshotOpt) && !engine.rootObjects().isEmpty()) {
        auto *win = qobject_cast<QQuickWindow *>(engine.rootObjects().first());
        if (!win) return 1;
        win->setProperty("navIndex", parser.value(pageOpt).toInt());
        if (parser.value(pageOpt).toInt() == 1) {
            lanManager.ingestBeaconJson(
                R"({"proto":"wasmz-runtime/1","id":"AABBCCDDEEFF","name":"esp32-s3-desk","chip":"esp32s3","ip":"192.168.1.88","ap_mode":false,"http_port":8080,"auth_required":true,"active_app":"@sysmon_rust.wasm","running":true,"heap_free":198000,"psram_free":7800000,"uptime_s":128,"last_error":"","runtime_ver":"0.2.0"})",
                QStringLiteral("192.168.1.88"));
        }
        if (auto *sim = win->findChild<SimViewportItem *>()) {
            sim->loadAndStart(QStringLiteral("zig-out/esp32s3/sysmon_rust.wasm"));
        }
        QElapsedTimer t;
        t.start();
        while (t.elapsed() < 1200) {
            app.processEvents(QEventLoop::AllEvents, 20);
            QThread::msleep(16);
        }
        const QImage img = win->grabWindow();
        if (auto *sim = win->findChild<SimViewportItem *>()) {
            sim->stopSim();
        }
        return img.save(parser.value(snapshotOpt)) ? 0 : 1;
    }

    return app.exec();
}

#include "main.moc"
