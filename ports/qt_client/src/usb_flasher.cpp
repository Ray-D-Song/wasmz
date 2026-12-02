#include "usb_flasher.h"

#include <QCoreApplication>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QRegularExpression>
#include <QSerialPortInfo>
#include <QSettings>
#include <QStandardPaths>

namespace {
QString escapeConsoleArg(QString s) {
    s.replace(QLatin1Char('\\'), QStringLiteral("\\\\"));
    s.replace(QLatin1Char('"'), QStringLiteral("\\\""));
    return s;
}
} // namespace

UsbFlasher::UsbFlasher(QObject *parent)
    : QObject(parent)
    , m_defaultBundleDir(findDefaultBundleDir()) {
    QSettings cfg;
    m_savedWifiSsid = cfg.value(QStringLiteral("wifi/lastSsid")).toString();
    m_savedWifiPass = cfg.value(QStringLiteral("wifi/lastPass")).toString();
    m_autoRestoreWifi = cfg.value(QStringLiteral("wifi/autoRestore"), true).toBool();

    m_proc.setProcessChannelMode(QProcess::MergedChannels);
    connect(&m_serial, &QSerialPort::readyRead, this, &UsbFlasher::onSerialReadyRead);
    connect(&m_serial, &QSerialPort::errorOccurred, this, [this](QSerialPort::SerialPortError err) {
        if (err != QSerialPort::NoError && err != QSerialPort::TimeoutError) {
            emit logLine(QStringLiteral("[usb] serial error: %1").arg(m_serial.errorString()));
        }
    });
    connect(&m_proc, &QProcess::readyReadStandardOutput, this, &UsbFlasher::onProcessReadyRead);
    connect(&m_proc, qOverload<int, QProcess::ExitStatus>(&QProcess::finished),
            this, &UsbFlasher::onProcessFinished);

    connect(&m_refreshTimer, &QTimer::timeout, this, &UsbFlasher::refreshPorts);
    m_refreshTimer.start(3000);
    refreshPorts();

    m_wifiScanTimeout.setSingleShot(true);
    connect(&m_wifiScanTimeout, &QTimer::timeout, this, [this]() {
        if (m_scanningWifi) {
            setScanningWifi(false);
            emit logLine(QStringLiteral("[usb] WIFI_SCAN timeout"));
            loadHostWifiFallback();
        }
    });
    QTimer::singleShot(150, this, &UsbFlasher::loadHostWifiFallback);
}

UsbFlasher::~UsbFlasher() {
    cancelFlash();
    closeMonitor();
}

QString UsbFlasher::findDefaultBundleDir() const {
    const QStringList candidates = {
        QDir::currentPath() + QStringLiteral("/zig-out/esp32s3/runtime-bundle"),
        QCoreApplication::applicationDirPath() + QStringLiteral("/../../../zig-out/esp32s3/runtime-bundle"),
        QCoreApplication::applicationDirPath() + QStringLiteral("/../../zig-out/esp32s3/runtime-bundle"),
        QDir::homePath() + QStringLiteral("/codebase/wasmz/zig-out/esp32s3/runtime-bundle"),
    };
    for (const QString &cand : candidates) {
        const QString clean = QDir::cleanPath(cand);
        if (QFileInfo::exists(clean + QStringLiteral("/wasmz_esp32s3.bin"))) {
            return clean;
        }
    }
    return QDir::cleanPath(candidates.first());
}

