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
#include <QFile>
#include <QFileInfo>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QSaveFile>
#include <QLocale>
#include <QRegularExpression>
#include <QUrl>
#include <unistd.h>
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

/// Network places GIO mounts with gvfs (ftp://, sftp://, smb://…): typed in the path bar, browsed through the FUSE folder
bool isNetworkScheme(const QString &scheme) {
    static const QStringList schemes = {QStringLiteral("ftp"),  QStringLiteral("ftps"), QStringLiteral("ftpis"), QStringLiteral("sftp"),
                                        QStringLiteral("smb"),  QStringLiteral("dav"),  QStringLiteral("davs"),  QStringLiteral("afp"),
                                        QStringLiteral("nfs")};
    return schemes.contains(scheme);
}

/// The recent network places Seeker keeps (addresses and names only: never an account)
QString recentServersFile() {
    return QDir::home().filePath(QStringLiteral(".local/state/seeker/network-places.json"));
}

constexpr int kRecentServers = 6;
// A server that does not take a connection within this long counts as not answering
constexpr int kServerCheckTimeoutSec = 8;

/// The port a network scheme uses when the address names none
guint16 defaultPort(const QString &scheme) {
    static const QHash<QString, guint16> ports{
        {QStringLiteral("ftp"), 21},  {QStringLiteral("ftps"), 990}, {QStringLiteral("ftpis"), 21}, {QStringLiteral("sftp"), 22},
        {QStringLiteral("ssh"), 22},  {QStringLiteral("smb"), 445},  {QStringLiteral("dav"), 80},
        {QStringLiteral("davs"), 443}, {QStringLiteral("afp"), 548}, {QStringLiteral("nfs"), 2049},
    };
    return ports.value(scheme, 0);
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

/// A mount with no volume (a network place) whose root is `uri` (a new reference, or nullptr).
GMount *networkMount(void *monitor, const QString &uri) {
    GMount *found = nullptr;
    GList *mounts = g_volume_monitor_get_mounts(G_VOLUME_MONITOR(monitor));
    for (GList *l = mounts; l; l = l->next) {
        GMount *m = G_MOUNT(l->data);
        if (found)
            continue;
        GFile *root = g_mount_get_root(m);
        char *rootUri = g_file_get_uri(root);
        g_object_unref(root);
        if (QString::fromUtf8(rootUri) == uri)
            found = G_MOUNT(g_object_ref(m));
        g_free(rootUri);
    }
    g_list_free_full(mounts, g_object_unref);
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

    // Connected network places whose server went away (a phone off the Wi-Fi…) would stay listed and hang whatever
    // opens them: check them now and then
    m_serverCheck.setInterval(30000);
    connect(&m_serverCheck, &QTimer::timeout, this, &Devices::checkServers);
    m_serverCheck.start();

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

    // Network places mounted from the path bar (or by another app): they have no volume, only a mount
    QStringList connected;
    GList *mounts = g_volume_monitor_get_mounts(G_VOLUME_MONITOR(m_monitor));
    for (GList *l = mounts; l; l = l->next) {
        GMount *m = G_MOUNT(l->data);
        if (GVolume *v = g_mount_get_volume(m)) {
            g_object_unref(v);
            continue;
        }
        GFile *root = g_mount_get_root(m);
        const QString scheme = takeString(g_file_get_uri_scheme(root));
        const QString uri = takeString(g_file_get_uri(root));
        g_object_unref(root);
        const QString path = mountPath(m);
        if (!isNetworkScheme(scheme) || path.isEmpty())
            continue;
        list << QVariantMap{
            {QStringLiteral("id"), QStringLiteral("net:") + uri},
            {QStringLiteral("label"), takeString(g_mount_get_name(m))},
            {QStringLiteral("symbol"), QStringLiteral("lan")},
            {QStringLiteral("path"), path},
            {QStringLiteral("mounted"), true},
            {QStringLiteral("internal"), false},
            {QStringLiteral("canEject"), true},
            {QStringLiteral("drive"), QString()},
        };
        connected << uri;
    }
    g_list_free_full(mounts, g_object_unref);

    // Recent servers that are not connected: a click connects again
    for (const QVariant &v : recentServers()) {
        const QVariantMap r = v.toMap();
        const QString address = r.value(QStringLiteral("address")).toString();
        if (address.isEmpty() || connected.contains(address))
            continue;
        list << QVariantMap{
            {QStringLiteral("id"), QStringLiteral("recent:") + address},
            {QStringLiteral("label"), r.value(QStringLiteral("label")).toString()},
            {QStringLiteral("symbol"), QStringLiteral("lan")},
            {QStringLiteral("path"), QString()},
            {QStringLiteral("mounted"), false},
            {QStringLiteral("internal"), false},
            {QStringLiteral("canEject"), false},
            {QStringLiteral("canForget"), true},
            {QStringLiteral("drive"), QString()},
        };
    }
    return list;
}

QVariantList Devices::recentServers() const {
    QFile f(recentServersFile());
    if (!f.open(QIODevice::ReadOnly))
        return {};
    return QJsonDocument::fromJson(f.readAll()).array().toVariantList();
}

static void saveRecentServers(const QVariantList &list) {
    QDir().mkpath(QFileInfo(recentServersFile()).absolutePath());
    QSaveFile f(recentServersFile());
    if (!f.open(QIODevice::WriteOnly))
        return;
    f.write(QJsonDocument(QJsonArray::fromVariantList(list)).toJson(QJsonDocument::Compact));
    f.commit();
}

void Devices::rememberServer(const QString &address, const QString &label) {
    QVariantList list{QVariantMap{{QStringLiteral("address"), address}, {QStringLiteral("label"), label}}};
    for (const QVariant &v : recentServers()) {
        if (v.toMap().value(QStringLiteral("address")).toString() != address && list.size() < kRecentServers)
            list << v;
    }
    saveRecentServers(list);
}

void Devices::forgetServer(const QString &address) {
    QVariantList list;
    for (const QVariant &v : recentServers()) {
        if (v.toMap().value(QStringLiteral("address")).toString() != address)
            list << v;
    }
    saveRecentServers(list);
    m_debounce.start();
}

void Devices::checkServers() {
    if (!m_monitor)
        return;
    GList *mounts = g_volume_monitor_get_mounts(G_VOLUME_MONITOR(m_monitor));
    for (GList *l = mounts; l; l = l->next) {
        GMount *m = G_MOUNT(l->data);
        if (GVolume *v = g_mount_get_volume(m)) {
            g_object_unref(v);
            continue;
        }
        GFile *root = g_mount_get_root(m);
        const QString scheme = takeString(g_file_get_uri_scheme(root));
        if (!isNetworkScheme(scheme)) {
            g_object_unref(root);
            continue;
        }
        // gvfs answers its root from a cache: ask the server itself whether it still takes a connection
        const QString address = takeString(g_file_get_uri(root));
        struct Ctx { Devices *self; QString address; };
        GSocketClient *client = g_socket_client_new();
        g_socket_client_set_timeout(client, kServerCheckTimeoutSec);
        g_socket_client_connect_to_uri_async(
            client, address.toUtf8().constData(), defaultPort(scheme), nullptr,
            [](GObject *source, GAsyncResult *res, gpointer data) {
                std::unique_ptr<Ctx> ctx(static_cast<Ctx *>(data));
                GError *error = nullptr;
                GSocketConnection *conn = g_socket_client_connect_to_uri_finish(G_SOCKET_CLIENT(source), res, &error);
                g_clear_error(&error);
                g_object_unref(source);
                Devices *self = ctx->self;
                if (conn) {
                    g_io_stream_close(G_IO_STREAM(conn), nullptr, nullptr);
                    g_object_unref(conn);
                    self->m_serverFailures.remove(ctx->address);
                    return;
                }
                if (++self->m_serverFailures[ctx->address] < 2)
                    return;
                self->m_serverFailures.remove(ctx->address);
                qInfo("Seeker: %s does not answer: disconnecting it", qPrintable(ctx->address));
                // Forced: the server cannot be asked to let go
                if (GMount *mount = networkMount(self->m_monitor, ctx->address)) {
                    g_mount_unmount_with_operation(mount, G_MOUNT_UNMOUNT_FORCE, nullptr, nullptr, nullptr, nullptr);
                    g_object_unref(mount);
                }
                self->m_debounce.start();
            },
            new Ctx{this, address});
        g_object_unref(root);
    }
    g_list_free_full(mounts, g_object_unref);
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
    GMount *mount = v ? g_volume_get_mount(v) : networkMount(m_monitor, uri);
    if (v)
        g_object_unref(v);
    const bool network = !v;
    if (!mount) {
        emit ejected(label);
        return;
    }
    struct Ctx { Devices *self; QString label; bool network; };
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
                                       if (ctx->network)
                                           emit ctx->self->disconnected(ctx->label);
                                       else
                                           emit ctx->self->ejected(ctx->label);
                                   },
                                   new Ctx{this, label, network});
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
    if (id.startsWith(QLatin1String("recent:"))) {
        openAddress(id.mid(7));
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
    if (id.startsWith(QLatin1String("recent:"))) {
        forgetServer(id.mid(7));
        return;
    }
    const QString drive = d.value("drive").toString();
    const QString label = d.value("label").toString();
    if (id.startsWith(QLatin1String("gio:")) || id.startsWith(QLatin1String("net:"))) {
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

// ---- Network places typed in the path bar ----------------------------------------------------------------------

namespace {

struct RemoteCtx {
    Devices *self;
    GFile *file;
    QString address;
    int generation;
};

/// Where `file` is browsable: its folder under gvfs's FUSE mount ("" if FUSE is not running).
QString fusePath(GFile *file) {
    return takeString(g_file_get_path(file));
}

} // namespace

bool Devices::isRemoteAddress(const QString &text) {
    static const QRegularExpression re(QStringLiteral("^([a-z][a-z0-9+.-]*)://\\S+$"), QRegularExpression::CaseInsensitiveOption);
    const QRegularExpressionMatch m = re.match(text.trimmed());
    return m.hasMatch() && isNetworkScheme(m.captured(1).toLower());
}

void Devices::onAskPassword(void *op, const QString &user, bool anonymousAllowed) {
    // A connection given up for a newer one: let it go
    if (GPOINTER_TO_INT(g_object_get_data(G_OBJECT(op), "seeker-generation")) != m_generation) {
        g_mount_operation_reply(G_MOUNT_OPERATION(op), G_MOUNT_OPERATION_ABORTED);
        return;
    }
    // A server that allows it is tried without an account first (most phone FTP apps); a second
    // ask means that did not work, or the password was wrong
    if (anonymousAllowed && !m_triedAnonymous) {
        m_triedAnonymous = true;
        g_mount_operation_set_anonymous(G_MOUNT_OPERATION(op), TRUE);
        g_mount_operation_reply(G_MOUNT_OPERATION(op), G_MOUNT_OPERATION_HANDLED);
        return;
    }
    const bool retry = m_askedOnce;
    m_askedOnce = true;
    m_pendingOp = g_object_ref(op);
    qInfo("Seeker: %s asks for an account", qPrintable(m_remoteHost));
    emit credentialsRequested(m_remoteHost, user, retry);
}

void Devices::answerCredentials(const QString &user, const QString &password) {
    if (!m_pendingOp)
        return;
    GMountOperation *op = G_MOUNT_OPERATION(m_pendingOp);
    m_pendingOp = nullptr;
    g_mount_operation_set_anonymous(op, FALSE);
    g_mount_operation_set_username(op, user.toUtf8().constData());
    g_mount_operation_set_password(op, password.toUtf8().constData());
    // Kept only while the session lasts: no keyring needed
    g_mount_operation_set_password_save(op, G_PASSWORD_SAVE_FOR_SESSION);
    g_mount_operation_reply(op, G_MOUNT_OPERATION_HANDLED);
    g_object_unref(op);
}

void Devices::cancelCredentials() {
    if (!m_pendingOp)
        return;
    GMountOperation *op = G_MOUNT_OPERATION(m_pendingOp);
    m_pendingOp = nullptr;
    g_mount_operation_reply(op, G_MOUNT_OPERATION_ABORTED);
    g_object_unref(op);
}

void Devices::openAddress(const QString &text) {
    const QString address = text.trimmed();
    qInfo("Seeker: connecting to %s", qPrintable(address));
    // A new address replaces one still connecting (a server that never answered, a dialog left open)
    cancelCredentials();
    ++m_generation;
    if (m_connecting) {
        m_connecting = false;
        emit connectingChanged();
    }
    GFile *file = g_file_new_for_uri(address.toUtf8().constData());

    // Already connected: straight there
    if (GMount *mount = g_file_find_enclosing_mount(file, nullptr, nullptr)) {
        g_object_unref(mount);
        const QString path = fusePath(file);
        g_object_unref(file);
        if (path.isEmpty())
            emit errorOccurred(QCoreApplication::translate("Seeker", "Could not connect to %1: %2")
                                   .arg(address, QCoreApplication::translate("Seeker", "the gvfs FUSE folder is not available")));
        else
            emit opened(path);
        return;
    }

    GUri *uri = g_uri_parse(address.toUtf8().constData(), G_URI_FLAGS_NONE, nullptr);
    m_remoteHost = uri && g_uri_get_host(uri) ? QString::fromUtf8(g_uri_get_host(uri)) : address;
    if (uri) {
        if (g_uri_get_port(uri) > 0)
            m_remoteHost += QLatin1Char(':') + QString::number(g_uri_get_port(uri));
        g_uri_unref(uri);
    }
    m_triedAnonymous = false;
    m_askedOnce = false;
    m_address = address;
    m_connecting = true;
    emit connectingChanged();

    GMountOperation *op = g_mount_operation_new();
    g_object_set_data(G_OBJECT(op), "seeker-generation", GINT_TO_POINTER(m_generation));
    g_signal_connect(op, "ask-password",
                     G_CALLBACK(+[](GMountOperation *mountOp, const char *, const char *defaultUser, const char *, GAskPasswordFlags flags,
                                    gpointer self) {
                         // GIO's own handler runs after this one and would answer "unhandled" while the dialog is open
                         g_signal_stop_emission_by_name(mountOp, "ask-password");
                         static_cast<Devices *>(self)->onAskPassword(mountOp, QString::fromUtf8(defaultUser ? defaultUser : ""),
                                                                     flags & G_ASK_PASSWORD_ANONYMOUS_SUPPORTED);
                     }),
                     this);
    // Questions (an unknown certificate…) are not answered blindly
    g_signal_connect(op, "ask-question", G_CALLBACK(+[](GMountOperation *mountOp, const char *, const char **, gpointer) {
                         g_signal_stop_emission_by_name(mountOp, "ask-question");
                         g_mount_operation_reply(mountOp, G_MOUNT_OPERATION_ABORTED);
                     }),
                     nullptr);

    g_file_mount_enclosing_volume(
        file, G_MOUNT_MOUNT_NONE, op, nullptr,
        [](GObject *source, GAsyncResult *res, gpointer data) {
            std::unique_ptr<RemoteCtx> ctx(static_cast<RemoteCtx *>(data));
            Devices *self = ctx->self;
            GError *error = nullptr;
            const bool ok = g_file_mount_enclosing_volume_finish(G_FILE(source), res, &error)
                            || g_error_matches(error, G_IO_ERROR, G_IO_ERROR_ALREADY_MOUNTED);
            const bool cancelled = !ok && g_error_matches(error, G_IO_ERROR, G_IO_ERROR_FAILED_HANDLED);
            const QString message = QString::fromUtf8(error ? error->message : "");
            g_clear_error(&error);
            qInfo("Seeker: %s: %s", qPrintable(ctx->address), ok ? "connected" : qPrintable(message));
            if (ctx->generation != self->m_generation) {
                g_object_unref(ctx->file);
                return;
            }
            self->cancelCredentials();
            const QString path = ok ? fusePath(ctx->file) : QString();
            if (ok && !path.isEmpty()) {
                // Remembered by its mount (the server's root and the name gvfs gives it), never with the account
                if (GMount *mount = g_file_find_enclosing_mount(ctx->file, nullptr, nullptr)) {
                    GFile *root = g_mount_get_root(mount);
                    self->rememberServer(takeString(g_file_get_uri(root)), takeString(g_mount_get_name(mount)));
                    g_object_unref(root);
                    g_object_unref(mount);
                }
                self->m_debounce.start();
                emit self->opened(path);
            } else if (!cancelled) {
                const QString reason = ok ? QCoreApplication::translate("Seeker", "the gvfs FUSE folder is not available") : message;
                emit self->errorOccurred(QCoreApplication::translate("Seeker", "Could not connect to %1: %2").arg(ctx->address, reason));
            }
            g_object_unref(ctx->file);
            // After opening it: the path bar goes from "Connecting to…" straight to the address
            self->m_connecting = false;
            emit self->connectingChanged();
        },
        new RemoteCtx{this, file, address, m_generation});
    g_object_unref(op);
}

QString Devices::remoteAddress(const QString &path) const {
    // gvfs maps its FUSE folder back to the address (/run/user/1000/gvfs/ftp:host=…,port=…/x → ftp://…/x)
    static const QString fuseRoot = QStringLiteral("/run/user/%1/gvfs/").arg(getuid());
    if (!path.startsWith(fuseRoot))
        return {};
    GFile *file = g_file_new_for_path(path.toUtf8().constData());
    QString uri = takeString(g_file_get_uri(file));
    g_object_unref(file);
    if (uri.startsWith(QLatin1String("file:")))
        return {};
    return QUrl::fromPercentEncoding(uri.toUtf8());
}
