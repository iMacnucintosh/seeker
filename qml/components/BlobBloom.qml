import QtQuick
import Sylenara.Blobs

// The liquid look of the bloom menus (Sylenara.Blobs, from the Sylenara shell's plugin). Loaded only when that
// module is installed (BlobsAvailable), by path: a type named inline would need the module even unused; without it the menus draw a plain rounded panel instead.
Item {
    id: root

    /// The panel's geometry, in this item's coordinates (a sibling that animates)
    property Item target
    /// Also a blob over this whole item: the ⋮ button the bloom grows from
    property bool fromButton: false
    property real radius

    BlobGroup {
        id: group
        color: Theme.popup
        smoothing: root.radius
        cornerFill: false
    }

    Repeater {
        model: root.fromButton ? 1 : 0

        BlobRect {
            anchors.fill: parent
            group: group
            radius: root.radius
        }
    }

    BlobRect {
        x: root.target?.x ?? 0
        y: root.target?.y ?? 0
        width: root.target?.width ?? 0
        height: root.target?.height ?? 0
        group: group
        radius: root.radius
        deformScale: 0.00001
    }
}