void UsbFlasher::refreshPorts() {
    QVariantList next;
    const auto infos = QSerialPortInfo::availablePorts();
    for (const QSerialPortInfo &info : infos) {
        const QString name = info.portName();
#ifdef Q_OS_MACOS
        if (name.startsWith(QStringLiteral("tty.")) && !name.contains(QStringLiteral("usb"), Qt::CaseInsensitive)) {
            continue;
        }
        if (name.startsWith(QStringLiteral("tty."))) {
            // Prefer /dev/cu.* on macOS to avoid DCD blocking.
            continue;
        }
#endif
        const QString devPath = info.systemLocation().isEmpty() ? name : info.systemLocation();
        const bool isEsp = (info.vendorIdentifier() == 0x303a) ||
                           info.description().contains(QStringLiteral("JTAG"), Qt::CaseInsensitive) ||
                           info.description().contains(QStringLiteral("USB"), Qt::CaseInsensitive) ||
                           name.contains(QStringLiteral("usbmodem"), Qt::CaseInsensitive) ||
                           name.contains(QStringLiteral("usbserial"), Qt::CaseInsensitive) ||
                           name.contains(QStringLiteral("ttyACM"), Qt::CaseInsensitive) ||
                           name.contains(QStringLiteral("ttyUSB"), Qt::CaseInsensitive);
        QString label = devPath;
        if (!info.description().isEmpty()) {
            label += QStringLiteral(" — ") + info.description();
        }
        if (info.hasVendorIdentifier() && info.hasProductIdentifier()) {
            label += QStringLiteral(" (%1:%2)")
                         .arg(info.vendorIdentifier(), 4, 16, QLatin1Char('0'))
                         .arg(info.productIdentifier(), 4, 16, QLatin1Char('0'));
        }
        QVariantMap row;
        row.insert(QStringLiteral("port"), devPath);
        row.insert(QStringLiteral("label"), label);
        row.insert(QStringLiteral("isEsp"), isEsp);
        next.append(row);
    }

    if (next != m_ports) {
        m_ports = next;
        emit portsChanged();
    }
}

QString UsbFlasher::findEsptoolProgram(QStringList &baseArgs) const {
    baseArgs.clear();
    const QString envPy = qEnvironmentVariable("WASMKIT_ESPTOOL_PYTHON");
    if (!envPy.isEmpty() && QFileInfo::exists(envPy)) {
        baseArgs << QStringLiteral("-m") << QStringLiteral("esptool");
        return envPy;
    }

    const QDir pyEnvRoot(QDir::homePath() + QStringLiteral("/.espressif/python_env"));
    if (pyEnvRoot.exists()) {
        const QStringList envs = pyEnvRoot.entryList(QDir::Dirs | QDir::NoDotAndDotDot);
        for (const QString &e : envs) {
            const QString py = pyEnvRoot.filePath(e + QStringLiteral("/bin/python"));
            if (QFileInfo::exists(py)) {
                baseArgs << QStringLiteral("-m") << QStringLiteral("esptool");
                return py;
            }
        }
    }

    const QString esptoolBin = QStandardPaths::findExecutable(QStringLiteral("esptool.py"));
    if (!esptoolBin.isEmpty()) {
        return esptoolBin;
    }

    const QString py3 = QStandardPaths::findExecutable(QStringLiteral("python3"));
    if (!py3.isEmpty()) {
        baseArgs << QStringLiteral("-m") << QStringLiteral("esptool");
        return py3;
    }
    return {};
}

