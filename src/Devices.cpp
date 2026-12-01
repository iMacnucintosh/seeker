#include "Devices.h"

// GLib names a struct field `signals`, which is a Qt macro
#pragma push_macro("signals")
#undef signals
#include <gio/gio.h>
#pragma pop_macro("signals")

#include <QCoreApplication>
#include <QDBusArgument>
#include <QDBusConnection>
#include <QDBusInterface>
#include <QDBusMetaType>
#include <QDBusObjectPath>
#include <QDBusPendingCallWatcher>
#include <QDBusReply>
#include <QDir>
#include <QLocale>
#include <functional>
#include <memory>

namespace {

const QString kService = QStringLiteral("org.freedesktop.UDisks2");
const QString kRoot = QStringLiteral("/org/freedesktop/UDisks2");
const QString kManager = QStringLiteral("org.freedesktop.UDisks2.Manager");
const QString kBlock = QStringLiteral("org.freedesktop.UDisks2.Block");
const QString kFilesystem = QStringLiteral("org.freedesktop.UDisks2.Filesystem");
const QString kPartition = QStringLiteral("org.freedesktop.UDisks2.Partition");
const QString kDrive = QStringLiteral("org.freedesktop.UDisks2.Drive");
const QString kProps = QStringLiteral("org.freedesktop.DBus.Properties");
// The EFI system partition: never something to browse
const QString kEsp = QStringLiteral("c12a7328-f81f-11d2-ba4b-00a0c93ec93b");

QDBusConnection bus() {
    return QDBusConnection::systemBus();
}

/// Every property of one interface of an object ({} if it does not have it).
QVariantMap getAll(const QString &path, const QString &iface) {
    QDBusMessage call = QDBusMessage::createMethodCall(kService, path, kProps, QStringLiteral("GetAll"));
    call << iface;
    const QDBusMessage reply = bus().call(call, QDBus::Block, 3000);
    if (reply.type() != QDBusMessage::ReplyMessage || reply.arguments().isEmpty())
        return {};
    return qdbus_cast<QVariantMap>(reply.arguments().constFirst());
}

/// UDisks byte strings (aay / ay) end in a NUL.
QString fromBytes(const QByteArray &bytes) {
    QByteArray b = bytes;
    while (b.endsWith('\0'))
        b.chop(1);
    return QString::fromUtf8(b);
}

QStringList mountPoints(const QVariant &value) {
    QStringList out;
    if (!value.canConvert<QDBusArgument>())
        return out;
    const QDBusArgument arg = value.value<QDBusArgument>();
    arg.beginArray();
    while (!arg.atEnd()) {
        QByteArray bytes;
        arg >> bytes;
        out << fromBytes(bytes);
    }
    arg.endArray();
    return out;
}

QVariantMap noOptions() {
    return {};
}

/// An asynchronous UDisks call; `done(error)` with "" on success, and the reply.
void callAsync(QObject *ctx, const QString &path, const QString &iface, const QString &method, const QVariantList &args,
               std::function<void(const QString &error, const QDBusMessage &reply)> done) {
    QDBusMessage call = QDBusMessage::createMethodCall(kService, path, iface, method);
    call.setArguments(args);
    // Unmounting flushes the data first: it can take a while with a slow stick
    auto *watcher = new QDBusPendingCallWatcher(bus().asyncCall(call, 120000), ctx);
    QObject::connect(watcher, &QDBusPendingCallWatcher::finished, ctx, [watcher, done]() {
        const QDBusMessage reply = watcher->reply();
        watcher->deleteLater();
        done(reply.type() == QDBusMessage::ErrorMessage ? (reply.errorMessage().isEmpty() ? reply.errorName() : reply.errorMessage())
                                                        : QString(),
             reply);
    });
}

/// The schemes of phones and cameras GIO mounts (Android over MTP, cameras over PTP, iPhones)
bool isPhoneScheme(const QString &scheme) {
    return scheme == QLatin1String("mtp") || scheme == QLatin1String("gphoto2") || scheme == QLatin1String("afc");
}

QString takeString(char *s) {
    const QString out = QString::fromUtf8(s ? s : "");
    g_free(s);
    return out;
}

/// The GIO volume whose activation root is `uri` (a new reference, or nullptr).
GVolume *phoneVolume(void *monitor, const QString &uri) {
    GVolume *found = nullptr;
    GList *volumes = g_volume_monitor_get_volumes(G_VOLUME_MONITOR(monitor));
    for (GList *l = volumes; l; l = l->next) {
        GVolume *v = G_VOLUME(l->data);
        if (!found) {
            if (GFile *root = g_volume_get_activation_root(v)) {
                if (takeString(g_file_get_uri(root)) == uri)
                    found = G_VOLUME(g_object_ref(v));
                g_object_unref(root);
            }
        }
    }
    g_list_free_full(volumes, g_object_unref);
    return found;
}

QString mountPath(GMount *mount) {
    GFile *root = g_mount_get_root(mount);
    const QString path = takeString(g_file_get_path(root));
    g_object_unref(root);
    return path;
}

void onMonitorChange(GVolumeMonitor *, gpointer, gpointer self) {
    static_cast<QTimer *>(self)->start();
}

QString sizeText(qulonglong bytes) {
    return QLocale().formattedDataSize(qint64(bytes), 0, QLocale::DataSizeSIFormat);
}

} // namespace

