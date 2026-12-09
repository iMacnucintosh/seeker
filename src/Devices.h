#pragma once

#include <QDBusMessage>
#include <QHash>
#include <QObject>
#include <QTimer>
#include <QVariantList>

/// Drives for the sidebar, from UDisks2 (system bus, started on demand): connected devices (USB sticks,
/// SD cards, external disks) and the computer's own volumes (`internal`, shown when the user turns
/// Browser.showDiskVolumes on). Phones and cameras (MTP, PTP) are not disks: they come from GIO's
/// volume monitor (gvfs, with gvfs-mtp), which mounts them as a folder under /run/user/<uid>/gvfs. Mounting,
/// unmounting and ejecting go through UDisks2 too, so no root is needed (polkit decides, as in any file
/// manager). The list follows devices being plugged, unplugged, mounted and unmounted. Network places typed in the
/// path bar (ftp://, sftp://, smb://…) are mounted by gvfs too and listed while connected, with a button to disconnect;
/// once disconnected they stay as recent servers (one click connects again, the cross forgets it). A connected place
/// whose server stops answering is disconnected on its own.
class Devices : public QObject {
    Q_OBJECT
    /// [{id, label, symbol, path (mount point, "" if not mounted), mounted, internal, canEject, canForget}]
    Q_PROPERTY(QVariantList devices READ devices NOTIFY devicesChanged)
    /// Connecting to an address typed in the path bar
    Q_PROPERTY(bool connecting READ connecting NOTIFY connectingChanged)
    Q_PROPERTY(QString connectingTo READ connectingTo NOTIFY connectingChanged)

public:
    explicit Devices(QObject *parent = nullptr);

    QVariantList devices() const { return m_devices; }
    bool connecting() const { return m_connecting; }
    QString connectingTo() const { return m_connecting ? m_address : QString(); }

    /// Mounts the device (if needed); `opened(path)` when it is ready to browse.
    Q_INVOKABLE void open(const QString &id);
    /// Unmounts every filesystem of its drive, then ejects or powers it off, so it can be pulled out.
    Q_INVOKABLE void eject(const QString &id);
    /// The device whose mount point holds `path` ("" if none): to leave it before unmounting.
    Q_INVOKABLE QString deviceAt(const QString &path) const;

    /// A network address Seeker can open (ftp://, sftp://, smb://…), as typed in the path bar.
    Q_INVOKABLE static bool isRemoteAddress(const QString &text);
    /// Connects to it through gvfs (anonymously first if the server allows it, else `credentialsRequested`)
    /// and `opened(path)` with its folder under gvfs's FUSE mount.
    Q_INVOKABLE void openAddress(const QString &address);
    Q_INVOKABLE void answerCredentials(const QString &user, const QString &password);
    Q_INVOKABLE void cancelCredentials();
    /// The address of a folder under gvfs's FUSE mount ("" for any other path): what the path bar shows.
    Q_INVOKABLE QString remoteAddress(const QString &path) const;

    void onAskPassword(void *op, const QString &user, bool anonymousAllowed);

signals:
    void devicesChanged();
    void opened(const QString &path);
    void errorOccurred(const QString &message);
    /// Done ejecting: it can be pulled out.
    void ejected(const QString &label);
    void connectingChanged();
    /// A network place was disconnected (its eject button).
    void disconnected(const QString &label);
    /// The server wants an account; `retry` when the last one was not accepted.
    void credentialsRequested(const QString &host, const QString &user, bool retry);

private slots:
    void onUdisksSignal(const QDBusMessage &message);

private:
    void refresh();
    /// Recent network places (~/.local/state/seeker/network-places.json): [{address, label}], newest first
    QVariantList recentServers() const;
    void rememberServer(const QString &address, const QString &label);
    void forgetServer(const QString &address);
    /// Asks every connected network place for its root; one that fails twice in a row is disconnected
    void checkServers();
    QVariantList phones() const;
    QVariantMap find(const QString &id) const;
    void openPhone(const QString &uri);
    void ejectPhone(const QString &uri, const QString &label);

    QVariantList m_devices;
    QTimer m_debounce;
    QTimer m_serverCheck;
    QHash<QString, int> m_serverFailures; // address → checks in a row it did not answer
    bool m_connecting = false;
    int m_generation = 0; // the connection the path bar is waiting for; older ones are ignored
    bool m_triedAnonymous = false;
    bool m_askedOnce = false;
    QString m_remoteHost;
    QString m_address;
    void *m_pendingOp = nullptr; // GMountOperation waiting for an account
    void *m_monitor = nullptr; // GVolumeMonitor, kept out of this header (GLib's `signals` clashes with Qt's)
};