void UsbFlasher::flashBundle(const QString &portName, const QString &bundleDir) {
    if (m_busy) {
        emit logLine(QStringLiteral("[usb] flash already in progress"));
        return;
    }
    if (portName.isEmpty()) {
        setStatus(QStringLiteral("Select a USB serial port"));
        emit flashFinished(false, QStringLiteral("No serial port selected"));
        return;
    }

    const QString dirPath = bundleDir.isEmpty() ? m_defaultBundleDir : bundleDir;
    QDir dir(dirPath);
    if (!dir.exists()) {
        setStatus(QStringLiteral("Bundle folder missing"));
        emit flashFinished(false, QStringLiteral("Bundle directory not found: ") + dirPath);
        return;
    }

    QString baud = QStringLiteral("460800");
    QString flashMode = QStringLiteral("dio");
    QString flashFreq = QStringLiteral("80m");
    QString flashSize = QStringLiteral("16MB");
    QList<QPair<QString, QString>> segments;

    QFile manifestFile(dir.filePath(QStringLiteral("manifest.json")));
    if (manifestFile.open(QIODevice::ReadOnly)) {
        const QJsonObject obj = QJsonDocument::fromJson(manifestFile.readAll()).object();
        if (obj.contains(QStringLiteral("baud"))) baud = QString::number(obj.value(QStringLiteral("baud")).toInt(460800));
        if (obj.contains(QStringLiteral("flash_mode"))) flashMode = obj.value(QStringLiteral("flash_mode")).toString(flashMode);
        if (obj.contains(QStringLiteral("flash_freq"))) flashFreq = obj.value(QStringLiteral("flash_freq")).toString(flashFreq);
        if (obj.contains(QStringLiteral("flash_size"))) flashSize = obj.value(QStringLiteral("flash_size")).toString(flashSize);
        const QJsonArray segs = obj.value(QStringLiteral("segments")).toArray();
        for (const QJsonValue &v : segs) {
            const QJsonObject s = v.toObject();
            segments.append({s.value(QStringLiteral("offset")).toString(), s.value(QStringLiteral("file")).toString()});
        }
    }
    if (segments.isEmpty()) {
        segments = {
            {QStringLiteral("0x0"), QStringLiteral("bootloader.bin")},
            {QStringLiteral("0x8000"), QStringLiteral("partition-table.bin")},
            {QStringLiteral("0x10000"), QStringLiteral("wasmz_esp32s3.bin")},
        };
    }

    QStringList esptoolArgs;
    const QString prog = findEsptoolProgram(esptoolArgs);
    if (prog.isEmpty()) {
        setStatus(QStringLiteral("esptool not found"));
        emit flashFinished(false, QStringLiteral("Could not locate ESP-IDF python esptool"));
        return;
    }

    esptoolArgs << QStringLiteral("--chip") << QStringLiteral("esp32s3")
                << QStringLiteral("--port") << portName
                << QStringLiteral("--baud") << baud
                << QStringLiteral("--before") << QStringLiteral("default_reset")
                << QStringLiteral("--after") << QStringLiteral("hard_reset")
                << QStringLiteral("write_flash")
                << QStringLiteral("-z")
                << QStringLiteral("--flash_mode") << flashMode
                << QStringLiteral("--flash_freq") << flashFreq
                << QStringLiteral("--flash_size") << flashSize;

    for (const auto &seg : segments) {
        const QString fullPath = dir.filePath(seg.second);
        if (!QFileInfo::exists(fullPath)) {
            setStatus(QStringLiteral("Missing ") + seg.second);
            emit flashFinished(false, QStringLiteral("Missing firmware segment: ") + fullPath);
            return;
        }
        esptoolArgs << seg.first << fullPath;
    }

    m_reopenAfterFlash = true;
    m_pendingWifiRestore = m_autoRestoreWifi && !m_savedWifiSsid.isEmpty();
    if (m_serial.isOpen()) {
        closeMonitor();
    }

    m_flashPort = portName;
    m_busy = true;
    emit busyChanged();
    setProgress(2);
    setStatus(QStringLiteral("Flashing esp32-wasm-runtime..."));
    emit logLine(QStringLiteral("[usb] $ %1 %2").arg(prog, esptoolArgs.join(QLatin1Char(' '))));

    m_proc.start(prog, esptoolArgs);
    if (!m_proc.waitForStarted(3000)) {
        m_busy = false;
        emit busyChanged();
        setStatus(QStringLiteral("Failed to start esptool"));
        emit flashFinished(false, m_proc.errorString());
    }
}

void UsbFlasher::cancelFlash() {
    if (m_proc.state() != QProcess::NotRunning) {
        m_proc.kill();
        m_proc.waitForFinished(1500);
    }
}