Devices::Devices(QObject *parent)
    : QObject(parent) {
    m_debounce.setSingleShot(true);
    m_debounce.setInterval(250);
    connect(&m_debounce, &QTimer::timeout, this, &Devices::refresh);

    // Plugged, unplugged, mounted or unmounted: read the list again (any object, any of these signals)
    bus().connect(kService, kRoot, QStringLiteral("org.freedesktop.DBus.ObjectManager"), QStringLiteral("InterfacesAdded"),
                  this, SLOT(onUdisksSignal(QDBusMessage)));
    bus().connect(kService, kRoot, QStringLiteral("org.freedesktop.DBus.ObjectManager"), QStringLiteral("InterfacesRemoved"),
                  this, SLOT(onUdisksSignal(QDBusMessage)));
    bus().connect(kService, QString(), kProps, QStringLiteral("PropertiesChanged"), this, SLOT(onUdisksSignal(QDBusMessage)));

    // Phones and cameras: GIO's volume monitor (Qt runs on GLib's main loop, so its signals arrive)
    m_monitor = g_volume_monitor_get();
    for (const char *signal : {"volume-added", "volume-removed", "volume-changed", "mount-added", "mount-removed", "mount-changed"})
        g_signal_connect(m_monitor, signal, G_CALLBACK(onMonitorChange), &m_debounce);

    // After the window shows: the first call may start the UDisks2 service
    QTimer::singleShot(0, this, &Devices::refresh);
}

void Devices::onUdisksSignal(const QDBusMessage &) {
    m_debounce.start();
}

void Devices::refresh() {
    QDBusMessage call = QDBusMessage::createMethodCall(kService, QStringLiteral("/org/freedesktop/UDisks2/Manager"), kManager,
                                                       QStringLiteral("GetBlockDevices"));
    call << noOptions();
    const QDBusReply<QList<QDBusObjectPath>> blocks = bus().call(call, QDBus::Block, 5000);
    QVariantList list;
    if (blocks.isValid()) {
        for (const QDBusObjectPath &obj : blocks.value()) {
            const QString path = obj.path();
            const QVariantMap block = getAll(path, kBlock);
            if (block.isEmpty() || block.value(QStringLiteral("HintIgnore")).toBool())
                continue;
            if (block.value(QStringLiteral("IdUsage")).toString() != QLatin1String("filesystem"))
                continue;
            const QVariantMap fs = getAll(path, kFilesystem);
            if (fs.isEmpty())
                continue;
            const QVariantMap part = getAll(path, kPartition);
            if (part.value(QStringLiteral("Type")).toString().toLower() == kEsp)
                continue;
            const QStringList mounts = mountPoints(fs.value(QStringLiteral("MountPoints")));
            // The root partition carries several mount points (btrfs subvolumes): / is the one to show
            QString mount = mounts.contains(QStringLiteral("/")) ? QStringLiteral("/") : mounts.value(0);
            if (mount == QLatin1String("/boot") || mount == QLatin1String("/efi") || mount == QLatin1String("/boot/efi"))
                continue;

            const QString drivePath = block.value(QStringLiteral("Drive")).value<QDBusObjectPath>().path();
            const QVariantMap drive = drivePath.size() > 1 ? getAll(drivePath, kDrive) : QVariantMap();
            const bool internal = block.value(QStringLiteral("HintSystem")).toBool();
            const QString bus_ = drive.value(QStringLiteral("ConnectionBus")).toString();
            const QStringList media = drive.value(QStringLiteral("MediaCompatibility")).toStringList();
            const bool optical = std::any_of(media.cbegin(), media.cend(), [](const QString &m) { return m.startsWith(QLatin1String("optical")); });

            QString label = block.value(QStringLiteral("IdLabel")).toString();
            if (mount == QLatin1String("/"))
                label = QCoreApplication::translate("Seeker", "Computer");
            if (label.isEmpty()) {
                const QString model = drive.value(QStringLiteral("Model")).toString().trimmed();
                const QString size = sizeText(block.value(QStringLiteral("Size")).toULongLong());
                label = model.isEmpty() ? QCoreApplication::translate("Seeker", "%1 volume").arg(size)
                                        : QStringLiteral("%1 (%2)").arg(model, size);
            }

            QString symbol = QStringLiteral("hard_drive");
            if (optical)
                symbol = QStringLiteral("album");
            else if (bus_ == QLatin1String("sdio") || block.value(QStringLiteral("Device")).toString().contains("mmcblk"))
                symbol = QStringLiteral("sd_card");
            else if (bus_ == QLatin1String("usb"))
                symbol = QStringLiteral("usb");
            else if (mount == QLatin1String("/"))
                symbol = QStringLiteral("computer");

            const bool canEject = !internal && (drive.value(QStringLiteral("Ejectable")).toBool()
                                                || drive.value(QStringLiteral("CanPowerOff")).toBool()
                                                || drive.value(QStringLiteral("Removable")).toBool());
            list << QVariantMap{
                {QStringLiteral("id"), path},
                {QStringLiteral("label"), label},
                {QStringLiteral("symbol"), symbol},
                {QStringLiteral("path"), mount},
                {QStringLiteral("mounted"), !mount.isEmpty()},
                {QStringLiteral("internal"), internal},
                {QStringLiteral("canEject"), canEject},
                {QStringLiteral("drive"), drivePath},
            };
        }
    }
    list << phones();
    // Connected devices first, then the computer's own volumes (the system one first)
    std::stable_sort(list.begin(), list.end(), [](const QVariant &a, const QVariant &b) {
        const QVariantMap x = a.toMap(), y = b.toMap();
        if (x.value("internal").toBool() != y.value("internal").toBool())
            return !x.value("internal").toBool();
        return x.value("path").toString() == QLatin1String("/") && y.value("path").toString() != QLatin1String("/");
    });
    if (list != m_devices) {
        m_devices = list;
        emit devicesChanged();
    }
}

