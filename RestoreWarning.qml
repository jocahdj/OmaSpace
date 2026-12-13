import QtQuick
import qs.Ui
import qs.Commons
import qs.Commons as Commons

// The warning shown before a restore that has to close windows. The shell's
// ConfirmDialog preselects its confirm button and takes its colors from the
// theme; this one is always red and preselects No, so a stray Enter never
// closes anything.
Item {
  id: root

  property bool opened: false
  property string layoutName: ""
  property string closingApps: ""
  property color foreground: Commons.Color.foreground
  property string fontFamily: Style.font.family
  // White text stays readable on this in light and dark themes alike.
  readonly property color warningRed: "#c62828"
  // Height the panel needs to show the whole card.
  readonly property real neededHeight: card.height + Style.space(24)

  property bool yesSelected: false
  onOpenedChanged: root.yesSelected = false

  signal canceled()
  signal confirmed()

  function toggleChoice() { root.yesSelected = !root.yesSelected }
  function activate() {
    if (root.yesSelected) root.confirmed()
    else root.canceled()
  }

  visible: opened

  Rectangle {
    anchors.fill: parent
    color: Util.alpha(Commons.Color.background, 0.8)
    MouseArea { anchors.fill: parent; onClicked: root.canceled() }
  }

  Rectangle {
    id: card
    anchors.centerIn: parent
    width: Math.min(parent.width - Style.space(24), Style.space(370))
    height: header.height + body.implicitHeight + Style.space(28) + border.width
    color: Commons.Color.background
    border.color: root.warningRed
    border.width: 2

    MouseArea { anchors.fill: parent }

    Rectangle {
      id: header
      width: parent.width
      height: title.implicitHeight + Style.space(16)
      color: root.warningRed

      Text {
        id: title
        anchors.verticalCenter: parent.verticalCenter
        x: Style.space(14)
        textFormat: Text.PlainText
        text: "󰀦  Some apps will close"
        color: "#ffffff"
        font.family: root.fontFamily
        font.pixelSize: Style.font.subtitle
        font.bold: true
      }
    }

    Column {
      id: body
      anchors.top: header.bottom
      anchors.topMargin: Style.space(14)
      x: Style.space(14)
      width: parent.width - Style.space(28)
      spacing: Style.space(10)

      Text {
        width: parent.width
        textFormat: Text.PlainText
        text: "What's open now doesn't match '" + root.layoutName + "'. Restoring it will close the apps below, and you might lose unsaved work in them."
        color: root.foreground
        font.family: root.fontFamily
        font.pixelSize: Style.font.body
        wrapMode: Text.Wrap
        maximumLineCount: 8
        elide: Text.ElideRight
      }

      Text {
        width: parent.width
        textFormat: Text.PlainText
        text: "Will close: " + root.closingApps
        color: Util.alpha(root.foreground, 0.75)
        font.family: root.fontFamily
        font.pixelSize: Style.font.caption
        wrapMode: Text.Wrap
        maximumLineCount: 6
        elide: Text.ElideRight
      }

      Text {
        textFormat: Text.PlainText
        text: "Restore anyway?"
        color: root.foreground
        font.family: root.fontFamily
        font.pixelSize: Style.font.body
        font.bold: true
      }

      Row {
        anchors.right: parent.right
        spacing: Style.space(10)

        Repeater {
          model: ["No", "Yes"]

          Rectangle {
            id: choice
            required property int index
            required property string modelData
            readonly property bool isYes: index === 1
            readonly property bool selected: root.yesSelected === isYes

            width: Style.space(88)
            height: Style.space(32)
            color: isYes ? root.warningRed : Util.alpha(root.foreground, selected ? 0.15 : 0)
            border.width: selected ? 2 : 1
            border.color: selected ? root.foreground : isYes ? root.warningRed : Util.alpha(root.foreground, 0.4)

            Text {
              anchors.centerIn: parent
              textFormat: Text.PlainText
              text: choice.modelData
              color: choice.isYes ? "#ffffff" : root.foreground
              font.family: root.fontFamily
              font.pixelSize: Style.font.body
              font.bold: choice.isYes
            }

            MouseArea {
              anchors.fill: parent
              hoverEnabled: true
              cursorShape: Qt.PointingHandCursor
              onEntered: root.yesSelected = choice.isYes
              onClicked: choice.isYes ? root.confirmed() : root.canceled()
            }
          }
        }
      }
    }
  }
}