bool UsbFlasher::openMonitor(const QString &portName, int baud) {
    if (m_busy) {
        emit logLine(QStringLiteral("[usb] cannot open monitor while flashing"));
        return false;
    }
    if (portName.isEmpty()) {
        return false;
    }
    closeMonitor();

    m_serial.setPortName(portName);
    m_serial.setBaudRate(baud);
    m_serial.setDataBits(QSerialPort::Data8);
    m_serial.setParity(QSerialPort::NoParity);
    m_serial.setStopBits(QSerialPort::OneStop);
    m_serial.setFlowControl(QSerialPort::NoFlowControl);

    if (!m_serial.open(QIODevice::ReadWrite)) {
        setStatus(QStringLiteral("Open failed: ") + m_serial.errorString());
        emit logLine(QStringLiteral("[usb] open %1 failed: %2").arg(portName, m_serial.errorString()));
        return false;
    }

    m_activePort = portName;
    m_serial.setDataTerminalReady(false);
    m_serial.setRequestToSend(false);
    setStatus(QStringLiteral("Serial connected: ") + portName);
    emit logLine(QStringLiteral("[usb] serial monitor connected to %1 @ %2").arg(portName).arg(baud));
    emit serialStateChanged();

    sendSerialCommand(QStringLiteral("DEV_INFO"));
    QTimer::singleShot(350, this, &UsbFlasher::scanWifi);
    QTimer::singleShot(2500, this, [this]() {
        if (m_serial.isOpen() && m_deviceWifiSsid.isEmpty() && !m_deviceApMode) {
            sendSerialCommand(QStringLiteral("DEV_INFO"));
        }
    });
    return true;
}

void UsbFlasher::scanWifi() {
    if (m_serial.isOpen()) {
        setScanningWifi(true);
        m_wifiScanTimeout.start(6500);
        emit logLine(QStringLiteral("[usb] scanning 2.4GHz Wi-Fi via ESP32..."));
        sendSerialCommand(QStringLiteral("WIFI_SCAN"));
    } else {
        loadHostWifiFallback();
        emit logLine(QStringLiteral("[usb] serial closed; loaded host known Wi-Fi list"));
    }
}

void UsbFlasher::loadHostWifiFallback() {
#ifdef Q_OS_MACOS
    const QString netsetup = QStandardPaths::findExecutable(QStringLiteral("networksetup"));
    if (netsetup.isEmpty()) return;

    auto *p = new QProcess(this);
    connect(p, qOverload<int, QProcess::ExitStatus>(&QProcess::finished), this, [this, p](int, QProcess::ExitStatus) {
        p->deleteLater();
        if (!m_wifiNetworks.isEmpty()) return;

        const QString out = QString::fromUtf8(p->readAllStandardOutput());
        const QStringList lines = out.split(QLatin1Char('\n'), Qt::SkipEmptyParts);
        QVariantList next;
        for (int i = 0; i < lines.size() && next.size() < 20; ++i) {
            const QString s = lines[i].trimmed();
            if (s.isEmpty() || s.startsWith(QStringLiteral("Preferred networks")) || s.startsWith(QStringLiteral("There are no"))) {
                continue;
            }
            QVariantMap row;
            row.insert(QStringLiteral("ssid"), s);
            row.insert(QStringLiteral("rssi"), 0);
            row.insert(QStringLiteral("auth"), true);
            row.insert(QStringLiteral("source"), QStringLiteral("macOS"));
            next.append(row);
        }
        if (!next.isEmpty()) {
            m_wifiNetworks = next;
            emit wifiNetworksChanged();
        }
    });
    p->start(netsetup, {QStringLiteral("-listpreferredwirelessnetworks"), QStringLiteral("en0")});
#endif
}

