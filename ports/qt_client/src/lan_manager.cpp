#include "lan_manager.h"

#include <QDateTime>
#include <QFile>
#include <QFileInfo>
#include <QHostAddress>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QNetworkInterface>
#include <QNetworkReply>
#include <QNetworkRequest>
#include <QUrl>
#include <QUrlQuery>

namespace {
constexpr quint16 kDiscoverPort = 37800;
constexpr const char *kMcastIp = "239.255.77.88";
constexpr const char *kProbeMagic = "WASMZ_DISCOVER_V1";
} // namespace

LanManager::LanManager(QObject *parent)
    : QObject(parent) {
    m_probeSock.bind(QHostAddress::AnyIPv4, 0, QUdpSocket::ShareAddress | QUdpSocket::ReuseAddressHint);
    connect(&m_probeSock, &QUdpSocket::readyRead, this, &LanManager::onUdpReadyRead);

    if (m_listenSock.bind(QHostAddress::AnyIPv4, kDiscoverPort, QUdpSocket::ShareAddress | QUdpSocket::ReuseAddressHint)) {
        m_listenSock.joinMulticastGroup(QHostAddress(QString::fromLatin1(kMcastIp)));
        connect(&m_listenSock, &QUdpSocket::readyRead, this, &LanManager::onUdpReadyRead);
    }

    connect(&m_discoverTimer, &QTimer::timeout, this, &LanManager::discoverNow);
    m_discoverTimer.start(3500);

    connect(&m_pruneTimer, &QTimer::timeout, this, &LanManager::pruneStaleDevices);
    m_pruneTimer.start(4000);

    QTimer::singleShot(150, this, &LanManager::discoverNow);
}

void LanManager::setSelectedIp(const QString &ip) {
    const QString trimmed = ip.trimmed();
    if (m_selectedIp != trimmed) {
        m_selectedIp = trimmed;
        emit selectedChanged();
        emit selectedDeviceStatsChanged();
    }
}

qint64 LanManager::selectedPsramFree() const {
    if (m_selectedIp.isEmpty()) return 0;
    for (const QVariant &v : m_devices) {
        const QVariantMap m = v.toMap();
        if (m.value(QStringLiteral("ip")).toString() == m_selectedIp) {
            return m.value(QStringLiteral("psramFree")).toLongLong();
        }
    }
    return 0;
}

QString LanManager::selectedWifiSsid() const {
    if (m_selectedIp.isEmpty()) return QString();
    for (const QVariant &v : m_devices) {
        const QVariantMap m = v.toMap();
        if (m.value(QStringLiteral("ip")).toString() == m_selectedIp) {
            return m.value(QStringLiteral("wifiSsid")).toString();
        }
    }
    return QString();
}

bool LanManager::selectedApMode() const {
    if (m_selectedIp.isEmpty()) return false;
    for (const QVariant &v : m_devices) {
        const QVariantMap m = v.toMap();
        if (m.value(QStringLiteral("ip")).toString() == m_selectedIp) {
            return m.value(QStringLiteral("apMode")).toBool();
        }
    }
    return false;
}

void LanManager::setSelectedPort(int port) {
    if (port > 0 && m_selectedPort != port) {
        m_selectedPort = port;
        emit selectedChanged();
    }
}

void LanManager::setAuthToken(const QString &token) {
    if (m_authToken != token) {
        m_authToken = token;
        emit selectedChanged();
    }
}

void LanManager::discoverNow() {
    const QByteArray pkt(kProbeMagic);
    m_probeSock.writeDatagram(pkt, QHostAddress::Broadcast, kDiscoverPort);
    m_probeSock.writeDatagram(pkt, QHostAddress(QString::fromLatin1(kMcastIp)), kDiscoverPort);

    for (const QNetworkInterface &iface : QNetworkInterface::allInterfaces()) {
        if (!(iface.flags() & QNetworkInterface::IsUp) ||
            (iface.flags() & QNetworkInterface::IsLoopBack)) {
            continue;
        }
        for (const QNetworkAddressEntry &entry : iface.addressEntries()) {
            if (entry.ip().protocol() == QAbstractSocket::IPv4Protocol && !entry.broadcast().isNull()) {
                m_probeSock.writeDatagram(pkt, entry.broadcast(), kDiscoverPort);
            }
        }
    }
}

