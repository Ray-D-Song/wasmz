#pragma once

#include <QObject>
#include <QProcess>
#include <QSerialPort>
#include <QTimer>
#include <QVariantList>

class UsbFlasher : public QObject {
    Q_OBJECT
    Q_PROPERTY(QVariantList ports READ ports NOTIFY portsChanged)
    Q_PROPERTY(QVariantList wifiNetworks READ wifiNetworks NOTIFY wifiNetworksChanged)
    Q_PROPERTY(bool scanningWifi READ scanningWifi NOTIFY wifiScanStateChanged)
    Q_PROPERTY(bool connected READ connected NOTIFY serialStateChanged)
    Q_PROPERTY(bool busy READ busy NOTIFY busyChanged)
    Q_PROPERTY(QString statusText READ statusText NOTIFY statusChanged)
    Q_PROPERTY(int progress READ progress NOTIFY progressChanged)
    Q_PROPERTY(QString activePort READ activePort NOTIFY serialStateChanged)
    Q_PROPERTY(QString defaultBundleDir READ defaultBundleDir CONSTANT)
    Q_PROPERTY(QString deviceWifiSsid READ deviceWifiSsid NOTIFY deviceInfoUpdated)
    Q_PROPERTY(QString deviceIp READ deviceIp NOTIFY deviceInfoUpdated)
    Q_PROPERTY(bool deviceApMode READ deviceApMode NOTIFY deviceInfoUpdated)
    Q_PROPERTY(QString savedWifiSsid READ savedWifiSsid NOTIFY savedWifiChanged)
    Q_PROPERTY(QString savedWifiPass READ savedWifiPass NOTIFY savedWifiChanged)
    Q_PROPERTY(bool autoRestoreWifi READ autoRestoreWifi WRITE setAutoRestoreWifi NOTIFY savedWifiChanged)

public:
    explicit UsbFlasher(QObject *parent = nullptr);
    ~UsbFlasher() override;

    QVariantList ports() const { return m_ports; }
    QVariantList wifiNetworks() const { return m_wifiNetworks; }
    bool scanningWifi() const { return m_scanningWifi; }
    bool connected() const { return m_serial.isOpen(); }
    bool busy() const { return m_busy; }
    QString statusText() const { return m_statusText; }
    int progress() const { return m_progress; }
    QString activePort() const { return m_activePort; }
    QString defaultBundleDir() const { return m_defaultBundleDir; }
    QString deviceWifiSsid() const { return m_deviceWifiSsid; }
    QString deviceIp() const { return m_deviceIp; }
    bool deviceApMode() const { return m_deviceApMode; }
    QString savedWifiSsid() const { return m_savedWifiSsid; }
    QString savedWifiPass() const { return m_savedWifiPass; }
    bool autoRestoreWifi() const { return m_autoRestoreWifi; }
    void setAutoRestoreWifi(bool enabled);

    Q_INVOKABLE void refreshPorts();
    Q_INVOKABLE void scanWifi();
    Q_INVOKABLE bool ingestWifiScanLine(const QString &line);
    Q_INVOKABLE bool ingestDeviceInfoLine(const QString &line);
    Q_INVOKABLE void flashBundle(const QString &portName, const QString &bundleDir);
    Q_INVOKABLE void cancelFlash();
    Q_INVOKABLE bool openMonitor(const QString &portName, int baud = 115200);
    Q_INVOKABLE void closeMonitor();
    Q_INVOKABLE void sendSerialCommand(const QString &cmd);
    Q_INVOKABLE void provisionWifi(const QString &ssid, const QString &password);
    Q_INVOKABLE void provisionToken(const QString &token);
    Q_INVOKABLE void clearSavedWifi();

signals:
    void portsChanged();
    void wifiNetworksChanged();
    void wifiScanStateChanged();
    void serialStateChanged();
    void busyChanged();
    void statusChanged();
    void progressChanged();
    void deviceInfoUpdated();
    void savedWifiChanged();
    void logLine(const QString &line);
    void flashFinished(bool ok, const QString &message);
    void deviceIpProvisioned(const QString &ip, bool apMode);

private slots:
    void onSerialReadyRead();
    void onProcessReadyRead();
    void onProcessFinished(int exitCode, QProcess::ExitStatus exitStatus);

private:
    QString findEsptoolProgram(QStringList &baseArgs) const;
    QString findDefaultBundleDir() const;
    void loadHostWifiFallback();
    void setScanningWifi(bool scanning);
    void setStatus(const QString &text);
    void setProgress(int value);
    void processSerialLine(const QString &line);

    QVariantList m_ports;
    QVariantList m_wifiNetworks;
    bool m_scanningWifi = false;
    QTimer m_wifiScanTimeout;
    QSerialPort m_serial;
    QByteArray m_serialBuf;
    QProcess m_proc;
    QTimer m_refreshTimer;

    bool m_busy = false;
    bool m_reopenAfterFlash = false;
    bool m_pendingWifiRestore = false;
    QString m_flashPort;
    QString m_activePort;
    QString m_statusText = QStringLiteral("Ready");
    int m_progress = 0;
    QString m_defaultBundleDir;

    QString m_deviceWifiSsid;
    QString m_deviceIp;
    bool m_deviceApMode = false;
    QString m_savedWifiSsid;
    QString m_savedWifiPass;
    bool m_autoRestoreWifi = true;
};
