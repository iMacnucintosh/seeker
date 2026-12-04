import QtQuick
import QtQuick.Layouts

// A column header of the details view: a click sorts by it, a second one flips the direction. The column in
// use is drawn stronger, with an arrow (up: A→Z, smallest, oldest first). The arrow sits on the inner side,
// so the label stays lined up with the values below it.
Item {
    id: root

    required property string key
    required property string label
    property bool alignRight: false

    readonly property bool active: Browser.sortKey === key
    readonly property bool descending: active && Browser.sortDescending

    implicitHeight: 28

    Rectangle {
        id: pill
        anchors.verticalCenter: parent.verticalCenter
        x: root.alignRight ? parent.width - width + 6 : -6
        width: row.implicitWidth + 12
        height: 24
        radius: 12
        color: Theme.onSurface
        opacity: mouse.pressed ? 0.12 : mouse.containsMouse ? 0.08 : 0
        Behavior on opacity { NumberAnimation { duration: 90 } }
    }

    Row {
        id: row
        anchors.verticalCenter: parent.verticalCenter
        x: root.alignRight ? parent.width - width : 0
        spacing: 2
        layoutDirection: root.alignRight ? Qt.RightToLeft : Qt.LeftToRight

        StyledText {
            anchors.verticalCenter: parent.verticalCenter
            text: root.label
            color: root.active ? Theme.onSurface : Theme.onSurfaceVariant
            font.pixelSize: 11
            font.weight: root.active ? Font.DemiBold : Font.Medium
        }

        MaterialIcon {
            anchors.verticalCenter: parent.verticalCenter
            icon: "arrow_upward"
            size: 14
            colour: Theme.primary
            opacity: root.active ? 1 : 0
            rotation: root.descending ? 180 : 0
            Behavior on rotation { NumberAnimation { duration: 160; easing.type: Easing.OutCubic } }
            Behavior on opacity { NumberAnimation { duration: 120 } }
        }
    }

    MouseArea {
        id: mouse
        anchors.fill: pill
        hoverEnabled: true
        cursorShape: Qt.PointingHandCursor
        onClicked: Browser.sortBy(root.key)
    }
}