void LanManager::selectDevice(const QString &ip, int port) {
    setSelectedIp(ip);
    setSelectedPort(port);
    setStatus(QStringLiteral("Selected %1:%2").arg(ip).arg(port));
    refreshApps();
    fetchLogs();
}

void LanManager::probeIp(const QString &ip, int port) {
    const QString cleanIp = ip.trimmed();
    if (cleanIp.isEmpty()) {
        setStatus(QStringLiteral("Enter a target IP"));
        return;
    }
    setSelectedIp(cleanIp);
    setSelectedPort(port > 0 ? port : 8080);

    QUrl u;
    u.setScheme(QStringLiteral("http"));
    u.setHost(cleanIp);
    u.setPort(m_selectedPort);
    u.setPath(QStringLiteral("/api/info"));

    QNetworkRequest req(u);
    req.setTransferTimeout(3000);
    setStatus(QStringLiteral("Probing %1:%2...").arg(cleanIp).arg(m_selectedPort));
    QNetworkReply *reply = m_nam.get(req);
    connect(reply, &QNetworkReply::finished, this, [this, reply, cleanIp]() {
        const QByteArray body = reply->readAll();
        const auto err = reply->error();
        const QString errStr = reply->errorString();
        reply->deleteLater();
        if (err != QNetworkReply::NoError) {
            setStatus(QStringLiteral("Probe failed: %1").arg(errStr));
            emit logLine(QStringLiteral("[lan] probe %1 failed: %2").arg(cleanIp, errStr));
            return;
        }
        if (ingestBeaconJson(body, cleanIp)) {
            setStatus(QStringLiteral("Connected to %1:%2").arg(cleanIp).arg(m_selectedPort));
            refreshApps();
            fetchLogs();
        } else {
            setStatus(QStringLiteral("Unexpected response from %1").arg(cleanIp));
        }
    });
}

void LanManager::applyTokenHeader(QNetworkRequest &req) const {
    if (!m_authToken.isEmpty()) {
        req.setRawHeader("X-Wasmz-Token", m_authToken.toUtf8());
    }
}

QUrl LanManager::apiUrl(const QString &path, const QString &query) const {
    QUrl u;
    u.setScheme(QStringLiteral("http"));
    u.setHost(m_selectedIp);
    u.setPort(m_selectedPort);
    u.setPath(path);
    if (!query.isEmpty()) {
        u.setQuery(query);
    }
    return u;
}

void LanManager::refreshApps() {
    if (m_selectedIp.isEmpty()) return;
    QNetworkRequest req(apiUrl(QStringLiteral("/api/apps")));
    req.setTransferTimeout(4000);
    applyTokenHeader(req);

    QNetworkReply *reply = m_nam.get(req);
    connect(reply, &QNetworkReply::finished, this, [this, reply]() {
        const int code = reply->attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt();
        const QByteArray body = reply->readAll();
        const auto err = reply->error();
        const QString errStr = reply->errorString();
        reply->deleteLater();

        if (code == 401) {
            setStatus(QStringLiteral("HTTP 401 Unauthorized — check API Token"));
            emit logLine(QStringLiteral("[lan] /api/apps unauthorized (set matching API Token)"));
            return;
        }
        if (err != QNetworkReply::NoError) {
            setStatus(QStringLiteral("Apps query failed: %1").arg(errStr));
            return;
        }

        const QJsonObject obj = QJsonDocument::fromJson(body).object();
        const QJsonArray arr = obj.value(QStringLiteral("apps")).toArray();
        QVariantList next;
        for (const QJsonValue &v : arr) {
            const QJsonObject a = v.toObject();
            QVariantMap row;
            row.insert(QStringLiteral("name"), a.value(QStringLiteral("name")).toString());
            row.insert(QStringLiteral("builtin"), a.value(QStringLiteral("builtin")).toBool());
            row.insert(QStringLiteral("size"), a.value(QStringLiteral("size")).toInt());
            row.insert(QStringLiteral("active"), a.value(QStringLiteral("active")).toBool());
            next.append(row);
        }
        m_remoteApps = next;
        emit remoteAppsChanged();
        setStatus(QStringLiteral("%1 (%2 apps)").arg(m_selectedIp).arg(next.size()));
    });
}

