#pragma once

#include <QAbstractListModel>
#include <QDateTime>
#include <QFileIconProvider>
#include <QFileSystemWatcher>
#include <QTimer>
#include <QVector>

struct DirEntry {
    QString name;
    QString path;
    bool isDir = false;
    bool isHidden = false;
    bool isImage = false;
    /// Image or MIME with a FreeDesktop thumbnailer (Dolphin-style previews).
    bool canPreview = false;
    qint64 size = 0;
    QDateTime modified;
    QString mimeIcon;
};

class DirModel : public QAbstractListModel {
    Q_OBJECT
    Q_PROPERTY(QString path READ path WRITE setPath NOTIFY pathChanged)
    Q_PROPERTY(int count READ rowCount NOTIFY countChanged)
    Q_PROPERTY(bool showHidden READ showHidden WRITE setShowHidden NOTIFY showHiddenChanged)
    /// name | size | modified; folders always go first
    Q_PROPERTY(QString sortKey READ sortKey NOTIFY sortChanged)
    Q_PROPERTY(bool sortDescending READ sortDescending NOTIFY sortChanged)

public:
    enum Roles {
        NameRole = Qt::UserRole + 1,
        PathRole,
        IsDirRole,
        IsHiddenRole,
        SizeRole,
        ModifiedRole,
        ModifiedTextRole,
        IconNameRole,
        IsImageRole,
        CanPreviewRole,
        VersionRole,
    };

    explicit DirModel(QObject *parent = nullptr);

    QString path() const { return m_path; }
    void setPath(const QString &path);
    bool showHidden() const { return m_showHidden; }
    void setShowHidden(bool show);
    QString sortKey() const { return m_sortKey; }
    bool sortDescending() const { return m_sortDescending; }
    void setSort(const QString &key, bool descending);

    int rowCount(const QModelIndex &parent = {}) const override;
    QVariant data(const QModelIndex &index, int role) const override;
    QHash<int, QByteArray> roleNames() const override;

    Q_INVOKABLE void refresh();

signals:
    void pathChanged();
    void countChanged();
    void showHiddenChanged();
    void sortChanged();

private:
    void reload();
    /// Reads the folder again and applies only the difference (rows in, rows out, rows changed), so the view
    /// keeps its selection and scroll when something else writes to the folder.
    void sync();
    QVector<DirEntry> scan(const QVector<DirEntry> &known) const;
    void watch();

    // Only the folder on screen: one inotify watch, whatever its size
    QFileSystemWatcher m_watcher;
    // Bursts (a download, a copy of many files) end up in one read every so often
    QTimer m_syncTimer;
    // The folder watch only hears files come and go, not a copy that is still writing: while some file is
    // younger than a couple of seconds, look again once more
    QTimer m_settleTimer;
    void settleLater();

    QString m_path;
    bool m_showHidden = false;
    QString m_sortKey = QStringLiteral("name");
    bool m_sortDescending = false;
    void sortEntries(QVector<DirEntry> &entries) const;
    QVector<DirEntry> m_entries;
    QFileIconProvider m_icons;
};
