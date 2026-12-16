import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QtQuick.Window
import "components"

ApplicationWindow {
    id: win
    visible: true
    width: 1100
    height: 720
    minimumWidth: 720
    minimumHeight: 480
    title: Pick.active
           ? (Pick.title.length ? Pick.title : qsTr("Select"))
           : qsTr("%1 — Files").arg(Browser.displayPath)
    color: Theme.surface
    font.family: Theme.uiFamily

    property real sidebarWidth: 240
    /// Left chrome over the sidebar: nav (izq) + nueva carpeta (der) + márgenes.
    /// Refresh lives inside the PathBar (browser-style).
    readonly property int sidebarNavMinWidth: {
        const _u = Browser.showUpButton
        const _n = Browser.showNewFolderButton
        const leftN = 2 + (Browser.showUpButton ? 1 : 0)
        const rightN = Browser.showNewFolderButton ? 1 : 0
        const mid = rightN > 0 ? 4 : 0
        return 8 + leftN * 40 + Math.max(0, leftN - 1) * 4
                + mid + rightN * 40 + 8
    }
    onSidebarNavMinWidthChanged: {
        if (sidebarWidth < sidebarNavMinWidth)
            sidebarWidth = sidebarNavMinWidth
    }
    // empty | item
    // empty | item | place (pinned sidebar row)
    property string contextKind: "empty"
    property string placeContextPath: ""
    /// Folder path under the drag cursor (view DropAreas inside Grid/List often miss DnD).
    property string dropTargetPath: ""
    property bool navBusy: false
    property bool suppressViewAnim: false
    property string pendingNavPath: ""

    function activeFilesView() {
        if (Browser.viewMode === "list")
            return list
        if (Browser.viewMode === "details")
            return details
        return grid
    }

    function folderUnderPoint(mapItem, x, y) {
        const view = activeFilesView()
        if (!view.visible)
            return ""
        const p = view.contentItem.mapFromItem(mapItem, x, y)
        const item = view.itemAt(p.x, p.y)
        if (!item || !item.isDir)
            return ""
        if (Browser.selectedPaths.indexOf(item.path) >= 0)
            return ""
        return item.path
    }

    /// Paths whose delegate rect intersects the marquee (view-local coords).
    function pathsInMarquee(view, mx, my, mw, mh) {
        const paths = []
        if (!view || mw < 1 || mh < 1)
            return paths
        const c0 = view.contentItem.mapFromItem(view, mx, my)
        const c1 = view.contentItem.mapFromItem(view, mx + mw, my + mh)
        const left = Math.min(c0.x, c1.x)
        const right = Math.max(c0.x, c1.x)
        const top = Math.min(c0.y, c1.y)
        const bottom = Math.max(c0.y, c1.y)
        const kids = view.contentItem.children
        for (let i = 0; i < kids.length; ++i) {
            const it = kids[i]
            if (!it || it.path === undefined || it.path === null || it.path === "")
                continue
            if (it.x + it.width <= left || it.x >= right
                    || it.y + it.height <= top || it.y >= bottom)
                continue
            paths.push(it.path)
        }
        return paths
    }

    /// `base` = selection frozen when the marquee started (Ctrl-additive); hit ∪ base each move.
    function applyMarqueeSelection(view, mx, my, mw, mh, base) {
        const hit = pathsInMarquee(view, mx, my, mw, mh)
        if (!base || base.length === 0) {
            Browser.selectedPaths = hit
            return
        }
        const paths = base.slice()
        for (let i = 0; i < hit.length; ++i) {
            if (paths.indexOf(hit[i]) < 0)
                paths.push(hit[i])
        }
        Browser.selectedPaths = paths
    }

    function acceptDropUrls(drop, destPath) {
        const urls = []
        for (let i = 0; i < drop.urls.length; ++i)
            urls.push(drop.urls[i].toString())
        if (!urls.length)
            return
        const copy = (drop.modifiers & Qt.ControlModifier)
                  || drop.proposedAction === Qt.CopyAction
        Browser.dropUrls(urls, destPath, copy)
        drop.acceptProposedAction()
    }

    function showItemContext(gX, gY) {
        placeContextPath = ""
        contextKind = "item"
        ctxMenu.openAt(gX, gY)
    }

    function showEmptyContext(gX, gY) {
        Browser.clearSelection()
        placeContextPath = ""
        contextKind = "empty"
        ctxMenu.openAt(gX, gY)
    }

    function showPlaceContext(path, gX, gY) {
        placeContextPath = path
        contextKind = "place"
        ctxMenu.openAt(gX, gY)
    }

    function dismissMenus() {
        ctxMenu.close()
        moreMenu.open = false
    }

    function beginRename() {
        dismissMenus()
        const paths = Browser.selectedPaths
        if (Browser.selectionCount !== 1 || !paths.length)
            return
        nameDialog.begin("rename", paths[0].split("/").pop(), Browser.selectionIsDir)
    }

    function beginCreateFolder() {
        dismissMenus()
        nameDialog.begin("create", qsTr("New folder"))
    }

    /// Double-click / Abrir carpeta: zoom-out of current view, then settle into the new one.
    function enterFolder(path) {
        if (!path || path.length === 0 || win.navBusy)
            return
        if (path === Browser.currentPath)
            return
        win.navBusy = true
        win.pendingNavPath = path
        diveOutAnim.restart()
    }

    property var pendingSoftNav: null
    function softNavigate(call) {
        if (win.navBusy)
            return
        win.navBusy = true
        win.pendingSoftNav = call
        softOutAnim.restart()
    }

    function gridColumns() {
        return Math.max(1, Math.floor(grid.width / grid.cellWidth))
    }

    function ensureSelectionVisible() {
        const idx = Browser.currentIndex()
        if (idx < 0)
            return
        if (Browser.viewMode === "list")
            list.positionViewAtIndex(idx, ListView.Contain)
        else if (Browser.viewMode === "details")
            details.positionViewAtIndex(idx, ListView.Contain)
        else
            grid.positionViewAtIndex(idx, GridView.Contain)
    }

    // Where the selected file is drawn, for Quick Look to grow out of it (the centre if it is not on screen)
    function selectionRect() {
        const idx = Browser.currentIndex()
        const view = Browser.viewMode === "list" ? list : (Browser.viewMode === "details" ? details : grid)
        const item = idx >= 0 ? view.itemAtIndex(idx) : null
        if (!item)
            return Qt.rect(win.width / 2 - 24, win.height / 2 - 24, 48, 48)
        const p = item.mapToItem(win.contentItem, 0, 0)
        return Qt.rect(p.x, p.y, item.width, item.height)
    }

    // Space: preview the file; a folder, a file without a preview or several files show their properties
    function toggleQuickLook() {
        if (QuickLook.open) {
            quickLookView.origin = win.selectionRect()
            QuickLook.close()
            return
        }
        if (Browser.selectionCount === 0)
            return
        const path = Browser.selectedPaths[0]
        if (Browser.selectionCount === 1 && !Browser.selectionIsDir && QuickLook.kindOf(path) !== "other") {
            quickLookView.origin = win.selectionRect()
            QuickLook.show(path)
        } else {
            Properties.openPaths(Browser.selectedPaths)
        }
    }

    // With Quick Look open the arrows move it along the files
    Connections {
        target: Browser
        function onSelectionChanged() {
            if (!QuickLook.open)
                return
            if (Browser.selectionCount === 1)
                QuickLook.show(Browser.selectedPaths[0])
            else
                QuickLook.close()
        }
        function onPathChanged() {
            QuickLook.close()
        }
    }

    function moveSelectionByKey(key) {
        const count = Browser.model.count
        if (count <= 0)
            return
        let delta = 0
        if (Browser.viewMode === "grid") {
            const cols = gridColumns()
            if (key === Qt.Key_Left)
                delta = -1
            else if (key === Qt.Key_Right)
                delta = 1
            else if (key === Qt.Key_Up)
                delta = -cols
            else if (key === Qt.Key_Down)
                delta = cols
        } else {
            // list + details
            if (key === Qt.Key_Up || key === Qt.Key_Left)
                delta = -1
            else if (key === Qt.Key_Down || key === Qt.Key_Right)
                delta = 1
        }
        if (delta === 0)
            return
        Browser.moveSelection(delta)
        ensureSelectionVisible()
    }

    ColumnLayout {
        anchors.fill: parent
        spacing: 0

        RowLayout {
            Layout.fillWidth: true
            Layout.fillHeight: true
            spacing: 0

            Rectangle {
                id: sidebar
                Layout.preferredWidth: win.sidebarWidth
                Layout.minimumWidth: win.sidebarNavMinWidth
                Layout.maximumWidth: 480
                Layout.fillHeight: true
                // On the same surface as the toolbar and the frame: one window, with the files card as the only
                // raised piece (a panel of its own made the sidebar look like a separate container)
                color: Theme.chrome
                clip: true

                PlacesRail {
                    anchors.fill: parent
                    model: Browser.places
                    // The computer's own volumes only when turned on in the menu
                    devices: Devices.devices.filter(d => !d.internal || Browser.showDiskVolumes)
                    onPlaceActivated: (path) => win.softNavigate(() => Browser.navigate(path))
                    onPlaceContextRequested: (path, gX, gY) => win.showPlaceContext(path, gX, gY)
                    onDeviceActivated: (id) => Devices.open(id)
                    onDeviceEjectRequested: (id) => {
                        // Leave it first: a folder open on it would keep it busy
                        if (Devices.deviceAt(Browser.currentPath) === id)
                            win.softNavigate(() => Browser.navigate(Browser.places[0].path))
                        Devices.eject(id)
                    }
                }
            }

            // Zero-width seam (transparency made the old 8px gap look like a fat dark bar).
            // Hit target + hover pill float over the tonal edge.
            Item {
                id: splitter
                Layout.preferredWidth: 0
                Layout.fillHeight: true
                z: 20

                Rectangle {
                    anchors.horizontalCenter: parent.horizontalCenter
                    anchors.verticalCenter: parent.verticalCenter
                    width: splitMa.containsMouse || splitMa.pressed ? 3 : 0
                    height: splitMa.pressed ? 56 : 40
                    radius: width / 2
                    color: Theme.primary
                    opacity: splitMa.pressed ? 0.5 : (splitMa.containsMouse ? 0.28 : 0)
                    Behavior on width { NumberAnimation { duration: 140; easing.type: Easing.OutCubic } }
                    Behavior on height { NumberAnimation { duration: 140; easing.type: Easing.OutCubic } }
                    Behavior on opacity { NumberAnimation { duration: 140 } }
                }

                MouseArea {
                    id: splitMa
                    anchors.horizontalCenter: parent.horizontalCenter
                    anchors.top: parent.top
                    anchors.bottom: parent.bottom
                    width: 12
                    cursorShape: Qt.SplitHCursor
                    hoverEnabled: true
                    preventStealing: true

                    property real pressW: 0
                    property real pressX: 0

                    onPressed: (mouse) => {
                        pressW = win.sidebarWidth
                        pressX = mapToItem(win.contentItem, mouse.x, 0).x
                    }
                    onPositionChanged: (mouse) => {
                        if (!pressed)
                            return
                        const x = mapToItem(win.contentItem, mouse.x, 0).x
                        win.sidebarWidth = Math.round(
                            Math.min(480, Math.max(win.sidebarNavMinWidth, pressW + (x - pressX))))
                    }
                }
            }

            // The content: its toolbar (navigation, path, view, menu) over the files
            ColumnLayout {
                Layout.fillWidth: true
                Layout.fillHeight: true
                spacing: 0

                Rectangle {
                    id: toolbar
                    Layout.fillWidth: true
                    Layout.preferredHeight: 64
                    // Over the content only: the sidebar runs the full height beside it, on the same frame
                    color: Theme.chrome
                    z: 30

                    RowLayout {
                        anchors.fill: parent
                        anchors.rightMargin: 12
                        spacing: 0

                        // Navigation buttons on one pill, with the menu button's background
                        Rectangle {
                            Layout.alignment: Qt.AlignVCenter
                            Layout.leftMargin: 8
                            implicitWidth: navRow.implicitWidth
                            implicitHeight: 40
                            radius: height / 2
                            color: Theme.popup

                        Row {
                            id: navRow
                            anchors.verticalCenter: parent.verticalCenter
                            spacing: 0

                            IconButton {
                                icon: "arrow_back"
                                enabled: Browser.canGoBack
                                onClicked: win.softNavigate(() => Browser.goBack())
                            }
                            IconButton {
                                icon: "arrow_forward"
                                enabled: Browser.canGoForward
                                onClicked: win.softNavigate(() => Browser.goForward())
                            }
                            IconButton {
                                visible: Browser.showUpButton
                                icon: "arrow_upward"
                                onClicked: win.softNavigate(() => Browser.goUp())
                            }
                            IconButton {
                                visible: Browser.showNewFolderButton
                                icon: "create_new_folder"
                                onClicked: win.beginCreateFolder()
                            }
                        }
                        }

                        PathBar {
                            id: pathBar
                            Layout.fillWidth: true
                            Layout.preferredHeight: 40
                            Layout.leftMargin: 8
                            Layout.rightMargin: 8
                            barHeight: 40
                            onHistoryStepRequested: (dir) => {
                                if (dir < 0 && Browser.canGoBack)
                                    win.softNavigate(() => Browser.goBack())
                                else if (dir > 0 && Browser.canGoForward)
                                    win.softNavigate(() => Browser.goForward())
                            }
                        }

                        ViewModeSplit {
                            Layout.alignment: Qt.AlignVCenter
                            Layout.preferredHeight: 40
                            Layout.leftMargin: 4
                        }

                        BloomMenu {
                            id: moreMenu
                            Layout.preferredWidth: 40
                            Layout.preferredHeight: 40
                            Layout.maximumHeight: 40
                            Layout.leftMargin: 4
                            Layout.alignment: Qt.AlignVCenter

                            BloomMenu.MenuRow {
                                icon: "undo"
                                label: qsTr("Undo")
                                enabled: Browser.canUndo
                                onClicked: Browser.undo()
                            }
                            BloomMenu.MenuRow {
                                icon: "select_all"
                                label: qsTr("Select all")
                                onClicked: Browser.selectAll()
                            }
                            BloomMenu.MenuRow {
                                icon: "create_new_folder"
                                label: qsTr("New folder")
                                onClicked: win.beginCreateFolder()
                            }
                            BloomMenu.MenuRow {
                                icon: Browser.model.showHidden ? "visibility" : "visibility_off"
                                label: qsTr("Show hidden files")
                                checkable: true
                                checked: Browser.model.showHidden
                                onClicked: Browser.model.showHidden = !Browser.model.showHidden
                            }
                            BloomMenu.MenuRow {
                                icon: "image"
                                label: qsTr("Preview")
                                checkable: true
                                checked: Browser.showImagePreviews
                                onClicked: Browser.showImagePreviews = !Browser.showImagePreviews
                            }
                            BloomMenu.MenuRow {
                                icon: "folder_copy"
                                label: qsTr("Folder previews")
                                checkable: true
                                checked: Browser.showFolderPreviews
                                onClicked: Browser.showFolderPreviews = !Browser.showFolderPreviews
                            }
                            BloomMenu.MenuSlider {
                                icon: "photo_size_select_large"
                                label: qsTr("Size")
                                from: 0
                                to: 4
                                value: Browser.iconSizeStep
                                onValueEdited: (v) => Browser.iconSizeStep = v
                            }
                            BloomMenu.MenuRow {
                                icon: "hard_drive"
                                label: qsTr("Disk volumes")
                                checkable: true
                                checked: Browser.showDiskVolumes
                                onClicked: Browser.showDiskVolumes = !Browser.showDiskVolumes
                            }
                            BloomMenu.MenuRow {
                                icon: "arrow_upward"
                                label: qsTr("Up button")
                                checkable: true
                                checked: Browser.showUpButton
                                onClicked: Browser.showUpButton = !Browser.showUpButton
                            }
                            BloomMenu.MenuRow {
                                icon: "refresh"
                                label: qsTr("Refresh button")
                                checkable: true
                                checked: Browser.showRefreshButton
                                onClicked: Browser.showRefreshButton = !Browser.showRefreshButton
                            }
                            BloomMenu.MenuRow {
                                icon: "create_new_folder"
                                label: qsTr("New folder button")
                                checkable: true
                                checked: Browser.showNewFolderButton
                                onClicked: Browser.showNewFolderButton = !Browser.showNewFolderButton
                            }
                            BloomMenu.MenuRow {
                                icon: "volume_up"
                                label: qsTr("Sounds")
                                checkable: true
                                checked: Browser.soundsEnabled
                                onClicked: Browser.soundsEnabled = !Browser.soundsEnabled
                            }
                        }
                    }
                }

                // Mat in the toolbar's colour so the files pane can float as a rounded card.
                Item {
                    Layout.fillWidth: true
                    Layout.fillHeight: true

                    // Frame around the card (Theme.chrome: transparent when the window itself is the frame).
                    Rectangle {
                        anchors.fill: parent
                        color: Theme.chrome
                    }

                    Rectangle {
                        id: contentPane
                        anchors.fill: parent
                        anchors.margins: 12
                        anchors.leftMargin: 8
                        radius: 10 // match Hyprland decoration.rounding
                        color: Theme.panel
                        clip: true
                        focus: true
                        activeFocusOnTab: true

                        // Single DropArea for the view: Grid/List delegate DropAreas often
                        // never see internal Drag.Automatic events, so resolve the folder
                        // under the cursor here and drive cell dropHover from dropTargetPath.
                        DropArea {
                            id: paneDrop
                            anchors.fill: parent
                            z: 0
                            keys: ["text/uri-list"]
                            onEntered: (drag) => {
                                drag.accept(Qt.MoveAction | Qt.CopyAction)
                                win.dropTargetPath = win.folderUnderPoint(paneDrop, drag.x, drag.y)
                            }
                            onPositionChanged: (drag) => {
                                win.dropTargetPath = win.folderUnderPoint(paneDrop, drag.x, drag.y)
                            }
                            onExited: win.dropTargetPath = ""
                            onDropped: (drop) => {
                                const dest = win.dropTargetPath.length ? win.dropTargetPath : Browser.currentPath
                                win.dropTargetPath = ""
                                win.acceptDropUrls(drop, dest)
                            }
                        }

                        Rectangle {
                            anchors.fill: parent
                            radius: contentPane.radius
                            color: Theme.primaryContainer
                            opacity: paneDrop.containsDrag && !win.dropTargetPath.length ? 0.12 : 0
                            z: 0
                            Behavior on opacity { NumberAnimation { duration: 100 } }
                        }

                    // macOS-style trash strip — only while browsing the trash folder.
                    Rectangle {
                        id: trashBanner
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.top: parent.top
                        height: Browser.inTrash ? 44 : 0
                        visible: height > 0
                        z: 2
                        color: Theme.surfaceContainerHigh
                        topLeftRadius: contentPane.radius
                        topRightRadius: contentPane.radius
                        clip: true

                        Behavior on height {
                            NumberAnimation { duration: 160; easing.type: Easing.OutCubic }
                        }

                        Rectangle {
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.bottom: parent.bottom
                            height: 1
                            color: Theme.outlineVariant
                            opacity: 0.55
                        }

                        RowLayout {
                            anchors.fill: parent
                            anchors.leftMargin: 16
                            anchors.rightMargin: 12
                            spacing: 12

                            MaterialIcon {
                                Layout.alignment: Qt.AlignVCenter
                                icon: "delete"
                                size: 20
                                fill: 0
                                colour: Theme.onSurfaceVariant
                            }
                            StyledText {
                                Layout.fillWidth: true
                                Layout.alignment: Qt.AlignVCenter
                                text: {
                                    if (Browser.trashIsEmpty)
                                        return qsTr("The trash is empty")
                                    const n = Browser.trashCount
                                    const items = n === 1 ? qsTr("1 item") : qsTr("%1 items").arg(n)
                                    const size = Browser.trashStatsBusy && Browser.trashSize === 0
                                        ? qsTr("working out the size…") : Browser.formatSize(Browser.trashSize)
                                    return qsTr("%1 · %2 · they will be deleted permanently").arg(items).arg(size)
                                }
                                color: Theme.onSurfaceVariant
                                font.pixelSize: 13
                                elide: Text.ElideRight
                            }
                            Rectangle {
                                Layout.alignment: Qt.AlignVCenter
                                Layout.preferredHeight: 32
                                Layout.preferredWidth: emptyLabel.implicitWidth + 28
                                radius: 16
                                color: emptyMa.containsMouse ? Theme.error : Qt.alpha(Theme.error, 0.85)
                                opacity: Browser.trashIsEmpty ? 0.38 : 1
                                Behavior on color { ColorAnimation { duration: 80 } }

                                StyledText {
                                    id: emptyLabel
                                    anchors.centerIn: parent
                                    text: qsTr("Empty trash")
                                    color: Theme.onError
                                    font.pixelSize: 13
                                    font.weight: Font.Medium
                                }
                                MouseArea {
                                    id: emptyMa
                                    anchors.fill: parent
                                    enabled: !Browser.trashIsEmpty
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: emptyTrashDialog.open = true
                                }
                            }
                        }
                    }

                    Item {
                        id: viewLayer
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.top: trashBanner.bottom
                        anchors.bottom: parent.bottom
                        z: 1
                        transformOrigin: Item.Center

                        SequentialAnimation {
                            id: diveOutAnim
                            ParallelAnimation {
                                NumberAnimation {
                                    target: viewLayer
                                    property: "opacity"
                                    to: 0
                                    duration: 130
                                    easing.type: Easing.InCubic
                                }
                                NumberAnimation {
                                    target: viewLayer
                                    property: "scale"
                                    to: 1.07
                                    duration: 150
                                    easing.type: Easing.InCubic
                                }
                            }
                            ScriptAction {
                                script: {
                                    win.suppressViewAnim = true
                                    Browser.openPath(win.pendingNavPath)
                                    win.suppressViewAnim = false
                                    viewLayer.scale = 0.93
                                    diveInAnim.restart()
                                }
                            }
                        }
                        ParallelAnimation {
                            id: diveInAnim
                            NumberAnimation {
                                target: viewLayer
                                property: "opacity"
                                to: 1
                                duration: 200
                                easing.type: Easing.OutCubic
                            }
                            NumberAnimation {
                                target: viewLayer
                                property: "scale"
                                to: 1
                                duration: 240
                                easing.type: Easing.OutBack
                                easing.overshoot: 1.2
                            }
                            onFinished: win.navBusy = false
                        }
                        SequentialAnimation {
                            id: softOutAnim
                            ParallelAnimation {
                                NumberAnimation {
                                    target: viewLayer
                                    property: "opacity"
                                    to: 0
                                    duration: 100
                                    easing.type: Easing.InCubic
                                }
                                NumberAnimation {
                                    target: viewLayer
                                    property: "scale"
                                    to: 0.97
                                    duration: 100
                                    easing.type: Easing.InCubic
                                }
                            }
                            ScriptAction {
                                script: {
                                    win.suppressViewAnim = true
                                    if (typeof win.pendingSoftNav === "function")
                                        win.pendingSoftNav()
                                    win.pendingSoftNav = null
                                    win.suppressViewAnim = false
                                    viewLayer.scale = 1.03
                                    softInAnim.restart()
                                }
                            }
                        }
                        ParallelAnimation {
                            id: softInAnim
                            NumberAnimation {
                                target: viewLayer
                                property: "opacity"
                                to: 1
                                duration: 160
                                easing.type: Easing.OutCubic
                            }
                            NumberAnimation {
                                target: viewLayer
                                property: "scale"
                                to: 1
                                duration: 180
                                easing.type: Easing.OutCubic
                            }
                            onFinished: win.navBusy = false
                        }

                        ListView {
                            id: list
                            anchors.fill: parent
                            anchors.margins: 8
                            visible: Browser.viewMode === "list"
                            clip: true
                            model: Browser.model
                            spacing: 2
                            boundsBehavior: Flickable.StopAtBounds
                            interactive: !listMarquee.selecting

                            TapHandler {
                                acceptedButtons: Qt.RightButton
                                onTapped: (eventPoint) => {
                                    const g = list.mapToGlobal(eventPoint.position.x, eventPoint.position.y)
                                    win.showEmptyContext(g.x, g.y)
                                }
                            }

                            // Empty-area marquee: press on a row → mouse.accepted=false so FileRow gets it.
                            MouseArea {
                                id: listMarquee
                                anchors.fill: parent
                                acceptedButtons: Qt.LeftButton
                                preventStealing: selecting
                                z: 1

                                property real ox: 0
                                property real oy: 0
                                property real cx: 0
                                property real cy: 0
                                property bool selecting: false
                                property bool additive: false
                                property bool owned: false
                                property var basePaths: []

                                function syncSelection() {
                                    const mx = Math.min(ox, cx)
                                    const my = Math.min(oy, cy)
                                    const mw = Math.abs(cx - ox)
                                    const mh = Math.abs(cy - oy)
                                    win.applyMarqueeSelection(list, mx, my, mw, mh, basePaths)
                                }

                                Rectangle {
                                    visible: listMarquee.selecting
                                    x: Math.min(listMarquee.ox, listMarquee.cx)
                                    y: Math.min(listMarquee.oy, listMarquee.cy)
                                    width: Math.abs(listMarquee.cx - listMarquee.ox)
                                    height: Math.abs(listMarquee.cy - listMarquee.oy)
                                    color: Qt.alpha(Theme.primary, 0.18)
                                    border.width: 1
                                    border.color: Qt.alpha(Theme.primary, 0.55)
                                    radius: 4
                                    z: 10
                                }

                                onPressed: (mouse) => {
                                    const p = list.contentItem.mapFromItem(listMarquee, mouse.x, mouse.y)
                                    if (list.itemAt(p.x, p.y)) {
                                        owned = false
                                        mouse.accepted = false
                                        return
                                    }
                                    owned = true
                                    selecting = false
                                    additive = !!(mouse.modifiers & Qt.ControlModifier)
                                    basePaths = additive ? Browser.selectedPaths.slice() : []
                                    ox = cx = mouse.x
                                    oy = cy = mouse.y
                                }
                                onPositionChanged: (mouse) => {
                                    if (!owned || !pressed)
                                        return
                                    cx = mouse.x
                                    cy = mouse.y
                                    const dx = cx - ox
                                    const dy = cy - oy
                                    if (!selecting && (dx * dx + dy * dy) >= 16)
                                        selecting = true
                                    if (selecting)
                                        syncSelection()
                                }
                                onReleased: (mouse) => {
                                    if (!owned) {
                                        selecting = false
                                        return
                                    }
                                    if (selecting)
                                        syncSelection()
                                    else
                                        Browser.clearSelection()
                                    selecting = false
                                    owned = false
                                    basePaths = []
                                }
                                onCanceled: {
                                    selecting = false
                                    owned = false
                                    basePaths = []
                                }
                            }

                            delegate: Item {
                                id: rowWrap
                                required property string name
                                required property string path
                                required property bool isDir
                                required property bool isHidden
                            required property string iconName
                            required property bool isImage
                            required property bool canPreview
                            required property string version

                            width: ListView.view.width
                            height: fileRow.height

                            FileRow {
                                id: fileRow
                                anchors.left: parent.left
                                anchors.right: parent.right
                                name: rowWrap.name
                                path: rowWrap.path
                                isDir: rowWrap.isDir
                                iconName: rowWrap.iconName
                                isImage: rowWrap.isImage
                                canPreview: rowWrap.canPreview
                                version: rowWrap.version
                                selected: Browser.selectedPaths.indexOf(rowWrap.path) >= 0
                                dropHover: rowWrap.isDir && rowWrap.path === win.dropTargetPath
                                opacity: rowWrap.isHidden ? 0.55 : 1
                                onActivated: {
                                    if (rowWrap.isDir) {
                                        win.enterFolder(rowWrap.path)
                                    } else if (Pick.active && Pick.mode === "file") {
                                        Pick.confirmPaths([rowWrap.path])
                                    } else if (!Pick.active) {
                                        Browser.openPath(rowWrap.path)
                                    }
                                }
                                onRenameRequested: {
                                    if (!Pick.active)
                                        win.beginRename()
                                }
                                onContextMenuRequested: (gX, gY) => win.showItemContext(gX, gY)
                            }
                        }
                    }

                        GridView {
                            id: grid
                            anchors.fill: parent
                            anchors.margins: 12
                            visible: Browser.viewMode === "grid"
                            clip: true
                            model: Browser.model
                            cellWidth: Browser.iconSize * 2
                            cellHeight: Browser.iconSize * 2 + 6
                            boundsBehavior: Flickable.StopAtBounds
                            interactive: !gridMarquee.selecting

                            TapHandler {
                                acceptedButtons: Qt.RightButton
                                onTapped: (eventPoint) => {
                                    const g = grid.mapToGlobal(eventPoint.position.x, eventPoint.position.y)
                                    win.showEmptyContext(g.x, g.y)
                                }
                            }

                            // Empty-area marquee: press on a cell → mouse.accepted=false so FileCell gets it.
                            MouseArea {
                                id: gridMarquee
                                anchors.fill: parent
                                acceptedButtons: Qt.LeftButton
                                preventStealing: selecting
                                z: 1

                                property real ox: 0
                                property real oy: 0
                                property real cx: 0
                                property real cy: 0
                                property bool selecting: false
                                property bool additive: false
                                property bool owned: false
                                property var basePaths: []

                                function syncSelection() {
                                    const mx = Math.min(ox, cx)
                                    const my = Math.min(oy, cy)
                                    const mw = Math.abs(cx - ox)
                                    const mh = Math.abs(cy - oy)
                                    win.applyMarqueeSelection(grid, mx, my, mw, mh, basePaths)
                                }

                                Rectangle {
                                    visible: gridMarquee.selecting
                                    x: Math.min(gridMarquee.ox, gridMarquee.cx)
                                    y: Math.min(gridMarquee.oy, gridMarquee.cy)
                                    width: Math.abs(gridMarquee.cx - gridMarquee.ox)
                                    height: Math.abs(gridMarquee.cy - gridMarquee.oy)
                                    color: Qt.alpha(Theme.primary, 0.18)
                                    border.width: 1
                                    border.color: Qt.alpha(Theme.primary, 0.55)
                                    radius: 4
                                    z: 10
                                }

                                onPressed: (mouse) => {
                                    const p = grid.contentItem.mapFromItem(gridMarquee, mouse.x, mouse.y)
                                    if (grid.itemAt(p.x, p.y)) {
                                        owned = false
                                        mouse.accepted = false
                                        return
                                    }
                                    owned = true
                                    selecting = false
                                    additive = !!(mouse.modifiers & Qt.ControlModifier)
                                    basePaths = additive ? Browser.selectedPaths.slice() : []
                                    ox = cx = mouse.x
                                    oy = cy = mouse.y
                                }
                                onPositionChanged: (mouse) => {
                                    if (!owned || !pressed)
                                        return
                                    cx = mouse.x
                                    cy = mouse.y
                                    const dx = cx - ox
                                    const dy = cy - oy
                                    if (!selecting && (dx * dx + dy * dy) >= 16)
                                        selecting = true
                                    if (selecting)
                                        syncSelection()
                                }
                                onReleased: (mouse) => {
                                    if (!owned) {
                                        selecting = false
                                        return
                                    }
                                    if (selecting)
                                        syncSelection()
                                    else
                                        Browser.clearSelection()
                                    selecting = false
                                    owned = false
                                    basePaths = []
                                }
                                onCanceled: {
                                    selecting = false
                                    owned = false
                                    basePaths = []
                                }
                            }

                            delegate: Item {
                                id: cellWrap
                                required property string name
                                required property string path
                                required property bool isDir
                                required property bool isHidden
                                required property string iconName
                                required property bool isImage
                                required property bool canPreview
                                required property string version

                                width: grid.cellWidth
                                height: grid.cellHeight

                                FileCell {
                                    anchors.centerIn: parent
                                    name: cellWrap.name
                                    path: cellWrap.path
                                    isDir: cellWrap.isDir
                                    iconName: cellWrap.iconName
                                    isImage: cellWrap.isImage
                                    canPreview: cellWrap.canPreview
                                    version: cellWrap.version
                                    selected: Browser.selectedPaths.indexOf(cellWrap.path) >= 0
                                    dropHover: cellWrap.isDir && cellWrap.path === win.dropTargetPath
                                    opacity: cellWrap.isHidden ? 0.55 : 1
                                    onActivated: {
                                        if (cellWrap.isDir) {
                                            win.enterFolder(cellWrap.path)
                                        } else if (Pick.active && Pick.mode === "file") {
                                            Pick.confirmPaths([cellWrap.path])
                                        } else if (!Pick.active) {
                                            Browser.openPath(cellWrap.path)
                                        }
                                    }
                                    onRenameRequested: {
                                        if (!Pick.active)
                                            win.beginRename()
                                    }
                                    onContextMenuRequested: (gX, gY) => win.showItemContext(gX, gY)
                                }
                            }
                        }

                        Column {
                            id: detailsPane
                            anchors.fill: parent
                            anchors.margins: 8
                            visible: Browser.viewMode === "details"
                            spacing: 0

                            // Column headers
                            Item {
                                width: parent.width
                                height: 28

                                RowLayout {
                                    anchors.fill: parent
                                    anchors.leftMargin: 10
                                    anchors.rightMargin: 12
                                    spacing: 8

                                    Item { Layout.preferredWidth: 20 }
                                    SortHeader {
                                        Layout.fillWidth: true
                                        key: "name"
                                        label: qsTr("Name")
                                    }
                                    SortHeader {
                                        Layout.preferredWidth: 88
                                        key: "size"
                                        label: qsTr("Size")
                                        alignRight: true
                                    }
                                    SortHeader {
                                        Layout.preferredWidth: 132
                                        key: "modified"
                                        label: qsTr("Modified")
                                        alignRight: true
                                    }
                                }

                                Rectangle {
                                    anchors.left: parent.left
                                    anchors.right: parent.right
                                    anchors.bottom: parent.bottom
                                    anchors.leftMargin: 8
                                    anchors.rightMargin: 8
                                    height: 1
                                    color: Theme.outlineVariant
                                    opacity: 0.45
                                }
                            }

                            ListView {
                                id: details
                                width: parent.width
                                height: parent.height - 28
                                clip: true
                                model: Browser.model
                                spacing: 0
                                boundsBehavior: Flickable.StopAtBounds
                                interactive: !detailsMarquee.selecting

                                TapHandler {
                                    acceptedButtons: Qt.RightButton
                                    onTapped: (eventPoint) => {
                                        const g = details.mapToGlobal(eventPoint.position.x, eventPoint.position.y)
                                        win.showEmptyContext(g.x, g.y)
                                    }
                                }

                                MouseArea {
                                    id: detailsMarquee
                                    anchors.fill: parent
                                    acceptedButtons: Qt.LeftButton
                                    preventStealing: selecting
                                    z: 1

                                    property real ox: 0
                                    property real oy: 0
                                    property real cx: 0
                                    property real cy: 0
                                    property bool selecting: false
                                    property bool additive: false
                                    property bool owned: false
                                    property var basePaths: []

                                    function syncSelection() {
                                        const mx = Math.min(ox, cx)
                                        const my = Math.min(oy, cy)
                                        const mw = Math.abs(cx - ox)
                                        const mh = Math.abs(cy - oy)
                                        win.applyMarqueeSelection(details, mx, my, mw, mh, basePaths)
                                    }

                                    Rectangle {
                                        visible: detailsMarquee.selecting
                                        x: Math.min(detailsMarquee.ox, detailsMarquee.cx)
                                        y: Math.min(detailsMarquee.oy, detailsMarquee.cy)
                                        width: Math.abs(detailsMarquee.cx - detailsMarquee.ox)
                                        height: Math.abs(detailsMarquee.cy - detailsMarquee.oy)
                                        color: Qt.alpha(Theme.primary, 0.18)
                                        border.width: 1
                                        border.color: Qt.alpha(Theme.primary, 0.55)
                                        radius: 4
                                        z: 10
                                    }

                                    onPressed: (mouse) => {
                                        const p = details.contentItem.mapFromItem(detailsMarquee, mouse.x, mouse.y)
                                        if (details.itemAt(p.x, p.y)) {
                                            owned = false
                                            mouse.accepted = false
                                            return
                                        }
                                        owned = true
                                        selecting = false
                                        additive = !!(mouse.modifiers & Qt.ControlModifier)
                                        basePaths = additive ? Browser.selectedPaths.slice() : []
                                        ox = cx = mouse.x
                                        oy = cy = mouse.y
                                    }
                                    onPositionChanged: (mouse) => {
                                        if (!owned || !pressed)
                                            return
                                        cx = mouse.x
                                        cy = mouse.y
                                        const dx = cx - ox
                                        const dy = cy - oy
                                        if (!selecting && (dx * dx + dy * dy) >= 16)
                                            selecting = true
                                        if (selecting)
                                            syncSelection()
                                    }
                                    onReleased: (mouse) => {
                                        if (!owned) {
                                            selecting = false
                                            return
                                        }
                                        if (selecting)
                                            syncSelection()
                                        else
                                            Browser.clearSelection()
                                        selecting = false
                                        owned = false
                                        basePaths = []
                                    }
                                    onCanceled: {
                                        selecting = false
                                        owned = false
                                        basePaths = []
                                    }
                                }

                                delegate: Item {
                                    id: detailsWrap
                                    required property int index
                                    required property string name
                                    required property string path
                                    required property bool isDir
                                    required property bool isHidden
                                    required property string iconName
                                    required property bool isImage
                                    required property bool canPreview
                                    required property string version
                                    required property real size
                                    required property string modifiedText

                                    width: ListView.view.width
                                    height: fileDetails.height

                                    FileDetailsRow {
                                        id: fileDetails
                                        striped: detailsWrap.index % 2 === 1
                                        anchors.left: parent.left
                                        anchors.right: parent.right
                                        name: detailsWrap.name
                                        path: detailsWrap.path
                                        isDir: detailsWrap.isDir
                                        iconName: detailsWrap.iconName
                                        isImage: detailsWrap.isImage
                                        canPreview: detailsWrap.canPreview
                                        version: detailsWrap.version
                                        sizeText: Browser.formatSize(detailsWrap.size)
                                        modifiedText: detailsWrap.modifiedText
                                        selected: Browser.selectedPaths.indexOf(detailsWrap.path) >= 0
                                        dropHover: detailsWrap.isDir && detailsWrap.path === win.dropTargetPath
                                        opacity: detailsWrap.isHidden ? 0.55 : 1
                                        onActivated: {
                                            if (detailsWrap.isDir) {
                                                win.enterFolder(detailsWrap.path)
                                            } else if (Pick.active && Pick.mode === "file") {
                                                Pick.confirmPaths([detailsWrap.path])
                                            } else if (!Pick.active) {
                                                Browser.openPath(detailsWrap.path)
                                            }
                                        }
                                        onRenameRequested: {
                                            if (!Pick.active)
                                                win.beginRename()
                                        }
                                        onContextMenuRequested: (gX, gY) => win.showItemContext(gX, gY)
                                    }
                                }
                            }
                        }

                        StyledText {
                            anchors.centerIn: parent
                            visible: {
                                if (Browser.viewMode === "list")
                                    return list.count === 0
                                if (Browser.viewMode === "details")
                                    return details.count === 0
                                return grid.count === 0
                            }
                            text: qsTr("Empty folder")
                            color: Theme.onSurfaceVariant
                            font.pixelSize: 14
                        }
                    }
                    }
                }
            }
        }

        // Portal / CLI pick chrome
        Rectangle {
            visible: Pick.active
            Layout.fillWidth: true
            Layout.preferredHeight: Pick.mode === "save" ? 72 : 64
            color: Theme.chrome

            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: 16
                anchors.rightMargin: 16
                anchors.topMargin: 10
                anchors.bottomMargin: 10
                spacing: 12

                TextField {
                    id: saveNameField
                    visible: Pick.mode === "save"
                    Layout.fillWidth: true
                    Layout.preferredHeight: 44
                    text: Pick.suggestedName
                    placeholderText: qsTr("File name")
                    color: Theme.onSurface
                    placeholderTextColor: Theme.onSurfaceVariant
                    selectedTextColor: Theme.onPrimary
                    selectionColor: Theme.primary
                    font.pixelSize: 14
                    leftPadding: 14
                    rightPadding: 14
                    background: Rectangle {
                        radius: 12
                        color: Theme.surfaceContainerHighest
                    }
                    onTextChanged: Pick.suggestedName = text
                    Keys.onReturnPressed: {
                        if (Pick.canConfirm)
                            Pick.confirm()
                    }
                }

                Item {
                    visible: Pick.mode !== "save"
                    Layout.fillWidth: true
                }

                Rectangle {
                    Layout.preferredWidth: cancelLabel.implicitWidth + 28
                    Layout.preferredHeight: 40
                    radius: 20
                    color: Theme.surfaceContainerHighest

                    Text {
                        id: cancelLabel
                        anchors.centerIn: parent
                        text: qsTr("Cancel")
                        color: Theme.onSurface
                        font.pixelSize: 14
                    }
                    StateLayer {
                        anchors.fill: parent
                        radius: parent.radius
                        onClicked: Pick.cancel()
                    }
                }

                Rectangle {
                    Layout.preferredWidth: Math.max(acceptLabel.implicitWidth + 28, 96)
                    Layout.preferredHeight: 40
                    radius: 20
                    color: Pick.canConfirm ? Theme.primary : Theme.surfaceContainerHighest
                    opacity: Pick.canConfirm ? 1 : 0.55

                    Text {
                        id: acceptLabel
                        anchors.centerIn: parent
                        text: Pick.acceptLabel
                        color: Pick.canConfirm ? Theme.onPrimary : Theme.onSurfaceVariant
                        font.pixelSize: 14
                        font.weight: Font.Medium
                    }
                    StateLayer {
                        anchors.fill: parent
                        radius: parent.radius
                        disabled: !Pick.canConfirm
                        onClicked: Pick.confirm()
                    }
                }
            }
        }
    }

    FileContextMenu {
        id: ctxMenu
        win: win
        iconPicker: iconPicker
    }

    TaskToast {
        id: taskToast
        busy: Archive.busy
        busyText: Archive.taskText
        busyDetail: Archive.progress >= 0
                    ? Math.round(Archive.progress * 100) + " %" + (Archive.detail.length ? " · " + Archive.detail : "")
                    : Archive.detail
        onCancelRequested: Archive.cancel()
    }
    // Bottom-edge bar for big jobs (shown only if the job lasts a moment)
    ProgressStrip {
        busy: Archive.busy
        progress: Archive.progress
    }
    Connections {
        target: Devices
        function onOpened(path) {
            win.softNavigate(() => Browser.navigate(path))
        }
        function onErrorOccurred(message) {
            taskToast.show(message, true)
        }
        function onEjected(label) {
            taskToast.show(qsTr("%1 can be removed now").arg(label), false)
        }
        function onDisconnected(label) {
            taskToast.show(qsTr("Disconnected from %1").arg(label), false)
        }
        function onCredentialsRequested(host, user, retry) {
            credentialsDialog.begin(host, user, retry)
        }
    }
    Connections {
        target: Archive
        function onFinished(ok, message, resultPath) {
            taskToast.show(message, !ok && message !== qsTr("Cancelled"))
        }
    }

    IconPicker {
        id: iconPicker
    }

    PropertiesDialog {
        id: propertiesDialog
    }

    OpenWithDialog {
        id: openWithDialog
    }

    QuickLookView {
        id: quickLookView
    }

    EmptyTrashDialog {
        id: emptyTrashDialog
    }

    // Development (SEEKER_SHOT_OPEN, see main.cpp): a dialog open for the screenshot, on the first item of the folder
    Timer {
        running: DevShotOpen.length > 0
        interval: 900
        onTriggered: {
            const first = Browser.pathAt(0)
            if (DevShotOpen === "name")
                nameDialog.begin("create", qsTr("New folder"))
            else if (DevShotOpen === "credentials")
                credentialsDialog.begin("192.168.1.20:2121", "", false)
            else if (DevShotOpen === "trash")
                emptyTrashDialog.open = true
            else if (DevShotOpen === "icon")
                iconPicker.begin(first)
            else if (DevShotOpen === "properties")
                Properties.openPaths([first])
            else if (DevShotOpen === "openwith")
                OpenWith.openPath(Browser.pathAt(4))
            else if (DevShotOpen.startsWith("look:")) {
                // look:<index> previews that item
                Browser.selectIndex(parseInt(DevShotOpen.slice(5)))
                win.toggleQuickLook()
            }
            else if (DevShotOpen === "menu")
                win.showEmptyContext(500, 300)
            else if (DevShotOpen === "itemmenu") {
                Browser.selectIndex(4)
                win.showItemContext(500, 200)
            }
        }
    }

    NameDialog {
        id: nameDialog
    }

    CredentialsDialog {
        id: credentialsDialog
    }

    readonly property bool navEnabled: !nameDialog.open && !credentialsDialog.open && !iconPicker.open && !emptyTrashDialog.open && !Properties.open && !OpenWith.open && !pathBar.editing && !ctxMenu.open

    readonly property bool nameDialogOpen: nameDialog.open
    readonly property bool addressEditing: pathBar.editing
    readonly property bool credentialsOpen: credentialsDialog.open

    KeyBindings {
        win: win
        navEnabled: win.navEnabled
        editEnabled: !nameDialog.open && !credentialsDialog.open && !iconPicker.open
    }

    Component.onCompleted: {
        if (Pick.active && Pick.mode === "save")
            Qt.callLater(() => {
                saveNameField.forceActiveFocus()
                saveNameField.selectAll()
            })
    }

    // Dismiss address-bar edit when pressing outside it (don't steal the click).
    MouseArea {
        anchors.fill: parent
        z: 90
        enabled: pathBar.editing && !nameDialog.open
        visible: enabled
        propagateComposedEvents: true
        onPressed: (mouse) => {
            const p = mapToItem(pathBar, mouse.x, mouse.y)
            const inside = p.x >= 0 && p.y >= 0 && p.x <= pathBar.width && p.y <= pathBar.height
            if (!inside)
                pathBar.cancelEdit()
            mouse.accepted = false
        }
    }
}