void LanManager::uploadWasm(const QString &filePath, const QString &remoteName, bool activate) {
    if (m_selectedIp.isEmpty()) {
        setStatus(QStringLiteral("Select an ESP32 device first"));
        return;
    }
    QString cleanPath = filePath;
    if (cleanPath.startsWith(QStringLiteral("file://"))) {
        cleanPath = QUrl(cleanPath).toLocalFile();
    }
    QFile f(cleanPath);
    if (!f.open(QIODevice::ReadOnly)) {
        setStatus(QStringLiteral("Cannot open local file: %1").arg(cleanPath));
        return;
    }
    const QByteArray data = f.readAll();
    if (data.size() < 8 || data.size() > 3 * 1024 * 1024) {
        setStatus(QStringLiteral("Invalid wasm size (%1 bytes, max 3MB)").arg(data.size()));
        return;
    }

    QString targetName = remoteName.trimmed();
    if (targetName.isEmpty()) {
        targetName = QFileInfo(cleanPath).fileName();
    }
    if (!targetName.endsWith(QStringLiteral(".wasm"))) {
        targetName += QStringLiteral(".wasm");
    }

    QUrlQuery q;
    q.addQueryItem(QStringLiteral("name"), targetName);
    q.addQueryItem(QStringLiteral("activate"), activate ? QStringLiteral("1") : QStringLiteral("0"));
    QNetworkRequest req(apiUrl(QStringLiteral("/api/apps/upload"), q.toString(QUrl::FullyEncoded)));
    req.setHeader(QNetworkRequest::ContentTypeHeader, QStringLiteral("application/wasm"));
    req.setTransferTimeout(120000);
    applyTokenHeader(req);

    setBusy(true);
    setStatus(QStringLiteral("Uploading %1 (%2 KB)...").arg(targetName).arg(data.size() / 1024));
    emit logLine(QStringLiteral("[lan] POST http://%1:%2/api/apps/upload?name=%3 (%4 bytes)")
                     .arg(m_selectedIp)
                     .arg(m_selectedPort)
                     .arg(targetName)
                     .arg(data.size()));

    QNetworkReply *reply = m_nam.post(req, data);
    connect(reply, &QNetworkReply::uploadProgress, this, [this, targetName](qint64 sent, qint64 total) {
        if (total > 0) {
            setStatus(QStringLiteral("Uploading %1 (%2 / %3 KB)...").arg(targetName).arg(sent / 1024).arg(total / 1024));
        }
    });
    connect(reply, &QNetworkReply::finished, this, [this, reply, targetName]() {
        setBusy(false);
        const int code = reply->attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt();
        const QByteArray body = reply->readAll();
        const auto err = reply->error();
        const QString errStr = reply->errorString();
        reply->deleteLater();

        if (code == 401) {
            setStatus(QStringLiteral("Upload rejected: HTTP 401 Unauthorized"));
            emit logLine(QStringLiteral("[lan] upload %1 rejected (401)").arg(targetName));
            return;
        }
        if (err != QNetworkReply::NoError || code >= 400) {
            const QString bodyStr = QString::fromUtf8(body).trimmed();
            const QString detail = bodyStr.isEmpty() ? errStr : bodyStr;
            setStatus(QStringLiteral("Upload failed (HTTP %1): %2").arg(code).arg(detail));
            emit logLine(QStringLiteral("[lan] upload error (HTTP %1, netErr=%2): %3")
                             .arg(code)
                             .arg(static_cast<int>(err))
                             .arg(detail));
            return;
        }

        setStatus(QStringLiteral("Hot-swapped -> %1").arg(targetName));
        emit logLine(QStringLiteral("[lan] OTA upload OK: %1").arg(QString::fromUtf8(body).trimmed()));
        refreshApps();
        discoverNow();
        QTimer::singleShot(400, this, &LanManager::fetchLogs);
    });
}

void LanManager::switchApp(const QString &appName) {
    if (m_selectedIp.isEmpty() || appName.isEmpty()) return;
    QUrlQuery q;
    q.addQueryItem(QStringLiteral("name"), appName);
    QNetworkRequest req(apiUrl(QStringLiteral("/api/apps/switch"), q.toString(QUrl::FullyEncoded)));
    req.setTransferTimeout(5000);
    applyTokenHeader(req);

    setBusy(true);
    QNetworkReply *reply = m_nam.post(req, QByteArray());
    connect(reply, &QNetworkReply::finished, this, [this, reply, appName]() {
        setBusy(false);
        const int code = reply->attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt();
        const QByteArray body = reply->readAll();
        reply->deleteLater();
        if (code == 401) {
            setStatus(QStringLiteral("Switch rejected: HTTP 401 Unauthorized"));
            return;
        }
        if (code >= 400 || code == 0) {
            setStatus(QStringLiteral("Switch failed: %1").arg(QString::fromUtf8(body)));
            return;
        }
        setStatus(QStringLiteral("Active app -> %1").arg(appName));
        emit logLine(QStringLiteral("[lan] switched active app to %1").arg(appName));
        refreshApps();
        discoverNow();
        QTimer::singleShot(350, this, &LanManager::fetchLogs);
    });
}

