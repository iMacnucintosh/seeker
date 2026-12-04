import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

// Asks for the account of a network place typed in the path bar (an FTP server, a share…), when the server
// does not let Seeker in without one. Kept only while the session lasts.
ModalLayer {
    id: root

    property string host: ""
    property bool retry: false

    function begin(host, user, retry) {
        root.host = host
        root.retry = retry
        userField.text = user
        passwordField.text = ""
        open = true
        Qt.callLater(() => {
            if (userField.text.length)
                passwordField.forceActiveFocus()
            else
                userField.forceActiveFocus()
        })
    }

    function finish() {
        open = false
        if (typeof win !== "undefined" && win.contentItem)
            win.contentItem.forceActiveFocus()
    }

    function cancel() {
        Devices.cancelCredentials()
        finish()
    }

    function confirm() {
        if (!userField.text.trim().length)
            return
        Devices.answerCredentials(userField.text.trim(), passwordField.text)
        finish()
    }

    overshoot: 1.15
    z: 100
    onCloseRequested: root.cancel()

    component Field: TextField {
        Layout.fillWidth: true
        color: Theme.onSurface
        placeholderTextColor: Theme.onSurfaceVariant
        selectedTextColor: Theme.onPrimary
        selectionColor: Theme.primary
        font.family: Theme.uiFamily
        font.pixelSize: 14
        background: Rectangle {
            radius: 12
            color: Theme.surfaceContainerHighest
        }
        leftPadding: 12
        rightPadding: 12
        topPadding: 10
        bottomPadding: 10
        Keys.onReturnPressed: root.confirm()
        Keys.onEnterPressed: root.confirm()
        Keys.onEscapePressed: root.cancel()
    }

    Rectangle {
        anchors.centerIn: parent
        anchors.verticalCenterOffset: (1 - root.progress) * 18
        width: 380
        height: column.implicitHeight + 40
        radius: 20
        color: Theme.popup
        border.width: 1
        border.color: Theme.outlineVariant
        opacity: root.progress
        scale: 0.92 + root.progress * 0.08
        transformOrigin: Item.Center

        MouseArea { anchors.fill: parent; z: -1; onClicked: {} }

        ColumnLayout {
            id: column
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.margins: 20
            spacing: 12

            RowLayout {
                spacing: 12

                Rectangle {
                    width: 40
                    height: 40
                    radius: 20
                    color: Qt.alpha(Theme.primary, 0.18)
                    MaterialIcon {
                        anchors.centerIn: parent
                        icon: "lan"
                        size: 22
                        colour: Theme.primary
                    }
                }

                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 2

                    StyledText {
                        text: qsTr("Connect to %1").arg(root.host)
                        color: Theme.onSurface
                        font.pixelSize: 16
                        font.weight: Font.Medium
                        elide: Text.ElideRight
                        Layout.fillWidth: true
                    }
                    StyledText {
                        text: root.retry ? qsTr("That account was not accepted. Try again.")
                                         : qsTr("The server asks for a user and a password.")
                        color: root.retry ? Theme.error : Theme.onSurfaceVariant
                        font.pixelSize: 13
                        wrapMode: Text.WordWrap
                        Layout.fillWidth: true
                    }
                }
            }

            Field {
                id: userField
                placeholderText: qsTr("User")
                KeyNavigation.tab: passwordField
            }

            Field {
                id: passwordField
                placeholderText: qsTr("Password")
                echoMode: TextInput.Password
                KeyNavigation.tab: userField
            }

            RowLayout {
                Layout.alignment: Qt.AlignRight
                spacing: 8

                IconButton {
                    icon: "close"
                    onClicked: root.cancel()
                }
                Rectangle {
                    width: 40
                    height: 40
                    radius: 20
                    color: Theme.primary
                    opacity: userField.text.trim().length ? 1 : 0.38
                    MaterialIcon {
                        anchors.centerIn: parent
                        icon: "login"
                        size: 22
                        colour: Theme.onPrimary
                    }
                    MouseArea {
                        anchors.fill: parent
                        enabled: userField.text.trim().length > 0
                        cursorShape: Qt.PointingHandCursor
                        onClicked: root.confirm()
                    }
                }
            }
        }
    }
}
