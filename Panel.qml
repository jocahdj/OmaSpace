import QtQuick
import QtQuick.Controls
import Quickshell
import Quickshell.Io
import qs.Ui
import qs.Commons
import qs.Commons as Commons

// Bar widget + popup panel for saving/restoring which apps live on which
// Hyprland workspace. All the actual hyprctl/JSON work happens in the
// bundled window-layouts.sh; this file is just the UI.
//
// The helper is always started the same way (helperCommand /
// helperEnvironment): a fixed interpreter, /bin/bash --noprofile --norc -p,
// with the process environment cleared and only an explicit allowlist passed
// through, so nothing inherited from the shell process (BASH_ENV, PATH,
// exported functions, ...) can influence it.
//
// The panel never opens, watches or parses the state file itself. It asks
// the helper for `list`, which does the ownership/mode-checked, size-bounded,
// schema-validated read, and parses only that (additionally size-capped)
// output.
Panel {
  id: root
  moduleName: "jocahdj.omaspace"
  ipcTarget: "jocahdj.omaspace"

  function localPath(rel) {
    return String(Qt.resolvedUrl(rel)).replace(/^file:\/\//, "")
  }

  readonly property string scriptPath: localPath("window-layouts.sh")

  // Fixed shell for the helper. `-p` makes Bash ignore BASH_ENV/ENV,
  // SHELLOPTS, BASHOPTS, CDPATH, GLOBIGNORE and inherited functions;
  // --noprofile/--norc skip startup files.
  readonly property var helperCommand: ["/bin/bash", "--noprofile", "--norc", "-p", "--", root.scriptPath]

  // Environment allowlist, applied with clearEnvironment: true. A string
  // value is set verbatim. With clearEnvironment, null passes that single
  // variable through from the system environment if present, and nothing
  // else is passed (Quickshell semantics).
  //   PATH, LC_ALL                   fixed values
  //   HOME, XDG_STATE_HOME           locate the protected state directory
  //   XDG_RUNTIME_DIR,               let hyprctl reach the compositor socket
  //   HYPRLAND_INSTANCE_SIGNATURE
  //   DBUS_SESSION_BUS_ADDRESS,      let notifications reach the session
  //   WAYLAND_DISPLAY
  //   XDG_SESSION_TYPE,              tell restored apps which display
  //   XDG_CURRENT_DESKTOP, DISPLAY   server to use (without them, Electron
  //                                  apps fall back to X11 and exit)
  // Keep in step with the allowlists in window-layouts.sh and state-store.py:
  // a variable missing from any of them never reaches restored apps.
  readonly property var helperEnvironment: ({
    PATH: "/usr/bin",
    LC_ALL: "C.UTF-8",
    HOME: null,
    XDG_STATE_HOME: null,
    XDG_RUNTIME_DIR: null,
    HYPRLAND_INSTANCE_SIGNATURE: null,
    DBUS_SESSION_BUS_ADDRESS: null,
    WAYLAND_DISPLAY: null,
    XDG_SESSION_TYPE: null,
    XDG_CURRENT_DESKTOP: null,
    DISPLAY: null
  })

  // Upper bound on `list` output the panel will parse. The helper reads at
  // most 1 MiB of state and `list` strips command lines, so valid output is
  // always smaller; anything larger is treated as invalid.
  readonly property int maxListBytes: 2 * 1024 * 1024

  property var stateData: ({ layouts: {}, bootLayout: "" })
  property var layoutNames: []
  property string newLayoutName: "default"
  property string confirmDeleteName: ""

  function loadState(raw) {
    var parsed = null
    if (typeof raw === "string" && raw.length <= root.maxListBytes) {
      try { parsed = JSON.parse(raw) } catch (e) { parsed = null }
    }
    if (!parsed || typeof parsed !== "object") parsed = {}
    if (!parsed.layouts || typeof parsed.layouts !== "object") parsed.layouts = {}
    if (typeof parsed.bootLayout !== "string") parsed.bootLayout = ""
    root.stateData = parsed
    var names = Object.keys(parsed.layouts)
    names.sort()
    root.layoutNames = names
  }

  // Re-reads state through the helper. If a read is already running, one
  // more is queued so a change that lands mid-read is not missed.
  property bool refreshPending: false
  function refresh() {
    if (stateReader.running) {
      root.refreshPending = true
      return
    }
    stateReader.running = true
  }

  // save / delete / set-boot run one at a time, in order, and the list is
  // refreshed when each one exits.
  property var pendingMutations: []
  function runMutation(args) {
    root.pendingMutations = root.pendingMutations.concat([args])
    root.startNextMutation()
  }
  function startNextMutation() {
    if (stateMutator.running || root.pendingMutations.length === 0) return
    var next = root.pendingMutations[0]
    root.pendingMutations = root.pendingMutations.slice(1)
    stateMutator.command = root.helperCommand.concat(next)
    stateMutator.running = true
  }

  function workspaceSummary(name) {
    var ws = (root.stateData.layouts && root.stateData.layouts[name]) || {}
    var keys = Object.keys(ws)
    keys.sort(function(a, b) { return Number(a) - Number(b) })
    if (keys.length === 0) return "No windows recorded"
    var parts = []
    for (var i = 0; i < keys.length; i++) {
      var apps = ws[keys[i]] || []
      var labels = []
      for (var j = 0; j < apps.length; j++) labels.push(apps[j].class || apps[j].title || "?")
      parts.push("WS " + keys[i] + ": " + labels.join(", "))
    }
    return parts.join("   ·   ")
  }

  function saveCurrentLayout() {
    var name = (root.newLayoutName || "").trim()
    if (!name) return
    runMutation(["save", name])
  }

  // Restore can take several seconds (it waits for each window), so it runs
  // as a tracked process: the row's button spins while it runs, then shows
  // the outcome briefly. The helper also posts a progress notification.
  property string restoringName: ""
  property string lastRestoredName: ""
  property bool lastRestoreOk: true
  // Live per-app status of the current/last restore, shown under that
  // layout's row: [{ idx, ws, cls, status }], status one of
  // pending | opening | opened | failed | open (already open, skipped).
  property string restoreEntriesFor: ""
  property var restoreEntries: []
  readonly property var restoreGroups: {
    var groups = [], at = {}
    for (var i = 0; i < root.restoreEntries.length; i++) {
      var e = root.restoreEntries[i]
      if (!(e.ws in at)) { at[e.ws] = groups.length; groups.push({ ws: e.ws, items: [] }) }
      groups[at[e.ws]].items.push(e)
    }
    return groups
  }
  // True while a confirmed restore waits for the open apps to close.
  property bool closingApps: false
  function onRestoreLine(line) {
    if (line === "closing" || line === "restoring") {
      root.closingApps = line === "closing"
      return
    }
    var parts = String(line).split("\t")
    if (parts.length !== 4) return
    var idx = parseInt(parts[0], 10)
    if (!(idx > 0)) return
    var entry = { idx: idx, ws: parts[1], cls: parts[2], status: parts[3] }
    var next = root.restoreEntries.slice()
    var found = false
    for (var i = 0; i < next.length; i++) {
      if (next[i].idx === idx) { next[i] = entry; found = true; break }
    }
    if (!found) next.push(entry)
    root.restoreEntries = next
  }

  // Restore first asks the helper which open windows don't belong in the
  // layout. If there are any, the warning lists them: Yes closes those and
  // restores, No does nothing. If there are none, nothing has to close and it
  // restores straight away.
  property string checkingName: ""
  property string warnRestoreName: ""
  property var warnWindows: []
  function requestRestore(name) {
    if (restorer.running || checker.running) return
    root.checkingName = name
    checker.command = root.helperCommand.concat(["check", name])
    checker.running = true
  }
  function onRestoreChecked(raw) {
    var name = root.checkingName
    root.checkingName = ""
    // The panel was closed while checking: the click no longer stands.
    if (!name || !root.opened) return
    var result = null
    if (raw.length <= root.maxListBytes) {
      try { result = JSON.parse(raw) } catch (e) { result = null }
    }
    if (Array.isArray(result) && result.length > 0) {
      root.warnWindows = result
      root.warnRestoreName = name
    } else {
      // Also when the check failed: a plain restore never closes anything.
      root.restoreLayout(name, [])
    }
  }
  function confirmRestore() {
    var name = root.warnRestoreName
    root.cancelRestore()
    if (name) root.restoreLayout(name, root.warnWindows.map(function(w) { return String(w.address) }))
  }
  function cancelRestore() { root.warnRestoreName = "" }
  // "foot ×3, firefox"
  function appSummary(classes) {
    var counts = {}, order = []
    for (var i = 0; i < classes.length; i++) {
      var c = String(classes[i])
      if (!Object.prototype.hasOwnProperty.call(counts, c)) { counts[c] = 0; order.push(c) }
      counts[c]++
    }
    return order.map(function(c) { return counts[c] > 1 ? c + " ×" + counts[c] : c }).join(", ")
  }

  // Closes the windows at these addresses first, if any.
  function restoreLayout(name, closeAddresses) {
    if (restorer.running) return
    root.lastRestoredName = ""
    root.restoringName = name
    root.restoreEntriesFor = name
    root.restoreEntries = []
    restorer.command = root.helperCommand.concat(
      closeAddresses.length > 0 ? ["replace-progress", name].concat(closeAddresses) : ["restore-progress", name])
    restorer.running = true
  }
  function deleteLayout(name) { runMutation(["delete", name]) }
  function setBootLayout(name) { runMutation(["set-boot", name]) }
  function clearBootLayout() { runMutation(["set-boot", "none"]) }

  function requestDelete(name) { root.confirmDeleteName = name }
  function confirmDelete() {
    if (root.confirmDeleteName) deleteLayout(root.confirmDeleteName)
    root.confirmDeleteName = ""
  }
  function cancelDelete() { root.confirmDeleteName = "" }

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  Process {
    id: stateReader
    command: root.helperCommand.concat(["list"])
    clearEnvironment: true
    environment: root.helperEnvironment
    stdout: StdioCollector {
      onStreamFinished: root.loadState(this.text)
    }
    onExited: {
      if (root.refreshPending) {
        root.refreshPending = false
        Qt.callLater(root.refresh)
      }
    }
  }

  Process {
    id: stateMutator
    clearEnvironment: true
    environment: root.helperEnvironment
    onExited: {
      Qt.callLater(root.refresh)
      Qt.callLater(root.startNextMutation)
    }
  }

  Process {
    id: checker
    clearEnvironment: true
    environment: root.helperEnvironment
    stdout: StdioCollector {
      onStreamFinished: root.onRestoreChecked(this.text)
    }
  }

  Process {
    id: restorer
    clearEnvironment: true
    environment: root.helperEnvironment
    stdout: SplitParser {
      onRead: function(data) { root.onRestoreLine(data) }
    }
    onExited: function(exitCode) {
      root.lastRestoreOk = exitCode === 0
      root.lastRestoredName = root.restoringName
      root.restoringName = ""
      root.closingApps = false
      restoreResultTimer.restart()
    }
  }

  Timer {
    id: restoreResultTimer
    interval: 4000
    onTriggered: root.lastRestoredName = ""
  }

  onOpenedChanged: {
    if (root.opened) {
      root.refresh()
      return
    }
    root.cancelRestore()
    if (!restorer.running) {
      // The last restore's status stays until the panel is closed.
      root.restoreEntriesFor = ""
      root.restoreEntries = []
    }
  }
  Component.onCompleted: root.refresh()

  // A tiled layout: one main window with two stacked beside it. The panes are
  // separated by real gaps, not borders in the bar's background color, so the
  // icon stays readable on a transparent bar. Drawn on a 16-unit grid and
  // rounded to whole pixels to keep the edges sharp.
  Component {
    id: tiledIcon

    Item {
      id: iconRoot
      // No anchors: BarIconContent hands an unsized wrapper its icon canvas.
      readonly property real unit: Math.min(width, height) / 16

      Repeater {
        model: [
          { left: 2, top: 2, right: 8, bottom: 14 },
          { left: 10, top: 2, right: 14, bottom: 7 },
          { left: 10, top: 9, right: 14, bottom: 14 }
        ]

        Rectangle {
          required property var modelData
          x: Math.round(modelData.left * iconRoot.unit)
          y: Math.round(modelData.top * iconRoot.unit)
          width: Math.round(modelData.right * iconRoot.unit) - x
          height: Math.round(modelData.bottom * iconRoot.unit) - y
          radius: 1.2 * iconRoot.unit
          color: root.bar ? root.bar.foreground : "white"
        }
      }
    }
  }

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    iconComponent: tiledIcon
    onPressed: function(b) { root.toggle() }
  }

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    focusTarget: keyCatcher
    contentWidth: panel.fittedContentWidth(Style.space(400))
    contentHeight: panel.fittedContentHeight(
      Math.max(contentColumn.implicitHeight, restoreWarning.opened ? restoreWarning.neededHeight : 0), Style.space(560))

    PanelKeyCatcher {
      id: keyCatcher
      anchors.fill: parent
      // While the warning is up the keys belong to it; Escape means No.
      onCloseRequested: restoreWarning.opened ? root.cancelRestore() : root.close()
      onMoveRequested: function(dx, dy) { if (restoreWarning.opened) restoreWarning.toggleChoice() }
      onTabRequested: function(direction) { if (restoreWarning.opened) restoreWarning.toggleChoice() }
      onActivateRequested: function(modifiers) { if (restoreWarning.opened) restoreWarning.activate() }

      ScrollView {
        id: scrollArea
        anchors.fill: parent
        clip: true

        Column {
          id: contentColumn
          width: scrollArea.availableWidth
          spacing: Style.spacing.md

          Text {
            textFormat: Text.PlainText
            text: "OmaSpace"
            color: root.bar.foreground
            font.family: root.bar.fontFamily
            font.pixelSize: Style.font.title
            font.bold: true
          }

          Text {
            textFormat: Text.PlainText
            text: root.stateData.bootLayout
              ? "Restores '" + root.stateData.bootLayout + "' on login"
              : "Nothing restores automatically on login"
            color: Qt.darker(root.bar.foreground, 1.4)
            font.family: root.bar.fontFamily
            font.pixelSize: Style.font.caption
            wrapMode: Text.WordWrap
            width: parent.width
          }

          PanelSeparator { foreground: root.bar.foreground }

          Row {
            width: parent.width
            spacing: Style.spacing.sm

            TextField {
              id: nameField
              width: parent.width - saveButton.width - parent.spacing
              text: root.newLayoutName
              placeholderText: "Layout name"
              onTextChanged: root.newLayoutName = text
              onAccepted: root.saveCurrentLayout()
            }

            Button {
              id: saveButton
              text: "Save current layout"
              enabled: nameField.text.trim().length > 0
              onClicked: root.saveCurrentLayout()
            }
          }

          Text {
            textFormat: Text.PlainText
            text: "Captures every window on every workspace right now, under this name."
            color: Qt.darker(root.bar.foreground, 1.5)
            font.family: root.bar.fontFamily
            font.pixelSize: Style.font.caption
            wrapMode: Text.WordWrap
            width: parent.width
          }

          PanelSeparator { foreground: root.bar.foreground }

          PanelSectionHeader {
            text: "SAVED LAYOUTS"
            foreground: root.bar.foreground
            fontFamily: root.bar.fontFamily
          }

          Text {
            visible: root.layoutNames.length === 0
            textFormat: Text.PlainText
            text: "No layouts saved yet."
            color: Qt.darker(root.bar.foreground, 1.4)
            font.family: root.bar.fontFamily
            font.pixelSize: Style.font.body
          }

          Repeater {
            model: root.layoutNames

            Column {
              id: layoutRow
              required property string modelData
              readonly property string layoutName: modelData
              readonly property bool isBoot: root.stateData.bootLayout === layoutName

              width: contentColumn.width
              spacing: Style.spacing.xs

              Row {
                width: parent.width
                spacing: Style.spacing.sm

                ToggleSwitch {
                  id: bootSwitch
                  anchors.verticalCenter: parent.verticalCenter
                  checked: layoutRow.isBoot
                  foreground: root.bar.foreground
                  onToggled: layoutRow.isBoot ? root.clearBootLayout() : root.setBootLayout(layoutRow.layoutName)

                  PanelToolTip {
                    visible: bootSwitch.containsMouse
                    text: layoutRow.isBoot ? "Runs on boot — click to turn off" : "Run on boot"
                    fontFamily: root.bar.fontFamily
                  }
                }

                Text {
                  textFormat: Text.PlainText
                  text: layoutRow.layoutName
                  color: root.bar.foreground
                  font.family: root.bar.fontFamily
                  font.pixelSize: Style.font.body
                  font.bold: layoutRow.isBoot
                  width: parent.width - bootSwitch.width - restoreBtn.width - deleteBtn.width - Style.space(3) * 4
                  elide: Text.ElideRight
                  anchors.verticalCenter: parent.verticalCenter
                }

                Button {
                  id: restoreBtn
                  readonly property bool busy: root.restoringName === layoutRow.layoutName
                  readonly property bool showResult: root.lastRestoredName === layoutRow.layoutName
                  text: busy ? (root.closingApps ? "Closing…" : "Restoring…")
                    : showResult ? (root.lastRestoreOk ? "Restored" : "Check")
                    : "Restore"
                  iconText: busy ? "󰑐" : showResult ? (root.lastRestoreOk ? "󰄬" : "󰀦") : ""
                  iconSpinning: busy
                  enabled: root.restoringName === "" && root.checkingName === ""
                  opacity: enabled || busy ? 1 : 0.5
                  tooltipText: showResult && !root.lastRestoreOk
                    ? "Some apps didn't open a window — see the notification" : ""
                  background: showResult && !root.lastRestoreOk ? "#b26a00" : "#2e7d32"
                  foreground: "#ffffff"
                  accent: background
                  onClicked: root.requestRestore(layoutRow.layoutName)
                }

                PanelActionButton {
                  id: deleteBtn
                  iconText: "✕"
                  tooltipText: "Delete layout"
                  foreground: root.bar.foreground
                  hoverColor: root.bar.urgent
                  onClicked: root.requestDelete(layoutRow.layoutName)
                }
              }

              readonly property bool showStatus: root.restoreEntriesFor === layoutName
                && root.restoreEntries.length > 0

              Text {
                visible: !layoutRow.showStatus
                textFormat: Text.PlainText
                text: root.workspaceSummary(layoutRow.layoutName)
                color: Qt.darker(root.bar.foreground, 1.5)
                font.family: root.bar.fontFamily
                font.pixelSize: Style.font.caption
                wrapMode: Text.WordWrap
                width: parent.width
              }

              // Restore status: one line per workspace, each app with an
              // icon for where it is (waiting, opening, opened, failed,
              // already open).
              Repeater {
                model: layoutRow.showStatus ? root.restoreGroups : []

                Flow {
                  id: wsLine
                  required property var modelData
                  width: layoutRow.width
                  spacing: Style.spacing.sm

                  Text {
                    textFormat: Text.PlainText
                    text: "WS " + wsLine.modelData.ws
                    color: Qt.darker(root.bar.foreground, 1.5)
                    font.family: root.bar.fontFamily
                    font.pixelSize: Style.font.caption
                    font.bold: true
                  }

                  Repeater {
                    model: wsLine.modelData.items

                    Row {
                      id: appItem
                      required property var modelData
                      readonly property string status: modelData.status
                      readonly property color tint: status === "failed" ? root.bar.urgent
                        : status === "opened" ? Commons.Color.accent
                        : status === "pending" || status === "open" ? Qt.darker(root.bar.foreground, 1.5)
                        : root.bar.foreground
                      spacing: Style.spacing.xs

                      Text {
                        id: statusGlyph
                        anchors.verticalCenter: parent.verticalCenter
                        textFormat: Text.PlainText
                        text: appItem.status === "opening" ? "󰑐"
                          : appItem.status === "opened" ? "󰄬"
                          : appItem.status === "failed" ? "󰅖"
                          : appItem.status === "open" ? "󰄲"
                          : "󰔟"
                        color: appItem.tint
                        font.family: root.bar.fontFamily
                        font.pixelSize: Style.font.caption
                        transformOrigin: Item.Center
                        rotation: 0

                        RotationAnimation on rotation {
                          from: 0
                          to: 360
                          duration: Style.duration(900)
                          loops: Animation.Infinite
                          running: appItem.status === "opening" && !Style.reduceMotion
                          onRunningChanged: if (!running) statusGlyph.rotation = 0
                        }
                      }

                      Text {
                        anchors.verticalCenter: parent.verticalCenter
                        textFormat: Text.PlainText
                        text: appItem.modelData.cls
                          + (appItem.status === "open" ? " (already open)"
                             : appItem.status === "failed" ? " (didn't open)" : "")
                        color: appItem.tint
                        font.family: root.bar.fontFamily
                        font.pixelSize: Style.font.caption
                      }
                    }
                  }
                }
              }
            }
          }
        }
      }

      ConfirmDialog {
        anchors.fill: parent
        opened: root.confirmDeleteName !== ""
        message: "Delete layout '" + root.confirmDeleteName + "'?"
        confirmText: "Delete"
        background: Commons.Color.background
        foreground: root.bar.foreground
        onCanceled: root.cancelDelete()
        onConfirmed: root.confirmDelete()
      }

      RestoreWarning {
        id: restoreWarning
        anchors.fill: parent
        opened: root.warnRestoreName !== ""
        layoutName: root.warnRestoreName
        closingApps: root.appSummary(root.warnWindows.map(function(w) { return w.class }))
        foreground: root.bar ? root.bar.foreground : Commons.Color.foreground
        fontFamily: root.bar ? root.bar.fontFamily : Style.font.family
        onOpenedChanged: if (opened) keyCatcher.forceActiveFocus()
        onCanceled: root.cancelRestore()
        onConfirmed: root.confirmRestore()
      }
    }
  }
}