void LanManager::deleteApp(const QString &appName) {
    if (m_selectedIp.isEmpty() || appName.isEmpty()) return;
    QUrlQuery q;
    q.addQueryItem(QStringLiteral("name"), appName);
    QNetworkRequest req(apiUrl(QStringLiteral("/api/apps"), q.toString(QUrl::FullyEncoded)));
    req.setTransferTimeout(5000);
    applyTokenHeader(req);

    QNetworkReply *reply = m_nam.deleteResource(req);
    connect(reply, &QNetworkReply::finished, this, [this, reply, appName]() {
        const int code = reply->attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt();
        const QByteArray body = reply->readAll();
        reply->deleteLater();
        if (code >= 400 || code == 0) {
            setStatus(QStringLiteral("Delete failed (HTTP %1): %2").arg(code).arg(QString::fromUtf8(body)));
            return;
        }
        emit logLine(QStringLiteral("[lan] deleted /wasm/%1").arg(appName));
        refreshApps();
    });
}

void LanManager::stopApp() {
    if (m_selectedIp.isEmpty()) return;
    QNetworkRequest req(apiUrl(QStringLiteral("/api/stop")));
    req.setTransferTimeout(4000);
    applyTokenHeader(req);

    QNetworkReply *reply = m_nam.post(req, QByteArray());
    connect(reply, &QNetworkReply::finished, this, [this, reply]() {
        const int code = reply->attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt();
        reply->deleteLater();
        if (code == 401) {
            setStatus(QStringLiteral("Stop rejected: HTTP 401 Unauthorized"));
            return;
        }
        setStatus(QStringLiteral("Runtime stopped (Idle)"));
        emit logLine(QStringLiteral("[lan] stopped running wasm on %1").arg(m_selectedIp));
        refreshApps();
        discoverNow();
    });
}

void LanManager::fetchLogs() {
    if (m_selectedIp.isEmpty()) return;
    QNetworkRequest req(apiUrl(QStringLiteral("/api/logs")));
    req.setTransferTimeout(4000);
    applyTokenHeader(req);

    QNetworkReply *reply = m_nam.get(req);
    connect(reply, &QNetworkReply::finished, this, [this, reply]() {
        const int code = reply->attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt();
        const QByteArray body = reply->readAll();
        reply->deleteLater();
        if (code == 200) {
            const QString txt = QString::fromUtf8(body);
            if (txt != m_remoteLogs) {
                m_remoteLogs = txt;
                emit remoteLogsChanged();
            }
        }
    });
}

void LanManager::onUdpReadyRead() {
    auto drain = [this](QUdpSocket &sock) {
        while (sock.hasPendingDatagrams()) {
            QByteArray datagram;
            datagram.resize(static_cast<int>(sock.pendingDatagramSize()));
            QHostAddress sender;
            quint16 senderPort = 0;
            sock.readDatagram(datagram.data(), datagram.size(), &sender, &senderPort);
            if (datagram.trimmed() == kProbeMagic) {
                continue;
            }
            ingestBeaconJson(datagram, sender.toString());
        }
    };
    drain(m_probeSock);
    drain(m_listenSock);
}

