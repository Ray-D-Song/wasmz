#pragma once

#include <QNetworkAccessManager>
#include <QObject>
#include <QTimer>
#include <QUdpSocket>
#include <QVariantList>

class LanManager : public QObject {
    Q_OBJECT
    Q_PROPERTY(QVariantList devices READ devices NOTIFY devicesChanged)
    Q_PROPERTY(QString selectedIp READ selectedIp WRITE setSelectedIp NOTIFY selectedChanged)
    Q_PROPERTY(int selectedPort READ selectedPort WRITE setSelectedPort NOTIFY selectedChanged)
    Q_PROPERTY(QString authToken READ authToken WRITE setAuthToken NOTIFY selectedChanged)
    Q_PROPERTY(QVariantList remoteApps READ remoteApps NOTIFY remoteAppsChanged)
    Q_PROPERTY(QString remoteLogs READ remoteLogs NOTIFY remoteLogsChanged)
    Q_PROPERTY(bool busy READ busy NOTIFY busyChanged)
    Q_PROPERTY(QString statusText READ statusText NOTIFY statusChanged)
    Q_PROPERTY(qint64 selectedPsramFree READ selectedPsramFree NOTIFY selectedDeviceStatsChanged)
    Q_PROPERTY(QString selectedWifiSsid READ selectedWifiSsid NOTIFY selectedDeviceStatsChanged)
    Q_PROPERTY(bool selectedApMode READ selectedApMode NOTIFY selectedDeviceStatsChanged)

public:
    explicit LanManager(QObject *parent = nullptr);
    ~LanManager() override = default;

    QVariantList devices() const { return m_devices; }
    QString selectedIp() const { return m_selectedIp; }
    int selectedPort() const { return m_selectedPort; }
    QString authToken() const { return m_authToken; }
    QVariantList remoteApps() const { return m_remoteApps; }
    QString remoteLogs() const { return m_remoteLogs; }
    bool busy() const { return m_busy; }
    QString statusText() const { return m_statusText; }
    qint64 selectedPsramFree() const;
    QString selectedWifiSsid() const;
    bool selectedApMode() const;

    void setSelectedIp(const QString &ip);
    void setSelectedPort(int port);
    void setAuthToken(const QString &token);

    Q_INVOKABLE void discoverNow();
    Q_INVOKABLE void selectDevice(const QString &ip, int port = 8080);
    Q_INVOKABLE void probeIp(const QString &ip, int port = 8080);
    Q_INVOKABLE void refreshApps();
    Q_INVOKABLE void uploadWasm(const QString &filePath, const QString &remoteName = QString(), bool activate = true);
    Q_INVOKABLE void switchApp(const QString &appName);
    Q_INVOKABLE void deleteApp(const QString &appName);
    Q_INVOKABLE void stopApp();
    Q_INVOKABLE void fetchLogs();

    // Pre-push ESP32-S3 PSRAM budget assessment (static header + optional simulator sample).
    Q_INVOKABLE QVariantMap assessWasmFit(const QString &filePath, qint64 simLinearBytes = 0) const;

    // Also exposed for automated self-testing of discovery JSON parsing.
    Q_INVOKABLE bool ingestBeaconJson(const QByteArray &json, const QString &senderIp = QString());

signals:
    void devicesChanged();
    void selectedChanged();
    void selectedDeviceStatsChanged();
    void remoteAppsChanged();
    void remoteLogsChanged();
    void busyChanged();
    void statusChanged();
    void logLine(const QString &line);

private slots:
    void onUdpReadyRead();
    void pruneStaleDevices();

private:
    void applyTokenHeader(QNetworkRequest &req) const;
    void setBusy(bool b);
    void setStatus(const QString &s);
    QUrl apiUrl(const QString &path, const QString &query = QString()) const;
    void upsertDevice(const QVariantMap &entry);

    QUdpSocket m_probeSock;
    QUdpSocket m_listenSock;
    QNetworkAccessManager m_nam;
    QTimer m_discoverTimer;
    QTimer m_pruneTimer;

    QVariantList m_devices;
    QString m_selectedIp;
    int m_selectedPort = 8080;
    QString m_authToken;
    QVariantList m_remoteApps;
    QString m_remoteLogs;
    bool m_busy = false;
    QString m_statusText = QStringLiteral("Scanning LAN...");
};