bool UsbFlasher::ingestWifiScanLine(const QString &line) {
    static const QString prefix = QStringLiteral("CONSOLE_OK WIFI_SCAN ");
    if (!line.startsWith(prefix)) {
        return false;
    }
    m_wifiScanTimeout.stop();
    setScanningWifi(false);

    const QByteArray jsonBytes = line.mid(prefix.size()).trimmed().toUtf8();
    const QJsonDocument doc = QJsonDocument::fromJson(jsonBytes);
    if (!doc.isArray()) {
        return false;
    }

    const QJsonArray arr = doc.array();
    QVariantList next;
    for (const QJsonValue &v : arr) {
        const QJsonObject o = v.toObject();
        const QString ssid = o.value(QStringLiteral("ssid")).toString();
        if (ssid.isEmpty()) continue;
        QVariantMap row;
        row.insert(QStringLiteral("ssid"), ssid);
        row.insert(QStringLiteral("rssi"), o.value(QStringLiteral("rssi")).toInt(-70));
        row.insert(QStringLiteral("auth"), o.value(QStringLiteral("auth")).toBool(true));
        row.insert(QStringLiteral("source"), QStringLiteral("ESP32"));
        next.append(row);
    }

    m_wifiNetworks = next;
    emit wifiNetworksChanged();
    emit logLine(QStringLiteral("[usb] ESP32 found %1 2.4GHz Wi-Fi network(s)").arg(next.size()));
    return true;
}

void UsbFlasher::setScanningWifi(bool scanning) {
    if (m_scanningWifi != scanning) {
        m_scanningWifi = scanning;
        emit wifiScanStateChanged();
    }
}

void UsbFlasher::closeMonitor() {
    if (m_serial.isOpen()) {
        m_serial.close();
        emit logLine(QStringLiteral("[usb] serial monitor closed"));
    }
    m_serialBuf.clear();
    if (!m_activePort.isEmpty()) {
        m_activePort.clear();
        emit serialStateChanged();
    }
}

void UsbFlasher::sendSerialCommand(const QString &cmd) {
    if (!m_serial.isOpen()) {
        emit logLine(QStringLiteral("[usb] serial monitor is not open"));
        return;
    }
    const QByteArray payload = cmd.trimmed().toUtf8() + "\n";
    m_serial.write(payload);
    m_serial.flush();
}

void UsbFlasher::setAutoRestoreWifi(bool enabled) {
    if (m_autoRestoreWifi != enabled) {
        m_autoRestoreWifi = enabled;
        QSettings cfg;
        cfg.setValue(QStringLiteral("wifi/autoRestore"), enabled);
        emit savedWifiChanged();
    }
}

void UsbFlasher::clearSavedWifi() {
    m_savedWifiSsid.clear();
    m_savedWifiPass.clear();
    m_pendingWifiRestore = false;
    QSettings cfg;
    cfg.remove(QStringLiteral("wifi/lastSsid"));
    cfg.remove(QStringLiteral("wifi/lastPass"));
    emit savedWifiChanged();
    emit logLine(QStringLiteral("[usb] cleared saved Wi-Fi credentials"));
}

bool UsbFlasher::ingestDeviceInfoLine(const QString &line) {
    static const QString prefix = QStringLiteral("CONSOLE_INFO ");
    if (!line.startsWith(prefix)) {
        return false;
    }
    const QJsonDocument doc = QJsonDocument::fromJson(line.mid(prefix.size()).trimmed().toUtf8());
    if (!doc.isObject()) {
        return false;
    }
    const QJsonObject obj = doc.object();
    const bool apMode = obj.value(QStringLiteral("ap_mode")).toBool(false);
    const QString ip = obj.value(QStringLiteral("ip")).toString();
    const QString activeSsid = obj.value(QStringLiteral("wifi_ssid")).toString();
    const QString configuredSsid = obj.value(QStringLiteral("configured_ssid")).toString();

    m_deviceApMode = apMode;
    m_deviceIp = ip;
    m_deviceWifiSsid = apMode ? QString() : (!activeSsid.isEmpty() ? activeSsid : configuredSsid);
    emit deviceInfoUpdated();

    if (!m_deviceWifiSsid.isEmpty()) {
        m_pendingWifiRestore = false;
        if (m_savedWifiSsid.isEmpty()) {
            m_savedWifiSsid = m_deviceWifiSsid;
            QSettings cfg;
            cfg.setValue(QStringLiteral("wifi/lastSsid"), m_savedWifiSsid);
            emit savedWifiChanged();
        }
    } else if (m_pendingWifiRestore && apMode && configuredSsid.isEmpty() && !m_savedWifiSsid.isEmpty()) {
        m_pendingWifiRestore = false;
        emit logLine(QStringLiteral("[usb] device has empty Wi-Fi NVS after flash; restoring '%1'...")
                         .arg(m_savedWifiSsid));
        provisionWifi(m_savedWifiSsid, m_savedWifiPass);
    }
    return true;
}

