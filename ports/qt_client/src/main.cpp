#include <QCommandLineParser>
#include <QCoreApplication>
#include <QElapsedTimer>
#include <QEventLoop>
#include <QFile>
#include <QGuiApplication>
#include <QPainter>
#include <QPalette>
#include <QQmlApplicationEngine>
#include <QQmlContext>
#include <QQuickImageProvider>
#include <QQuickStyle>
#include <QQuickWindow>
#include <QStyleHints>
#include <QSvgRenderer>
#include <QThread>
#include <iostream>

#include "lan_manager.h"
#include "sim_item.h"
#include "usb_flasher.h"

class FluentIconProvider : public QQuickImageProvider {
public:
    FluentIconProvider()
        : QQuickImageProvider(QQuickImageProvider::Image) {}

    QImage requestImage(const QString &id, QSize *size, const QSize &requestedSize) override {
        const QString name = id.section(QLatin1Char('/'), 0, 0);
        QString hex = id.section(QLatin1Char('/'), 1, 1).trimmed();
        if (hex.size() != 6) {
            hex = QStringLiteral("0F6CBD");
        }

        const QStringList candidates = {
            QStringLiteral(":/qt/qml/WasmzStudio/icons/%1.svg").arg(name),
            QStringLiteral(":/WasmzStudio/icons/%1.svg").arg(name),
            QStringLiteral("ports/qt_client/icons/%1.svg").arg(name),
        };

        QByteArray svgBytes;
        for (const QString &path : candidates) {
            QFile f(path);
            if (f.open(QIODevice::ReadOnly)) {
                svgBytes = f.readAll();
                break;
            }
        }

        const int w = requestedSize.width() > 0 ? requestedSize.width() : 40;
        const int h = requestedSize.height() > 0 ? requestedSize.height() : 40;
        if (size) *size = QSize(w, h);

        QImage img(w, h, QImage::Format_ARGB32_Premultiplied);
        img.fill(Qt::transparent);
        if (svgBytes.isEmpty()) {
            return img;
        }

        svgBytes.replace("#212121", QStringLiteral("#%1").arg(hex).toUtf8());
        QSvgRenderer renderer(svgBytes);
        if (renderer.isValid()) {
            QPainter p(&img);
            p.setRenderHint(QPainter::Antialiasing, true);
            p.setRenderHint(QPainter::SmoothPixmapTransform, true);
            renderer.render(&p, QRectF(0, 0, w, h));
        }
        return img;
    }
};

class ThemeController : public QObject {
    Q_OBJECT
    Q_PROPERTY(bool darkMode READ darkMode WRITE setDarkMode NOTIFY darkModeChanged)
    Q_PROPERTY(bool followSystem READ followSystem WRITE setFollowSystem NOTIFY darkModeChanged)

public:
    explicit ThemeController(QObject *parent = nullptr)
        : QObject(parent) {
        if (auto *hints = QGuiApplication::styleHints()) {
            m_darkMode = (hints->colorScheme() == Qt::ColorScheme::Dark);
            connect(hints, &QStyleHints::colorSchemeChanged, this, [this](Qt::ColorScheme scheme) {
                if (!m_followSystem) return;
                const bool sysDark = (scheme == Qt::ColorScheme::Dark);
                if (m_darkMode != sysDark) {
                    m_darkMode = sysDark;
                    applyPalette();
                    emit darkModeChanged();
                }
            });
        }
        applyScheme();
    }

    bool darkMode() const { return m_darkMode; }
    bool followSystem() const { return m_followSystem; }

    void setDarkMode(bool dark) {
        if (m_followSystem || m_darkMode != dark) {
            m_followSystem = false;
            m_darkMode = dark;
            applyScheme();
            emit darkModeChanged();
        }
    }

    void setFollowSystem(bool follow) {
        if (m_followSystem != follow) {
            m_followSystem = follow;
            applyScheme();
            emit darkModeChanged();
        }
    }

signals:
    void darkModeChanged();

private:
    void applyScheme() {
        if (auto *hints = QGuiApplication::styleHints()) {
            if (m_followSystem) {
                hints->unsetColorScheme();
                m_darkMode = (hints->colorScheme() == Qt::ColorScheme::Dark);
            } else {
                hints->setColorScheme(m_darkMode ? Qt::ColorScheme::Dark : Qt::ColorScheme::Light);
            }
        }
        applyPalette();
    }