bool LanManager::ingestBeaconJson(const QByteArray &json, const QString &senderIp) {
    const QJsonDocument doc = QJsonDocument::fromJson(json);
    if (!doc.isObject()) {
        return false;
    }
    const QJsonObject obj = doc.object();
    if (obj.value(QStringLiteral("proto")).toString() != QStringLiteral("wasmz-runtime/1")) {
        return false;
    }

    QString ip = obj.value(QStringLiteral("ip")).toString();
    if (ip.isEmpty() || ip == QStringLiteral("offline") || ip == QStringLiteral("0.0.0.0")) {
        ip = senderIp;
    }
    if (ip.isEmpty()) {
        return false;
    }

    QVariantMap entry;
    entry.insert(QStringLiteral("id"), obj.value(QStringLiteral("id")).toString());
    entry.insert(QStringLiteral("name"), obj.value(QStringLiteral("name")).toString(QStringLiteral("esp32-s3")));
    entry.insert(QStringLiteral("chip"), obj.value(QStringLiteral("chip")).toString(QStringLiteral("esp32s3")));
    entry.insert(QStringLiteral("ip"), ip);
    entry.insert(QStringLiteral("httpPort"), obj.value(QStringLiteral("http_port")).toInt(8080));
    entry.insert(QStringLiteral("apMode"), obj.value(QStringLiteral("ap_mode")).toBool(false));
    entry.insert(QStringLiteral("wifiSsid"), obj.value(QStringLiteral("wifi_ssid")).toString());
    entry.insert(QStringLiteral("configuredSsid"), obj.value(QStringLiteral("configured_ssid")).toString());
    entry.insert(QStringLiteral("authRequired"), obj.value(QStringLiteral("auth_required")).toBool(false));
    entry.insert(QStringLiteral("activeApp"), obj.value(QStringLiteral("active_app")).toString());
    entry.insert(QStringLiteral("running"), obj.value(QStringLiteral("running")).toBool(false));
    entry.insert(QStringLiteral("heapFree"), obj.value(QStringLiteral("heap_free")).toInteger());
    entry.insert(QStringLiteral("psramFree"), obj.value(QStringLiteral("psram_free")).toInteger());
    entry.insert(QStringLiteral("uptimeS"), obj.value(QStringLiteral("uptime_s")).toInteger());
    entry.insert(QStringLiteral("lastError"), obj.value(QStringLiteral("last_error")).toString());
    entry.insert(QStringLiteral("runtimeVer"), obj.value(QStringLiteral("runtime_ver")).toString());
    entry.insert(QStringLiteral("online"), true);
    entry.insert(QStringLiteral("lastSeenMs"), QDateTime::currentMSecsSinceEpoch());

    upsertDevice(entry);
    return true;
}

void LanManager::upsertDevice(const QVariantMap &entry) {
    const QString key = entry.value(QStringLiteral("id")).toString().isEmpty()
        ? entry.value(QStringLiteral("ip")).toString()
        : entry.value(QStringLiteral("id")).toString();

    bool found = false;
    for (int i = 0; i < m_devices.size(); ++i) {
        const QVariantMap cur = m_devices[i].toMap();
        const QString curKey = cur.value(QStringLiteral("id")).toString().isEmpty()
            ? cur.value(QStringLiteral("ip")).toString()
            : cur.value(QStringLiteral("id")).toString();
        if (curKey == key || cur.value(QStringLiteral("ip")).toString() == entry.value(QStringLiteral("ip")).toString()) {
            m_devices[i] = entry;
            found = true;
            break;
        }
    }
    if (!found) {
        m_devices.append(entry);
        emit logLine(QStringLiteral("[lan] discovered %1 (%2) running %3")
                         .arg(entry.value(QStringLiteral("name")).toString(),
                              entry.value(QStringLiteral("ip")).toString(),
                              entry.value(QStringLiteral("activeApp")).toString()));
    }
    emit devicesChanged();
    emit selectedDeviceStatsChanged();

    if (m_selectedIp.isEmpty()) {
        const int port = entry.value(QStringLiteral("httpPort")).toInt();
        selectDevice(entry.value(QStringLiteral("ip")).toString(), port > 0 ? port : 8080);
    }
}

void LanManager::pruneStaleDevices() {
    const qint64 now = QDateTime::currentMSecsSinceEpoch();
    bool changed = false;
    for (int i = 0; i < m_devices.size(); ++i) {
        QVariantMap row = m_devices[i].toMap();
        const qint64 age = now - row.value(QStringLiteral("lastSeenMs")).toLongLong();
        const bool shouldOnline = age < 12000;
        if (row.value(QStringLiteral("online")).toBool() != shouldOnline) {
            row.insert(QStringLiteral("online"), shouldOnline);
            m_devices[i] = row;
            changed = true;
        }
    }
    if (changed) {
        emit devicesChanged();
    }
}

void LanManager::setBusy(bool b) {
    if (m_busy != b) {
        m_busy = b;
        emit busyChanged();
    }
}

void LanManager::setStatus(const QString &s) {
    if (m_statusText != s) {
        m_statusText = s;
        emit statusChanged();
    }
}

