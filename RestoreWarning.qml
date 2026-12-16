import QtQuick
import QtQuick.Controls
import qs.Ui
import qs.Commons
import qs.Commons as Commons

// The warning shown before a restore that has to close windows. The shell's
// ConfirmDialog preselects its confirm button and takes its colors from the
// theme; this one is always red and preselects No, so a stray Enter never
// closes anything. Every window that would close is listed, and Yes stays
// disabled until the end of that list has been on screen.
Item {
  id: root

  property bool opened: false
  property string layoutName: ""
  // [{class, title, workspace, address}]: exactly the windows Yes closes.
  property var windows: []
  property color foreground: Commons.Color.foreground
  property string fontFamily: Style.font.family
  // White text stays readable on this in light and dark themes alike.
  readonly property color warningRed: "#c62828"
  // Height the panel needs to show the whole card.
  readonly property real neededHeight: chromeHeight + listWanted + Style.space(24)
  // Everything on the card but the list, which gets the room that is left.
  // Added up from the parts: going by the card's own height would be circular.
  readonly property real chromeHeight: header.height + Style.space(28) + card.border.width
    + message.implicitHeight + question.implicitHeight + choices.height + 3 * body.spacing
  readonly property real listWanted: Math.min(windowRows.height, Style.space(220))

  // How far down the list has been shown since the warning opened.
  property real seenTo: 0
  readonly property bool reviewed: opened && windowRows.height > 0 && seenTo >= windowRows.height - 1

  property bool yesSelected: false
  onOpenedChanged: root.reset()
  onWindowsChanged: root.reset()
  onReviewedChanged: if (!root.reviewed) root.yesSelected = false

  function reset() {
    root.yesSelected = false
    root.seenTo = 0
    list.contentY = 0
    // Once the rows have been laid out, count what shows without scrolling.
    Qt.callLater(root.noteSeen)
  }
  function noteSeen() {
    if (root.opened && windowRows.height > 0)
      root.seenTo = Math.max(root.seenTo, list.contentY + list.height)
  }

  signal canceled()
  signal confirmed()

  function toggleChoice() { root.yesSelected = root.reviewed && !root.yesSelected }
  // Up and down scroll the list, left and right switch between No and Yes.
  function move(dx, dy) {
    if (dy === 0) { root.toggleChoice(); return }
    var end = Math.max(0, list.contentHeight - list.height)
    list.contentY = Math.max(0, Math.min(end, list.contentY + dy * Style.space(40)))
  }
  function activate() {
    if (root.yesSelected && root.reviewed) root.confirmed()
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
        id: message
        width: parent.width
        textFormat: Text.PlainText
        text: "What's open now doesn't match '" + root.layoutName + "'. Restoring it will close "
          + (root.windows.length === 1 ? "the window" : "the " + root.windows.length + " windows")
          + " below, and you might lose unsaved work."
        color: root.foreground
        font.family: root.fontFamily
        font.pixelSize: Style.font.body
        wrapMode: Text.Wrap
        maximumLineCount: 8
        elide: Text.ElideRight
      }

      Flickable {
        id: list
        width: parent.width
        height: Math.max(Style.space(40), Math.min(root.listWanted, root.height - Style.space(24) - root.chromeHeight))
        contentWidth: width
        contentHeight: windowRows.height
        boundsBehavior: Flickable.StopAtBounds
        clip: true
        onContentYChanged: root.noteSeen()
        onHeightChanged: Qt.callLater(root.noteSeen)
        onContentHeightChanged: Qt.callLater(root.noteSeen)

        ScrollBar.vertical: ScrollBar {
          policy: list.contentHeight > list.height + 1 ? ScrollBar.AlwaysOn : ScrollBar.AlwaysOff
        }

        Column {
          id: windowRows
          width: list.width - Style.space(14)
          spacing: Style.space(6)

          Repeater {
            model: root.windows

            // Wrapped, never elided: nothing here may be hidden.
            Text {
              required property var modelData
              width: windowRows.width
              textFormat: Text.PlainText
              text: "• " + modelData.class + " (workspace " + modelData.workspace + ")"
                + (modelData.title ? ": " + modelData.title : "")
              color: Util.alpha(root.foreground, 0.75)
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
              wrapMode: Text.Wrap
            }
          }
        }
      }

      Text {
        id: question
        width: parent.width
        wrapMode: Text.Wrap
        textFormat: Text.PlainText
        text: root.reviewed ? "Restore anyway?" : "Scroll to the end to enable Yes."
        color: root.foreground
        font.family: root.fontFamily
        font.pixelSize: Style.font.body
        font.bold: true
      }

      Row {
        id: choices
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

            enabled: !isYes || root.reviewed
            opacity: enabled ? 1 : 0.35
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