    void applyPalette() const {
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
            pal.setColor(QPalette::Highlight, QColor(0x0F, 0x6C, 0xBD));
            pal.setColor(QPalette::Accent, QColor(0x0F, 0x6C, 0xBD));
            pal.setColor(QPalette::HighlightedText, QColor(0xFF, 0xFF, 0xFF));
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
            pal.setColor(QPalette::Highlight, QColor(0x0F, 0x6C, 0xBD));
            pal.setColor(QPalette::Accent, QColor(0x0F, 0x6C, 0xBD));
            pal.setColor(QPalette::HighlightedText, QColor(0xFF, 0xFF, 0xFF));
            pal.setColor(QPalette::Disabled, QPalette::ButtonText, QColor(0x88, 0x88, 0x88));
            pal.setColor(QPalette::Disabled, QPalette::HighlightedText, QColor(0x70, 0x70, 0x70));
            pal.setColor(QPalette::Disabled, QPalette::Text, QColor(0x88, 0x88, 0x88));
        }
        QGuiApplication::setPalette(pal);
    }

    bool m_followSystem = true;
    bool m_darkMode = false;
};

namespace {
int runHeadlessSelfTest(QGuiApplication &app, const QString &wasmPath)
{
    SimViewportItem sim;
    LanManager lan;
    UsbFlasher usb;
    ThemeController theme;

    // 1. Check USB port enumeration + Wi-Fi scan JSON parsing cleanly.
    usb.refreshPorts();
    std::cout << "[qt-test] USB ports scanned: " << usb.ports().size() << "\n";
    if (!usb.ingestWifiScanLine(QStringLiteral(
            R"(CONSOLE_OK WIFI_SCAN [{"ssid":"Lab_2.4G","rssi":-42,"auth":true},{"ssid":"Guest_Open","rssi":-67,"auth":false}])"))) {
        std::cerr << "[qt-test] FAIL: WIFI_SCAN JSON ingest failed\n";
        return 1;
    }
    if (usb.wifiNetworks().size() != 2 ||
        usb.wifiNetworks().first().toMap().value(QStringLiteral("ssid")).toString() != QStringLiteral("Lab_2.4G")) {
        std::cerr << "[qt-test] FAIL: parsed wifiNetworks list mismatch\n";
        return 1;
    }
    std::cout << "[qt-test] WIFI_SCAN parse OK (" << usb.wifiNetworks().size() << " networks)\n";

    // 2. Check LAN discovery JSON beacon ingestion + auth_required + wifi_ssid fields.
    const QByteArray sampleBeacon =
        R"({"proto":"wasmz-runtime/1","id":"AABBCCDDEEFF","name":"esp32-lab","chip":"esp32s3","ip":"192.168.1.88","ap_mode":false,"wifi_ssid":"Lab_2.4G","configured_ssid":"Lab_2.4G","http_port":8080,"auth_required":true,"active_app":"@sysmon_rust.wasm","running":true,"heap_free":198000,"psram_free":7800000,"uptime_s":42,"last_error":"","runtime_ver":"0.2.0"})";
    if (!lan.ingestBeaconJson(sampleBeacon, QStringLiteral("192.168.1.88"))) {
        std::cerr << "[qt-test] FAIL: beacon ingest rejected valid JSON\n";
        return 1;
    }
    const QVariantList devs = lan.devices();
    if (devs.size() != 1 ||
        devs.first().toMap().value(QStringLiteral("authRequired")).toBool() != true ||
        lan.selectedWifiSsid() != QStringLiteral("Lab_2.4G")) {
        std::cerr << "[qt-test] FAIL: parsed LAN device list mismatch\n";
        return 1;
    }
    std::cout << "[qt-test] LAN beacon parse OK (name="
              << devs.first().toMap().value(QStringLiteral("name")).toString().toStdString()
              << ", wifi=" << lan.selectedWifiSsid().toStdString()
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
    const qint64 peakLinear = sim.peakLinearBytes();
    const bool hasSample = sim.hasRuntimeMemSample();
    sim.stopSim();

    std::cout << "[qt-test] SimViewport eventsDispatched=" << ev
              << ", hasRenderedContent=" << (rendered ? "true" : "false")
              << ", peakLinearBytes=" << peakLinear << "\n";

    if (ev < 2 || !rendered || !hasSample || peakLinear <= 0) {
        std::cerr << "[qt-test] FAIL: Simulator did not dispatch >=2 events, render pixels, or sample linear memory\n";
        return 1;
    }

    // 3b. Check pre-push PSRAM budget & OOM assessment (ok / warn / oom / invalid).
    const QVariantMap fitOk = lan.assessWasmFit(wasmPath, peakLinear);
    const QVariantMap fitWarn = lan.assessWasmFit(wasmPath, 7LL * 1024LL * 1024LL);
    const QVariantMap fitOom = lan.assessWasmFit(wasmPath, 8LL * 1024LL * 1024LL);
    const QVariantMap fitBad = lan.assessWasmFit(QStringLiteral("/nonexistent/invalid.wasm"), 0);
    if (!fitOk.value(QStringLiteral("valid")).toBool() ||
        fitOk.value(QStringLiteral("status")).toString() != QStringLiteral("ok") ||
        fitWarn.value(QStringLiteral("status")).toString() != QStringLiteral("warn") ||
        fitOom.value(QStringLiteral("status")).toString() != QStringLiteral("oom") ||
        fitBad.value(QStringLiteral("valid")).toBool()) {
        std::cerr << "[qt-test] FAIL: assessWasmFit mismatch (ok="
                  << fitOk.value(QStringLiteral("status")).toString().toStdString()
                  << ", warn=" << fitWarn.value(QStringLiteral("status")).toString().toStdString()
                  << ", oom=" << fitOom.value(QStringLiteral("status")).toString().toStdString() << ")\n";
        return 1;
    }
    std::cout << "[qt-test] PSRAM estimator OK ("
              << fitOk.value(QStringLiteral("summary")).toString().toStdString() << ")\n";

    // 4. Verify Main.qml compiles and instantiates cleanly with FluentWinUI3 bindings.
    if (!theme.followSystem()) {
        std::cerr << "[qt-test] FAIL: ThemeController should default to followSystem=true\n";
        return 1;
    }
    QQmlApplicationEngine qmlEngine;
    qmlEngine.addImageProvider(QStringLiteral("fluent"), new FluentIconProvider());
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
    QCommandLineOption darkOpt(QStringLiteral("dark"),
                               QStringLiteral("Start in FluentWinUI3 Dark theme."));
    QCommandLineOption wasmOpt(QStringLiteral("wasm"),
                               QStringLiteral("Wasm module path for snapshot."),
                               QStringLiteral("wasm_path"));
    parser.addOption(headlessOpt);
    parser.addOption(snapshotOpt);
    parser.addOption(pageOpt);
    parser.addOption(lightOpt);
    parser.addOption(darkOpt);
    parser.addOption(wasmOpt);
    parser.process(app);

    if (parser.isSet(lightOpt)) {
        theme.setDarkMode(false);
    } else if (parser.isSet(darkOpt)) {
        theme.setDarkMode(true);
    }

    if (parser.isSet(headlessOpt)) {
        return runHeadlessSelfTest(app, parser.value(headlessOpt));
    }

    qmlRegisterType<SimViewportItem>("WasmzStudio", 1, 0, "SimViewport");

    UsbFlasher usbFlasher;
    LanManager lanManager;

    QQmlApplicationEngine engine;
    engine.addImageProvider(QStringLiteral("fluent"), new FluentIconProvider());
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
        if (parser.value(pageOpt).toInt() == 2) {
            usbFlasher.ingestWifiScanLine(QStringLiteral(
                R"(CONSOLE_OK WIFI_SCAN [{"ssid":"Studio_2.4G","rssi":-44,"auth":true},{"ssid":"IoT_Guest","rssi":-65,"auth":false}])"));
        }
        if (auto *sim = win->findChild<SimViewportItem *>()) {
            const QString simWasm = parser.isSet(wasmOpt)
                ? parser.value(wasmOpt)
                : QStringLiteral("zig-out/esp32s3/sysmon_rust.wasm");
            sim->loadAndStart(simWasm);
        }
        QElapsedTimer t;
        t.start();
        const int waitMs = parser.isSet(wasmOpt) ? 4500 : 1200;
        while (t.elapsed() < waitMs) {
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