void UsbFlasher::provisionWifi(const QString &ssid, const QString &password) {
    const QString cleanSsid = ssid.trimmed();
    if (cleanSsid.isEmpty()) {
        emit logLine(QStringLiteral("[usb] Wi-Fi SSID cannot be empty"));
        return;
    }
    m_pendingWifiRestore = false;
    m_savedWifiSsid = cleanSsid;
    m_savedWifiPass = password;
    {
        QSettings cfg;
        cfg.setValue(QStringLiteral("wifi/lastSsid"), m_savedWifiSsid);
        cfg.setValue(QStringLiteral("wifi/lastPass"), m_savedWifiPass);
    }
    emit savedWifiChanged();

    sendSerialCommand(QStringLiteral("WIFI_SET \"%1\" \"%2\"")
                          .arg(escapeConsoleArg(cleanSsid), escapeConsoleArg(password)));
}

void UsbFlasher::provisionToken(const QString &token) {
    if (token.trimmed().isEmpty()) {
        sendSerialCommand(QStringLiteral("TOKEN_CLEAR"));
    } else {
        sendSerialCommand(QStringLiteral("TOKEN_SET \"%1\"").arg(escapeConsoleArg(token.trimmed())));
    }
}

void UsbFlasher::onSerialReadyRead() {
    m_serialBuf.append(m_serial.readAll());
    int idx = -1;
    while ((idx = m_serialBuf.indexOf('\n')) >= 0) {
        QByteArray raw = m_serialBuf.left(idx);
        m_serialBuf.remove(0, idx + 1);
        if (raw.endsWith('\r')) raw.chop(1);
        const QString line = QString::fromUtf8(raw);
        if (!line.isEmpty()) {
            processSerialLine(line);
        }
    }
}