QVariantList Devices::phones() const {
    QVariantList list;
    if (!m_monitor)
        return list;
    GList *volumes = g_volume_monitor_get_volumes(G_VOLUME_MONITOR(m_monitor));
    for (GList *l = volumes; l; l = l->next) {
        GVolume *v = G_VOLUME(l->data);
        GFile *root = g_volume_get_activation_root(v);
        if (!root)
            continue;
        const QString scheme = takeString(g_file_get_uri_scheme(root));
        const QString uri = takeString(g_file_get_uri(root));
        g_object_unref(root);
        if (!isPhoneScheme(scheme))
            continue;
        QString path;
        // Nothing to eject until it is mounted (a phone is just unplugged)
        bool canEject = false;
        if (GMount *mount = g_volume_get_mount(v)) {
            path = mountPath(mount);
            canEject = g_mount_can_unmount(mount);
            g_object_unref(mount);
        }
        list << QVariantMap{
            {QStringLiteral("id"), QStringLiteral("gio:") + uri},
            {QStringLiteral("label"), takeString(g_volume_get_name(v))},
            {QStringLiteral("symbol"), scheme == QLatin1String("gphoto2") ? QStringLiteral("photo_camera") : QStringLiteral("smartphone")},
            {QStringLiteral("path"), path},
            {QStringLiteral("mounted"), !path.isEmpty()},
            {QStringLiteral("internal"), false},
            {QStringLiteral("canEject"), canEject},
            {QStringLiteral("drive"), QString()},
        };
    }
    g_list_free_full(volumes, g_object_unref);
    return list;
}

void Devices::openPhone(const QString &uri) {
    GVolume *v = phoneVolume(m_monitor, uri);
    if (!v)
        return;
    // The phone may ask on its screen to allow access first
    struct Ctx { Devices *self; QString uri; };
    g_volume_mount(v, G_MOUNT_MOUNT_NONE, nullptr, nullptr,
                   [](GObject *source, GAsyncResult *res, gpointer data) {
                       std::unique_ptr<Ctx> ctx(static_cast<Ctx *>(data));
                       GError *error = nullptr;
                       if (!g_volume_mount_finish(G_VOLUME(source), res, &error)) {
                           const QString message = QString::fromUtf8(error ? error->message : "");
                           g_clear_error(&error);
                           emit ctx->self->errorOccurred(QCoreApplication::translate("Seeker", "Could not open the device: %1").arg(message));
                           return;
                       }
                       QString path;
                       if (GMount *mount = g_volume_get_mount(G_VOLUME(source))) {
                           path = mountPath(mount);
                           g_object_unref(mount);
                       }
                       ctx->self->m_debounce.start();
                       if (!path.isEmpty())
                           emit ctx->self->opened(path);
                   },
                   new Ctx{this, uri});
    g_object_unref(v);
}

