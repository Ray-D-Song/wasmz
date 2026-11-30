#pragma once

#include <QObject>
#include <QProcess>
#include <QSerialPort>
#include <QTimer>
#include <QVariantList>

class UsbFlasher : public QObject {
    Q_OBJECT
    Q_PROPERTY(QVariantList ports READ ports NOTIFY portsChanged)
    Q_PROPERTY(bool connected READ connected NOTIFY serialStateChanged)
    Q_PROPERTY(bool busy READ busy NOTIFY busyChanged)
    Q_PROPERTY(QString statusText READ statusText NOTIFY statusChanged)
    Q_PROPERTY(int progress READ progress NOTIFY progressChanged)
    Q_PROPERTY(QString activePort READ activePort NOTIFY serialStateChanged)
    Q_PROPERTY(QString defaultBundleDir READ defaultBundleDir CONSTANT)

public:
    explicit UsbFlasher(QObject *parent = nullptr);
    ~UsbFlasher() override;

    QVariantList ports() const { return m_ports; }
    bool connected() const { return m_serial.isOpen(); }
    bool busy() const { return m_busy; }
    QString statusText() const { return m_statusText; }
    int progress() const { return m_progress; }
    QString activePort() const { return m_activePort; }
    QString defaultBundleDir() const { return m_defaultBundleDir; }

    Q_INVOKABLE void refreshPorts();
    Q_INVOKABLE void flashBundle(const QString &portName, const QString &bundleDir);
    Q_INVOKABLE void cancelFlash();
    Q_INVOKABLE bool openMonitor(const QString &portName, int baud = 115200);
    Q_INVOKABLE void closeMonitor();
    Q_INVOKABLE void sendSerialCommand(const QString &cmd);
    Q_INVOKABLE void provisionWifi(const QString &ssid, const QString &password);
    Q_INVOKABLE void provisionToken(const QString &token);

signals:
    void portsChanged();
    void serialStateChanged();
    void busyChanged();
    void statusChanged();
    void progressChanged();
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
    void setStatus(const QString &text);
    void setProgress(int value);
    void processSerialLine(const QString &line);

    QVariantList m_ports;
    QSerialPort m_serial;
    QByteArray m_serialBuf;
    QProcess m_proc;
    QTimer m_refreshTimer;

    bool m_busy = false;
    bool m_reopenAfterFlash = false;
    QString m_flashPort;
    QString m_activePort;
    QString m_statusText = QStringLiteral("Ready");
    int m_progress = 0;
    QString m_defaultBundleDir;
};