void UsbFlasher::processSerialLine(const QString &line) {
    if (ingestWifiScanLine(line)) {
        return;
    }
    if (line.startsWith(QStringLiteral("CONSOLE_ERR WIFI_SCAN"))) {
        m_wifiScanTimeout.stop();
        setScanningWifi(false);
    }
    emit logLine(QStringLiteral("[esp32] ") + line);
    if (ingestDeviceInfoLine(line)) {
        return;
    }
    if (line.contains(QStringLiteral("wifi:connected with "))) {
        static const QRegularExpression ssidRe(QStringLiteral("wifi:connected with ([^,]+),"));
        const auto mSsid = ssidRe.match(line);
        if (mSsid.hasMatch()) {
            const QString ssid = mSsid.captured(1).trimmed();
            if (!ssid.isEmpty()) {
                m_deviceWifiSsid = ssid;
                m_deviceApMode = false;
                m_pendingWifiRestore = false;
                emit deviceInfoUpdated();
                if (m_savedWifiSsid.isEmpty()) {
                    m_savedWifiSsid = ssid;
                    QSettings cfg;
                    cfg.setValue(QStringLiteral("wifi/lastSsid"), m_savedWifiSsid);
                    emit savedWifiChanged();
                }
            }
        }
    }
    if (line.contains(QStringLiteral("Wi-Fi STA connected"))) {
        static const QRegularExpression staIpRe(QStringLiteral("IP=([^\\s]+)"));
        const auto mIp = staIpRe.match(line);
        if (mIp.hasMatch()) {
            m_deviceIp = mIp.captured(1);
            m_deviceApMode = false;
            m_pendingWifiRestore = false;
            emit deviceInfoUpdated();
        }
        if (!m_scanningWifi) {
            QTimer::singleShot(250, this, &UsbFlasher::scanWifi);
        }
    } else if (line.contains(QStringLiteral("SoftAP active:"))) {
        m_deviceApMode = true;
        m_deviceWifiSsid.clear();
        m_deviceIp = QStringLiteral("192.168.4.1");
        emit deviceInfoUpdated();
        if (m_pendingWifiRestore && !m_savedWifiSsid.isEmpty()) {
            m_pendingWifiRestore = false;
            emit logLine(QStringLiteral("[usb] restoring saved Wi-Fi '%1' after firmware flash...")
                             .arg(m_savedWifiSsid));
            provisionWifi(m_savedWifiSsid, m_savedWifiPass);
        } else if (!m_scanningWifi) {
            QTimer::singleShot(250, this, &UsbFlasher::scanWifi);
        }
    }
    if (line.startsWith(QStringLiteral("CONSOLE_OK WIFI_STATUS"))) {
        static const QRegularExpression ipRe(QStringLiteral("ip=([^\\s]+)"));
        static const QRegularExpression apRe(QStringLiteral("ap=(\\d)"));
        const auto mIp = ipRe.match(line);
        const auto mAp = apRe.match(line);
        if (mIp.hasMatch()) {
            const QString ip = mIp.captured(1);
            const bool apMode = mAp.hasMatch() && (mAp.captured(1) == QStringLiteral("1"));
            if (!ip.isEmpty() && ip != QStringLiteral("offline")) {
                emit deviceIpProvisioned(ip, apMode);
            }
        }
    }
}

void UsbFlasher::onProcessReadyRead() {
    const QString text = QString::fromUtf8(m_proc.readAllStandardOutput());
    const QStringList lines = text.split(QRegularExpression(QStringLiteral("[\\r\\n]+")), Qt::SkipEmptyParts);
    static const QRegularExpression pctRe(QStringLiteral("\\((\\d{1,3})\\s*%\\)"));
    for (const QString &l : lines) {
        emit logLine(QStringLiteral("[esptool] ") + l);
        const auto m = pctRe.match(l);
        if (m.hasMatch()) {
            const int pct = qBound(5, m.captured(1).toInt(), 99);
            setProgress(pct);
        }
    }
}

void UsbFlasher::onProcessFinished(int exitCode, QProcess::ExitStatus exitStatus) {
    m_busy = false;
    emit busyChanged();

    const bool ok = (exitStatus == QProcess::NormalExit && exitCode == 0);
    setProgress(ok ? 100 : 0);
    setStatus(ok ? QStringLiteral("Flash succeeded (nvs & wasm_store preserved)")
                 : QStringLiteral("Flash failed (code %1)").arg(exitCode));
    emit logLine(QStringLiteral("[usb] %1").arg(m_statusText));
    emit flashFinished(ok, m_statusText);

    if (ok && m_reopenAfterFlash && !m_flashPort.isEmpty()) {
        QTimer::singleShot(1200, this, [this, port = m_flashPort]() {
            openMonitor(port, 115200);
        });
    }
}

void UsbFlasher::setStatus(const QString &text) {
    if (m_statusText != text) {
        m_statusText = text;
        emit statusChanged();
    }
}

void UsbFlasher::setProgress(int value) {
    if (m_progress != value) {
        m_progress = value;
        emit progressChanged();
    }
}
