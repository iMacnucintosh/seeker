#pragma once

#include <QDBusMessage>
#include <QObject>
#include <QTimer>
#include <QVariantList>

/// Drives for the sidebar, from UDisks2 (system bus, started on demand): connected devices (USB sticks,
/// SD cards, external disks) and the computer's own volumes (`internal`, shown when the user turns
/// Browser.showDiskVolumes on). Phones and cameras (MTP, PTP) are not disks: they come from GIO's
/// volume monitor (gvfs, with gvfs-mtp), which mounts them as a folder under /run/user/<uid>/gvfs. Mounting,
/// unmounting and ejecting go through UDisks2 too, so no root is needed (polkit decides, as in any file
/// manager). The list follows devices being plugged, unplugged, mounted and unmounted.
class Devices : public QObject {
    Q_OBJECT
    /// [{id, label, symbol, path (mount point, "" if not mounted), mounted, internal, canEject}]
    Q_PROPERTY(QVariantList devices READ devices NOTIFY devicesChanged)

public:
    explicit Devices(QObject *parent = nullptr);

    QVariantList devices() const { return m_devices; }

    /// Mounts the device (if needed); `opened(path)` when it is ready to browse.
    Q_INVOKABLE void open(const QString &id);
    /// Unmounts every filesystem of its drive, then ejects or powers it off, so it can be pulled out.
    Q_INVOKABLE void eject(const QString &id);
    /// The device whose mount point holds `path` ("" if none): to leave it before unmounting.
    Q_INVOKABLE QString deviceAt(const QString &path) const;

signals:
    void devicesChanged();
    void opened(const QString &path);
    void errorOccurred(const QString &message);
    /// Done ejecting: it can be pulled out.
    void ejected(const QString &label);

private slots:
    void onUdisksSignal(const QDBusMessage &message);

private:
    void refresh();
    QVariantList phones() const;
    QVariantMap find(const QString &id) const;
    void openPhone(const QString &uri);
    void ejectPhone(const QString &uri, const QString &label);

    QVariantList m_devices;
    QTimer m_debounce;
    void *m_monitor = nullptr; // GVolumeMonitor, kept out of this header (GLib's `signals` clashes with Qt's)
};