void Devices::ejectPhone(const QString &uri, const QString &label) {
    GVolume *v = phoneVolume(m_monitor, uri);
    GMount *mount = v ? g_volume_get_mount(v) : nullptr;
    if (v)
        g_object_unref(v);
    if (!mount) {
        emit ejected(label);
        return;
    }
    struct Ctx { Devices *self; QString label; };
    g_mount_unmount_with_operation(mount, G_MOUNT_UNMOUNT_NONE, nullptr, nullptr,
                                   [](GObject *source, GAsyncResult *res, gpointer data) {
                                       std::unique_ptr<Ctx> ctx(static_cast<Ctx *>(data));
                                       GError *error = nullptr;
                                       if (!g_mount_unmount_with_operation_finish(G_MOUNT(source), res, &error)) {
                                           const QString message = QString::fromUtf8(error ? error->message : "");
                                           g_clear_error(&error);
                                           emit ctx->self->errorOccurred(QCoreApplication::translate("Seeker", "Could not eject the device: %1").arg(message));
                                           return;
                                       }
                                       ctx->self->m_debounce.start();
                                       emit ctx->self->ejected(ctx->label);
                                   },
                                   new Ctx{this, label});
    g_object_unref(mount);
}

QVariantMap Devices::find(const QString &id) const {
    for (const QVariant &v : m_devices) {
        const QVariantMap d = v.toMap();
        if (d.value("id").toString() == id)
            return d;
    }
    return {};
}

QString Devices::deviceAt(const QString &path) const {
    const QString clean = QDir::cleanPath(path);
    QString best, bestMount;
    for (const QVariant &v : m_devices) {
        const QVariantMap d = v.toMap();
        const QString mount = d.value("path").toString();
        if (mount.isEmpty() || mount == QLatin1String("/"))
            continue;
        if ((clean == mount || clean.startsWith(mount + QLatin1Char('/'))) && mount.size() > bestMount.size()) {
            best = d.value("id").toString();
            bestMount = mount;
        }
    }
    return best;
}

void Devices::open(const QString &id) {
    const QVariantMap d = find(id);
    if (d.isEmpty())
        return;
    if (d.value("mounted").toBool()) {
        emit opened(d.value("path").toString());
        return;
    }
    if (id.startsWith(QLatin1String("gio:"))) {
        openPhone(id.mid(4));
        return;
    }
    callAsync(this, id, kFilesystem, QStringLiteral("Mount"), {noOptions()}, [this](const QString &error, const QDBusMessage &reply) {
        if (!error.isEmpty()) {
            emit errorOccurred(QCoreApplication::translate("Seeker", "Could not open the device: %1").arg(error));
            return;
        }
        m_debounce.start();
        emit opened(reply.arguments().value(0).toString());
    });
}

void Devices::eject(const QString &id) {
    const QVariantMap d = find(id);
    if (d.isEmpty())
        return;
    const QString drive = d.value("drive").toString();
    const QString label = d.value("label").toString();
    if (id.startsWith(QLatin1String("gio:"))) {
        ejectPhone(id.mid(4), label);
        return;
    }
    // Every mounted filesystem of that drive (a stick can have several partitions)
    QStringList mounted;
    for (const QVariant &v : m_devices) {
        const QVariantMap o = v.toMap();
        if (o.value("drive").toString() == drive && o.value("mounted").toBool())
            mounted << o.value("id").toString();
    }

    auto finish = [this, drive, label]() {
        if (drive.size() <= 1) {
            emit ejected(label);
            return;
        }
        const QVariantMap props = getAll(drive, kDrive);
        const QString method = props.value(QStringLiteral("Ejectable")).toBool() ? QStringLiteral("Eject")
                             : props.value(QStringLiteral("CanPowerOff")).toBool() ? QStringLiteral("PowerOff")
                                                                                     : QString();
        if (method.isEmpty()) {
            m_debounce.start();
            emit ejected(label);
            return;
        }
        callAsync(this, drive, kDrive, method, {noOptions()}, [this, label](const QString &error, const QDBusMessage &) {
            m_debounce.start();
            // Unmounted already: an error powering it off still leaves it safe to pull out
            Q_UNUSED(error);
            emit ejected(label);
        });
    };

    auto remaining = std::make_shared<int>(mounted.size());
    auto failed = std::make_shared<bool>(false);
    if (mounted.isEmpty()) {
        finish();
        return;
    }
    for (const QString &fs : mounted) {
        callAsync(this, fs, kFilesystem, QStringLiteral("Unmount"), {noOptions()},
                  [this, remaining, failed, finish](const QString &error, const QDBusMessage &) {
                      if (!error.isEmpty() && !*failed) {
                          *failed = true;
                          emit errorOccurred(QCoreApplication::translate("Seeker", "Could not eject the device: %1").arg(error));
                      }
                      if (--*remaining == 0) {
                          m_debounce.start();
                          if (!*failed)
                              finish();
                      }
                  });
    }
}
