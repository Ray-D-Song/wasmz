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
    }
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
    if (data.size() < 8 || data.size() > 512 * 1024) {
        setStatus(QStringLiteral("Invalid wasm size (%1 bytes, max 512KB)").arg(data.size()));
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
    req.setTransferTimeout(15000);
    applyTokenHeader(req);

    setBusy(true);
    setStatus(QStringLiteral("Uploading %1 (%2 B)...").arg(targetName).arg(data.size()));
    emit logLine(QStringLiteral("[lan] POST /api/apps/upload?name=%1 (%2 bytes)").arg(targetName).arg(data.size()));

    QNetworkReply *reply = m_nam.post(req, data);
    connect(reply, &QNetworkReply::finished, this, [this, reply, targetName]() {
        setBusy(false);
        const int code = reply->attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt();
        const QByteArray body = reply->readAll();
        const auto err = reply->error();
        reply->deleteLater();

        if (code == 401) {
            setStatus(QStringLiteral("Upload rejected: HTTP 401 Unauthorized"));
            emit logLine(QStringLiteral("[lan] upload %1 rejected (401)").arg(targetName));
            return;
        }
        if (err != QNetworkReply::NoError || code >= 400) {
            setStatus(QStringLiteral("Upload failed (HTTP %1): %2").arg(code).arg(QString::fromUtf8(body)));
            emit logLine(QStringLiteral("[lan] upload error: %1").arg(QString::fromUtf8(body)));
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
