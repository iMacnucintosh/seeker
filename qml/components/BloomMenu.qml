import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

// Bloom ⋮ menu — visual = Sylenara.Blobs when installed (BlobBloom), else a plain panel; interaction on Overlay.
// One panel MouseArea owns hover+click (per-row MouseAreas stole containsMouse
// in the gaps, which closed the bloom / dropped the blob background mid-travel).
Item {
    id: root

    property bool open: false
    property int padding: 14
    property real animDriver: 0
    default property alias content: menuCol.data

    readonly property int corner: 16
    readonly property int spaceSm: 8
    readonly property int chrome: 40
    readonly property real openWidth: Math.max(menuCol.implicitWidth, 268) + padding * 2
    readonly property real openHeight: menuCol.implicitHeight + padding * 2

    // Only the ⋮ button + the full overlay panel. Gaps between rows stay inside panelMa.
    readonly property bool hovering: btn.containsMouse || panelMa.containsMouse
    property bool suppressHover: false

    implicitWidth: chrome
    implicitHeight: chrome
    width: chrome
    height: chrome
    clip: false
    z: open ? 40 : 0

    function syncOverlay() {
        if (!Overlay.overlay)
            return

        const b = root.mapToItem(Overlay.overlay, 0, 0)
        const expanded = root.open || root.animDriver > 0.01

        const contentRight = expanded ? (b.x + root.spaceSm) : (b.x + root.width)
        const contentLeft = expanded ? (contentRight - root.openWidth) : b.x
        const contentTop = b.y
        const contentBottom = expanded ? (b.y + root.openHeight) : (b.y + root.height)

        const left = Math.min(contentLeft, b.x)
        const top = Math.min(contentTop, b.y)
        const right = Math.max(contentRight, b.x + root.width)
        const bottom = Math.max(contentBottom, b.y + root.height)

        const pad = 6
        hitLayer.x = left - pad
        hitLayer.y = top - pad
        hitLayer.width = Math.max(0, right - left) + pad * 2
        hitLayer.height = Math.max(0, bottom - top) + pad * 2

        menuHost.anchors.leftMargin = root.padding + (contentLeft - hitLayer.x)
        menuHost.anchors.topMargin = root.padding + (contentTop - hitLayer.y)
        menuHost.anchors.rightMargin = root.padding + ((hitLayer.x + hitLayer.width) - contentRight)
        menuHost.anchors.bottomMargin = root.padding + ((hitLayer.y + hitLayer.height) - contentBottom)
    }

    function syncHoverOpen() {
        if (!hovering) {
            menuHost.clearHover()
            suppressHover = false
            if (open)
                closeTimer.restart()
            return
        }
        closeTimer.stop()
        if (suppressHover)
            return
        if (!open) {
            open = true
            syncOverlay()
        }
    }

    function closeMenu() {
        closeTimer.stop()
        menuHost.clearHover()
        open = false
    }

    onHoveringChanged: syncHoverOpen()
    onOpenChanged: {
        if (open) {
            syncOverlay()
        } else {
            menuHost.clearHover()
            Qt.callLater(syncOverlay)
        }
    }
    onOpenWidthChanged: if (open) syncOverlay()
    onOpenHeightChanged: if (open) syncOverlay()

    Timer {
        id: closeTimer
        interval: 280
        onTriggered: {
            if (!root.hovering)
                root.closeMenu()
        }
    }

    // --- Visual bloom (toolbar-local) ---
    Rectangle {
        id: crispBtn
        anchors.fill: parent
        radius: root.corner
        color: Theme.popup
        opacity: root.open || root.animDriver > 0 ? 0 : 1
        z: 0
        Behavior on opacity { NumberAnimation { duration: 120 } }
    }

    // What the bloom looks like: the blobs, or a plain panel without them
    Loader {
        anchors.fill: parent
        z: 1
        opacity: root.open || root.animDriver > 0 ? 1 : 0
        Behavior on opacity { NumberAnimation { duration: 120 } }
        Component.onCompleted: {
            if (BlobsAvailable)
                setSource("BlobBloom.qml", { target: rect, fromButton: true, radius: root.corner })
            else
                sourceComponent = plainLook
        }
    }


    Component {
        id: plainLook
        Item {
            Rectangle {
                anchors.fill: parent
                radius: root.corner
                color: Theme.popup
            }
            Rectangle {
                x: rect.x
                y: rect.y
                width: rect.width
                height: rect.height
                radius: root.corner
                color: Theme.popup
            }
        }
    }

    // The bloom's geometry (animated); BlobBloom or the plain panel draws it
    Item {
        id: rect
        anchors.right: parent.right
        anchors.top: parent.top
        implicitWidth: parent.width
        implicitHeight: parent.height
        width: implicitWidth
        height: implicitHeight

        states: State {
            name: "open"
            when: root.open
            PropertyChanges {
                rect.anchors.rightMargin: root.width - root.spaceSm
                rect.anchors.topMargin: 0
                rect.implicitWidth: root.openWidth
                rect.implicitHeight: root.openHeight
                root.animDriver: 1
            }
        }

        transitions: Transition {
            NumberAnimation {
                properties: "rightMargin,implicitWidth"
                duration: 280
                easing.type: Easing.OutCubic
            }
            NumberAnimation {
                properties: "topMargin,implicitHeight"
                duration: 350
                easing.type: Easing.BezierSpline
                easing.bezierCurve: [0.42, 1.67, 0.21, 0.9, 1, 1]
            }
            NumberAnimation {
                properties: "animDriver"
                duration: 200
                easing.type: Easing.OutCubic
            }
        }
    }

    MouseArea {
        id: btn
        anchors.fill: parent
        hoverEnabled: true
        acceptedButtons: Qt.NoButton
        cursorShape: Qt.PointingHandCursor
        z: 2
        onContainsMouseChanged: root.syncHoverOpen()

        MaterialIcon {
            anchors.centerIn: parent
            icon: "more_vert"
            size: 22
            colour: Theme.onSurface
        }
    }

    // --- Overlay: dismiss outside + interactive panel ---
    Item {
        id: dismissMask
        function contains(point) {
            if (!root.open || hitLayer.width <= 0)
                return true
            const p = hitLayer.mapFromItem(dismiss, point.x, point.y)
            const pad = 10
            const inside = p.x >= -pad && p.y >= -pad
                        && p.x <= hitLayer.width + pad && p.y <= hitLayer.height + pad
            return !inside
        }
    }

    MouseArea {
        id: dismiss
        parent: Overlay.overlay
        anchors.fill: parent
        enabled: root.open
        visible: root.open
        z: 0
        hoverEnabled: false
        containmentMask: dismissMask
        onClicked: root.closeMenu()
    }

    Item {
        id: hitLayer
        parent: Overlay.overlay
        z: 1
        visible: root.open || root.animDriver > 0
        clip: true

        Item {
            id: menuHost
            anchors.fill: parent
            anchors.leftMargin: root.padding
            anchors.rightMargin: root.padding
            anchors.topMargin: root.padding
            anchors.bottomMargin: root.padding
            // Follow the bloom driver so labels don't sit at full size while the
            // blob is still growing/shrinking (hitLayer uses final geometry).
            // panelMa is a sibling on top, so fade does not block hover/click.
            opacity: root.animDriver
            visible: root.animDriver > 0.01
            z: 0

            property Item hoverItem: null

            function clearHover() {
                hoverItem = null
            }

            function rowAtFromPanel(px, py) {
                const p = menuCol.mapFromItem(panelMa, px, py)
                for (let i = 0; i < menuCol.children.length; ++i) {
                    const it = menuCol.children[i]
                    if (!it)
                        continue
                    const interactive = typeof it.clicked === "function"
                        || typeof it.applyAt === "function"
                    if (!interactive)
                        continue
                    if (p.x >= 0 && p.x < menuCol.width
                            && p.y >= it.y && p.y < it.y + it.height)
                        return it
                }
                return null
            }

            function setHoverFromPanel(px, py) {
                const found = rowAtFromPanel(px, py)
                // No hover chrome on disabled rows.
                const target = (found && found.enabled) ? found : null
                if (hoverItem === target)
                    return
                hoverItem = target
                if (target) {
                    hoverPill.y = target.y
                    hoverPill.height = target.height
                }
            }

            function activateAt(px, py) {
                const found = rowAtFromPanel(px, py)
                if (!found || !found.enabled)
                    return
                if (typeof found.applyAt === "function") {
                    const local = found.mapFromItem(panelMa, px, py)
                    found.applyAt(local.x, local.y)
                    return
                }
                found.clicked()
                // Keep open for toggles so the switch state is visible.
                if (found.checkable)
                    return
                root.suppressHover = true
                root.closeMenu()
            }

            function scrubAt(px, py) {
                const found = sliding ? hoverItem : rowAtFromPanel(px, py)
                if (!found || !found.enabled || typeof found.applyAt !== "function")
                    return false
                hoverItem = found
                hoverPill.y = found.y
                hoverPill.height = found.height
                const local = found.mapFromItem(panelMa, px, py)
                found.applyAt(local.x, local.y)
                return true
            }

            property bool sliding: false

            Rectangle {
                id: hoverPill
                width: parent.width
                height: 40
                radius: 12
                color: {
                    if (!menuHost.hoverItem)
                        return Theme.surfaceContainerHighest
                    if (menuHost.hoverItem.dangerous)
                        return Qt.alpha(Theme.error, 0.16)
                    return Theme.surfaceContainerHighest
                }
                opacity: menuHost.hoverItem ? 1 : 0
                z: 0

                Behavior on y {
                    NumberAnimation { duration: 160; easing.type: Easing.OutCubic }
                }
                Behavior on height {
                    NumberAnimation { duration: 120; easing.type: Easing.OutCubic }
                }
                Behavior on opacity {
                    NumberAnimation { duration: 100; easing.type: Easing.OutCubic }
                }
                Behavior on color {
                    ColorAnimation { duration: 120 }
                }
            }

            Column {
                id: menuCol
                width: parent.width
                spacing: 2
                z: 1
            }
        }

        // Single hit target on top — never loses containsMouse between rows.
        MouseArea {
            id: panelMa
            anchors.fill: parent
            enabled: root.open
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            z: 2
            onContainsMouseChanged: {
                if (!containsMouse) {
                    menuHost.sliding = false
                    menuHost.clearHover()
                }
                root.syncHoverOpen()
            }
            onPressed: (mouse) => {
                const found = menuHost.rowAtFromPanel(mouse.x, mouse.y)
                if (found && found.enabled && typeof found.applyAt === "function") {
                    menuHost.sliding = true
                    menuHost.scrubAt(mouse.x, mouse.y)
                }
            }
            onPositionChanged: (mouse) => {
                if (menuHost.sliding && pressed)
                    menuHost.scrubAt(mouse.x, mouse.y)
                else
                    menuHost.setHoverFromPanel(mouse.x, mouse.y)
            }
            onReleased: () => { menuHost.sliding = false }
            onCanceled: () => { menuHost.sliding = false }
            onEntered: menuHost.setHoverFromPanel(mouseX, mouseY)
            onClicked: (mouse) => {
                if (menuHost.sliding) {
                    menuHost.sliding = false
                    return
                }
                menuHost.activateAt(mouse.x, mouse.y)
            }
        }
    }

    Connections {
        target: Overlay.overlay
        function onWidthChanged() { if (root.open) root.syncOverlay() }
        function onHeightChanged() { if (root.open) root.syncOverlay() }
    }

    component MenuRow: Item {
        id: row
        property string icon: ""
        property string label: ""
        property bool dangerous: false
        property bool checkable: false
        property bool checked: false
        // Item.enabled is the source of truth; keep opacity in sync.
        signal clicked()

        width: parent ? parent.width : 268
        height: 40
        opacity: enabled ? 1 : 0.38

        Row {
            id: labelRow
            anchors.fill: parent
            anchors.leftMargin: 10
            anchors.rightMargin: 10
            spacing: 10

            MaterialIcon {
                anchors.verticalCenter: parent.verticalCenter
                width: 22
                icon: row.icon
                size: 20
                colour: row.dangerous ? Theme.error : Theme.onSurfaceVariant
            }
            StyledText {
                anchors.verticalCenter: parent.verticalCenter
                width: Math.max(0, labelRow.width - 32 - (row.checkable ? 28 : 0))
                text: row.label
                color: row.dangerous ? Theme.error : Theme.onSurface
                font.pixelSize: 14
                elide: Text.ElideRight
            }
            MaterialIcon {
                anchors.verticalCenter: parent.verticalCenter
                visible: row.checkable
                width: 22
                icon: row.checked ? "toggle_on" : "toggle_off"
                size: 22
                fill: row.checked ? 1 : 0
                colour: row.checked ? Theme.primary : Theme.onSurfaceVariant
            }
        }
    }

    // Stepped size control — drag or click; keeps the menu open.
    component MenuSlider: Item {
        id: slide
        property string icon: "photo_size_select_large"
        property string label: ""
        property int value: 0
        property int from: 0
        property int to: 4
        property bool dangerous: false
        property bool checkable: false
        property bool checked: false
        signal clicked()
        signal valueEdited(int value)

        readonly property int steps: Math.max(1, to - from)

        width: parent ? parent.width : 280
        height: 44
        opacity: enabled ? 1 : 0.38

        function applyAt(lx, ly) {
            const p = track.mapFromItem(slide, lx, ly)
            const t = track.width > 0 ? Math.max(0, Math.min(1, p.x / track.width)) : 0
            const next = from + Math.round(t * steps)
            if (next === slide.value)
                return
            slide.value = next
            slide.valueEdited(next)
        }

        Row {
            id: slideRow
            anchors.fill: parent
            anchors.leftMargin: 10
            anchors.rightMargin: 10
            spacing: 10

            MaterialIcon {
                anchors.verticalCenter: parent.verticalCenter
                width: 22
                icon: slide.icon
                size: 20
                colour: Theme.onSurfaceVariant
            }
            StyledText {
                anchors.verticalCenter: parent.verticalCenter
                width: 72
                text: slide.label
                color: Theme.onSurface
                font.pixelSize: 14
                elide: Text.ElideRight
            }
            Item {
                id: track
                anchors.verticalCenter: parent.verticalCenter
                width: Math.max(80, slideRow.width - 22 - 72 - 20)
                height: 24

                Rectangle {
                    anchors.verticalCenter: parent.verticalCenter
                    width: parent.width
                    height: 4
                    radius: 2
                    color: Theme.surfaceContainerHighest
                }

                Repeater {
                    model: slide.steps + 1
                    delegate: Rectangle {
                        required property int index
                        anchors.verticalCenter: parent.verticalCenter
                        x: slide.steps > 0
                           ? index * (track.width - 8) / slide.steps
                           : 0
                        width: 8
                        height: 8
                        radius: 4
                        color: index <= (slide.value - slide.from)
                               ? Theme.primary
                               : Theme.outlineVariant
                    }
                }

                Rectangle {
                    id: thumb
                    anchors.verticalCenter: parent.verticalCenter
                    width: 16
                    height: 16
                    radius: 8
                    color: Theme.primary
                    x: slide.steps > 0
                       ? (slide.value - slide.from) * (track.width - 16) / slide.steps
                       : 0

                    Behavior on x {
                        NumberAnimation { duration: 120; easing.type: Easing.OutCubic }
                    }
                }
            }
        }
    }
}