namespace {
bool readUleb32(const QByteArray &data, int &pos, quint32 &out) {
    quint64 val = 0;
    int shift = 0;
    while (pos < data.size() && shift < 35) {
        const quint8 b = static_cast<quint8>(data.at(pos++));
        val |= static_cast<quint64>(b & 0x7Fu) << shift;
        if ((b & 0x80u) == 0) {
            if (val > 0xFFFFFFFFULL) return false;
            out = static_cast<quint32>(val);
            return true;
        }
        shift += 7;
    }
    return false;
}

QString fmtMb(qint64 bytes) {
    if (bytes < 1024LL * 1024LL) {
        return QStringLiteral("%1 KB").arg(qMax<qint64>(1, (bytes + 512) / 1024));
    }
    return QStringLiteral("%1 MB").arg(QString::number(static_cast<double>(bytes) / (1024.0 * 1024.0), 'f', 2));
}
} // namespace

QVariantMap LanManager::assessWasmFit(const QString &filePath, qint64 simLinearBytes) const {
    QVariantMap res;
    res.insert(QStringLiteral("valid"), false);
    res.insert(QStringLiteral("status"), QStringLiteral("invalid"));

    QString cleanPath = filePath.trimmed();
    if (cleanPath.startsWith(QStringLiteral("file://"))) {
        cleanPath = QUrl(cleanPath).toLocalFile();
    }
    if (cleanPath.isEmpty()) {
        res.insert(QStringLiteral("summary"), QStringLiteral("未选择 .wasm 文件"));
        return res;
    }

    QFile f(cleanPath);
    if (!f.open(QIODevice::ReadOnly)) {
        res.insert(QStringLiteral("summary"), QStringLiteral("无法读取文件"));
        return res;
    }
    const QByteArray data = f.readAll();
    if (data.size() < 8 ||
        data.at(0) != 0x00 || data.at(1) != 'a' || data.at(2) != 's' || data.at(3) != 'm' ||
        data.at(4) != 0x01 || data.at(5) != 0x00 || data.at(6) != 0x00 || data.at(7) != 0x00) {
        res.insert(QStringLiteral("summary"), QStringLiteral("无效的 WebAssembly 二进制文件"));
        return res;
    }

    quint32 minPages = 0;
    quint32 maxPages = 0;
    bool hasMem = false;
    bool hasMax = false;
    qint64 codeBytes = 0;
    qint64 dataBytes = 0;

    int pos = 8;
    while (pos < data.size()) {
        const quint8 secId = static_cast<quint8>(data.at(pos++));
        quint32 secLen = 0;
        if (!readUleb32(data, pos, secLen) || pos + static_cast<int>(secLen) > data.size()) {
            break;
        }
        const int secEnd = pos + static_cast<int>(secLen);
        if (secId == 5) { // Memory section
            quint32 cnt = 0;
            if (readUleb32(data, pos, cnt) && cnt >= 1 && pos < secEnd) {
                const quint8 flags = static_cast<quint8>(data.at(pos++));
                if (readUleb32(data, pos, minPages)) {
                    hasMem = true;
                    if (flags & 0x01u) {
                        hasMax = readUleb32(data, pos, maxPages);
                    }
                }
            }
        } else if (secId == 10) {
            codeBytes += secLen;
        } else if (secId == 11) {
            dataBytes += secLen;
        }
        pos = secEnd;
    }

    const qint64 fileBytes = data.size();
    const qint64 compiledEstBytes = qMax<qint64>(32768, fileBytes * 65 / 100);
    const qint64 staticLinearBytes = static_cast<qint64>(minPages) * 65536LL;
    const qint64 staticPeakBytes = fileBytes + compiledEstBytes + staticLinearBytes;
    const bool usedRuntimeSample = (simLinearBytes > 0);
    const qint64 runtimePeakBytes = usedRuntimeSample ? (fileBytes + compiledEstBytes + simLinearBytes) : 0;
    const qint64 estimatedPeakBytes = qMax(staticPeakBytes, runtimePeakBytes);

    const qint64 livePsram = selectedPsramFree();
    const bool hasLiveBudget = (livePsram > 0);
    const qint64 devicePsramFree = hasLiveBudget ? livePsram : (7200LL * 1024LL);
    const qint64 safeHeadroom = 1024LL * 1024LL; // TLS + LVGL + Wi-Fi headroom
    const qint64 safeBudgetBytes = qMax<qint64>(0, devicePsramFree - safeHeadroom);

    QString status = QStringLiteral("ok");
    if (fileBytes > 3LL * 1024LL * 1024LL || estimatedPeakBytes > devicePsramFree) {
        status = QStringLiteral("oom");
    } else if (estimatedPeakBytes > safeBudgetBytes || (!usedRuntimeSample && fileBytes >= 512LL * 1024LL)) {
        status = QStringLiteral("warn");
    }

    const QString basis = usedRuntimeSample ? QStringLiteral("桌面实测峰值") : QStringLiteral("静态下界预估");
    const QString budgetNote = hasLiveBudget
        ? QStringLiteral("设备可用 PSRAM %1").arg(fmtMb(devicePsramFree))
        : QStringLiteral("参考 ESP32-S3 PSRAM %1").arg(fmtMb(devicePsramFree));

    QString summary;
    if (status == QStringLiteral("oom")) {
        summary = QStringLiteral("OOM 预警：%1 需 %2 > %3")
                      .arg(basis, fmtMb(estimatedPeakBytes), fmtMb(devicePsramFree));
    } else if (status == QStringLiteral("warn") && !usedRuntimeSample && fileBytes >= 512LL * 1024LL &&
               estimatedPeakBytes <= safeBudgetBytes) {
        summary = QStringLiteral("待实测：%1 %2，文件较大建议先本地运行采样")
                      .arg(basis, fmtMb(estimatedPeakBytes));
    } else if (status == QStringLiteral("warn")) {
        summary = QStringLiteral("余量偏紧：%1 需 %2（%3）")
                      .arg(basis, fmtMb(estimatedPeakBytes), budgetNote);
    } else {
        summary = QStringLiteral("内存安全：%1 约 %2 / %3")
                      .arg(basis, fmtMb(estimatedPeakBytes), fmtMb(devicePsramFree));
    }

    const qint64 effectiveLinear = qMax(staticLinearBytes, simLinearBytes);
    QString detail = QStringLiteral(
        "文件体积：%1（Code %2 / Data %3）\n"
        "编译与元数据估算：约 %4\n"
        "线性内存：初始 %5 页（%6）%7\n"
        "预估总峰值（%8）：%9\n"
        "目标板状态：%10（安全线约 %11，含 ~1 MB TLS/LVGL 余量）")
        .arg(fmtMb(fileBytes),
             fmtMb(codeBytes),
             fmtMb(dataBytes),
             fmtMb(compiledEstBytes),
             hasMem ? QString::number(minPages) : QStringLiteral("0"),
             fmtMb(staticLinearBytes),
             usedRuntimeSample ? QStringLiteral(" → 桌面实测峰值 %1").arg(fmtMb(effectiveLinear)) : QString(),
             basis,
             fmtMb(estimatedPeakBytes),
             budgetNote,
             fmtMb(safeBudgetBytes));

    if (!usedRuntimeSample && minPages >= 16) {
        detail += QStringLiteral("\n提示：尚未在桌面模拟器运行采样，部分运行时（如标准 Go）启动后还会动态扩容数 MB 线性内存。");
    }

    res.insert(QStringLiteral("valid"), true);
    res.insert(QStringLiteral("fileName"), QFileInfo(cleanPath).fileName());
    res.insert(QStringLiteral("source"), usedRuntimeSample ? QStringLiteral("runtime") : QStringLiteral("static"));
    res.insert(QStringLiteral("status"), status);
    res.insert(QStringLiteral("fileBytes"), fileBytes);
    res.insert(QStringLiteral("minPages"), static_cast<int>(minPages));
    res.insert(QStringLiteral("maxPages"), hasMax ? static_cast<int>(maxPages) : -1);
    res.insert(QStringLiteral("staticBytes"), staticPeakBytes);
    res.insert(QStringLiteral("runtimeLinearBytes"), simLinearBytes);
    res.insert(QStringLiteral("estimatedPeakBytes"), estimatedPeakBytes);
    res.insert(QStringLiteral("devicePsramFree"), devicePsramFree);
    res.insert(QStringLiteral("safeBudgetBytes"), safeBudgetBytes);
    res.insert(QStringLiteral("hasLiveDeviceBudget"), hasLiveBudget);
    res.insert(QStringLiteral("summary"), summary);
    res.insert(QStringLiteral("detail"), detail);
    return res;
}
