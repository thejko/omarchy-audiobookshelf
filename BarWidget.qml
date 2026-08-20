import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Ui

BarWidget {
  id: root
  moduleName: "io.github.thejko.audiobookshelf"

  readonly property var abs: bar && bar.shell
    ? bar.shell.serviceFor("io.github.thejko.audiobookshelf") : null

  readonly property bool hasBook: abs ? abs.hasBook === true : false
  readonly property bool playing: abs ? abs.playing === true : false
  readonly property bool loading: abs ? abs.loading === true : false
  readonly property string title: abs ? String(abs.title || "") : ""

  readonly property int skipSeconds: Number(setting("skipSeconds", 30))

  readonly property bool opened: panelLoader.item ? panelLoader.item.opened === true : false

  readonly property string tip: {
    if (!abs) return "Audiobookshelf"
    if (!abs.connected) return "Audiobookshelf: " + abs.unavailableReason
    if (!hasBook) return "Audiobookshelf: click to pick a book"
    var parts = title
    if (abs.chapterCount > 1)
      parts += "  ·  ch " + (abs.chapterIndex + 1) + "/" + abs.chapterCount
    parts += "  ·  " + abs.formatTime(abs.position) + " / " + abs.formatTime(abs.duration)
    if (abs.speed !== 1) parts += "  ·  " + abs.speed + "x"
    if (abs.sleepRemaining !== null && abs.sleepRemaining !== undefined)
      parts += "  ·  sleep " + abs.formatTime(abs.sleepRemaining)
    return parts
  }

  function open() { if (panelLoader.item) panelLoader.item.open() }
  function close() { if (panelLoader.item) panelLoader.item.close() }
  function togglePanel() { if (panelLoader.item) panelLoader.item.toggle() }
  function editKey() { if (panelLoader.item) panelLoader.item.editKey() }
  function closeForPopoutSwitch() {
    if (panelLoader.item) panelLoader.item.closeForPopoutSwitch()
  }

  function injectPanel() {
    var target = panelLoader.item
    if (!target) return
    if ("bar" in target) target.bar = root.bar
    if ("settings" in target) target.settings = root.settings
    if ("anchorItem" in target) target.anchorItem = button
    if ("hostWidget" in target) target.hostWidget = root
  }

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  onBarChanged: injectPanel()
  onSettingsChanged: injectPanel()

  Loader {
    id: panelLoader
    active: true
    source: Qt.resolvedUrl("Panel.qml")
    visible: false
    onLoaded: {
      root.injectPanel()
      Qt.callLater(root.injectPanel)
    }
  }

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    // headphones when a book is loaded, spinner while one is opening
    text: ""
    active: root.playing
    tooltipText: root.tip
    onPressed: function (b) {
      if (!root.abs) return
      if (b === Qt.MiddleButton) root.abs.toggle()
      else if (b === Qt.RightButton) root.abs.skip(root.skipSeconds)
      else root.togglePanel()
    }
  }

  MouseArea {
    anchors.fill: parent
    acceptedButtons: Qt.NoButton
    onWheel: function (wheel) {
      if (!root.abs || !root.hasBook) return
      root.abs.skip(wheel.angleDelta.y > 0 ? root.skipSeconds : -root.skipSeconds)
    }
  }

  IpcHandler {
    target: "io.github.thejko.audiobookshelf"

    function open(): void { root.open() }
    function close(): void { root.close() }
    function toggle(): void { root.togglePanel() }
    function editKey(): void { root.editKey() }
    function mini(): void { if (root.abs) root.abs.toggleMini() }
    function miniOpen(): void { if (root.abs) root.abs.showMini() }
    function miniClose(): void { if (root.abs) root.abs.hideMini() }
    function playPause(): void { if (root.abs) root.abs.toggle() }
    function forward(): void { if (root.abs) root.abs.skip(root.skipSeconds) }
    function back(): void { if (root.abs) root.abs.skip(-root.skipSeconds) }
    function nextChapter(): void { if (root.abs) root.abs.chapterNext() }
    function prevChapter(): void { if (root.abs) root.abs.chapterPrev() }
  }
}
