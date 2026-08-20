import QtQuick
import Quickshell
import qs.Commons
import qs.Ui

// The detached player, styled as a media card: the cover is the backdrop and
// the controls sit on a gradient scrim over it. Speed, sleep timer, the chapter
// list and the library all stay in the bar panel.
FloatingWindow {
  id: win

  property var abs: null
  property bool closingFromHost: false

  signal dismissed()

  title: "Audiobookshelf"
  color: Color.background
  // Quickshell drives its own surface size, so a Hyprland size rule would be
  // overridden. The window dimensions live here instead.
  implicitWidth: 300
  implicitHeight: 300
  minimumSize: Qt.size(240, 240)

  onVisibleChanged: {
    if (!visible && !closingFromHost) win.dismissed()
  }

  readonly property color bg: Color.background
  readonly property color fg: Color.foreground
  readonly property color dim: Qt.rgba(fg.r, fg.g, fg.b, 0.72)
  readonly property color faint: Qt.rgba(fg.r, fg.g, fg.b, 0.55)

  readonly property bool hasBook: abs ? abs.hasBook === true : false
  readonly property bool playing: abs ? abs.playing === true : false
  readonly property bool hasArt: hasBook && art.status === Image.Ready
  readonly property int skipSeconds: 30

  readonly property real chStart:
    abs && abs.chapterEnd > abs.chapterStart ? abs.chapterStart : 0
  readonly property real chEnd:
    abs && abs.chapterEnd > abs.chapterStart ? abs.chapterEnd : (abs ? abs.duration : 1)

  function fmt(t) { return abs ? abs.formatTime(t) : "0:00" }

  FocusScope {
    anchors.fill: parent
    focus: true

    Keys.onPressed: function (event) {
      if (!win.abs) return
      if (event.key === Qt.Key_Space) { win.abs.toggle(); event.accepted = true }
      else if (event.key === Qt.Key_Left) { win.abs.skip(-win.skipSeconds); event.accepted = true }
      else if (event.key === Qt.Key_Right) { win.abs.skip(win.skipSeconds); event.accepted = true }
      else if (event.key === Qt.Key_BracketLeft) { win.abs.chapterPrev(); event.accepted = true }
      else if (event.key === Qt.Key_BracketRight) { win.abs.chapterNext(); event.accepted = true }
      else if (event.key === Qt.Key_Escape) { win.dismissed(); event.accepted = true }
    }

    // ---- backdrop ----
    Image {
      id: art
      anchors.fill: parent
      source: win.hasBook && win.abs ? win.abs.cover : ""
      fillMode: Image.PreserveAspectCrop
      asynchronous: true
      cache: true
      smooth: true
      mipmap: true
      sourceSize.width: 512
      sourceSize.height: 512
      visible: status === Image.Ready
    }

    Rectangle {
      anchors.fill: parent
      visible: !win.hasArt
      color: Qt.rgba(win.fg.r, win.fg.g, win.fg.b, 0.08)

      Text {
        anchors.centerIn: parent
        text: ""
        color: Qt.rgba(win.fg.r, win.fg.g, win.fg.b, 0.35)
        font.pixelSize: Math.max(28, parent.height * 0.22)
      }
    }

    // Scrim: keeps the art readable up top and the controls legible below.
    Rectangle {
      anchors.fill: parent
      gradient: Gradient {
        GradientStop { position: 0.00; color: Qt.rgba(win.bg.r, win.bg.g, win.bg.b, 0.10) }
        GradientStop { position: 0.35; color: Qt.rgba(win.bg.r, win.bg.g, win.bg.b, 0.42) }
        GradientStop { position: 0.62; color: Qt.rgba(win.bg.r, win.bg.g, win.bg.b, 0.86) }
        GradientStop { position: 1.00; color: Qt.rgba(win.bg.r, win.bg.g, win.bg.b, 0.97) }
      }
    }

    // ---- overlaid controls ----
    Column {
      id: overlay
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.bottom: parent.bottom
      anchors.margins: Style.space(12)
      spacing: Style.space(5)
      visible: win.hasBook

      Text {
        width: parent.width
        text: win.abs ? win.abs.title : ""
        color: win.fg
        font.family: Style.font.family
        font.pixelSize: Style.font.bodySmall
        font.bold: true
        elide: Text.ElideRight
      }

      Text {
        width: parent.width
        text: {
          if (!win.abs) return ""
          var s = String(win.abs.author || "")
          if (win.abs.chapterCount > 1)
            s += (s ? "  ·  " : "") + "ch " + (win.abs.chapterIndex + 1)
              + "/" + win.abs.chapterCount
          return s
        }
        color: win.faint
        font.family: Style.font.family
        font.pixelSize: Style.font.caption
        elide: Text.ElideRight
      }

      PanelSlider {
        id: miniSeek
        width: parent.width
        minimum: win.chStart
        maximum: Math.max(win.chStart + 1, win.chEnd)
        value: win.abs
          ? Math.max(win.chStart, Math.min(win.chEnd, win.abs.position)) : 0
        step: 5
        fillColor: win.fg
        knobColor: win.fg
        trackColor: Qt.rgba(win.fg.r, win.fg.g, win.fg.b, 0.28)
        onReleased: function (v) { if (win.abs) win.abs.seekTo(v) }

        readonly property real livePos: dragging
          ? liveValue
          : (win.abs ? Math.max(win.chStart, Math.min(win.chEnd, win.abs.position)) : 0)
      }

      Item {
        width: parent.width
        height: miniElapsed.implicitHeight

        Text {
          id: miniElapsed
          anchors.left: parent.left
          text: win.fmt(miniSeek.livePos - win.chStart)
          color: win.faint
          font.family: Style.font.family
          font.pixelSize: Style.font.caption
        }
        Text {
          anchors.right: parent.right
          text: "-" + win.fmt(win.chEnd - miniSeek.livePos)
          color: win.faint
          font.family: Style.font.family
          font.pixelSize: Style.font.caption
        }
      }

      Item {
        width: parent.width
        height: transport.implicitHeight

        Row {
          id: transport
          anchors.horizontalCenter: parent.horizontalCenter
          spacing: Style.space(2)

          Button {
            text: "⏮"
            tooltipText: "Previous chapter"
            foreground: win.dim
            bordered: false
            focusable: true
            onClicked: if (win.abs) win.abs.chapterPrev()
          }
          Button {
            text: "↺"
            tooltipText: "Back " + win.skipSeconds + " seconds"
            foreground: win.dim
            bordered: false
            focusable: true
            onClicked: if (win.abs) win.abs.skip(-win.skipSeconds)
          }
          Button {
            text: win.playing ? "❚❚" : "▶"
            tooltipText: win.playing ? "Pause" : "Play"
            foreground: win.fg
            fontSize: Style.font.body
            bordered: true
            focusable: true
            onClicked: if (win.abs) win.abs.toggle()
          }
          Button {
            text: "↻"
            tooltipText: "Forward " + win.skipSeconds + " seconds"
            foreground: win.dim
            bordered: false
            focusable: true
            onClicked: if (win.abs) win.abs.skip(win.skipSeconds)
          }
          Button {
            text: "⏭"
            tooltipText: "Next chapter"
            foreground: win.dim
            bordered: false
            focusable: true
            onClicked: if (win.abs) win.abs.chapterNext()
          }
        }
      }
    }

    Text {
      anchors.centerIn: parent
      visible: !win.hasBook
      text: "Open the bar player to pick a book."
      color: win.dim
      font.family: Style.font.family
      font.pixelSize: Style.font.bodySmall
    }

    // Topmost so the wheel works anywhere over the card, including over the
    // seek slider. Only the middle button is accepted, so ordinary clicks still
    // reach the transport buttons underneath.
    MouseArea {
      anchors.fill: parent
      acceptedButtons: Qt.MiddleButton
      onClicked: if (win.abs) win.abs.toggleMute()
      onWheel: function (wheel) {
        if (!win.abs) return
        win.abs.volumeDelta(wheel.angleDelta.y > 0 ? 5 : -5)
        wheel.accepted = true
      }
    }

    // Volume readout, shown briefly whenever it changes.
    Rectangle {
      id: volPill

      function flash() {
        opacity = 1
        volHide.restart()
      }

      anchors.top: parent.top
      anchors.right: parent.right
      anchors.margins: Style.space(10)
      width: volText.implicitWidth + Style.space(16)
      height: volText.implicitHeight + Style.space(8)
      radius: height / 2
      color: Qt.rgba(win.bg.r, win.bg.g, win.bg.b, 0.82)
      border.width: 1
      border.color: Qt.rgba(win.fg.r, win.fg.g, win.fg.b, 0.18)
      opacity: 0
      visible: opacity > 0.01

      Behavior on opacity { NumberAnimation { duration: 200 } }

      Text {
        id: volText
        anchors.centerIn: parent
        text: win.abs && win.abs.muted
          ? "muted"
          : Math.round(win.abs ? win.abs.volume : 0) + "%"
        color: win.fg
        font.family: Style.font.family
        font.pixelSize: Style.font.caption
      }

      Timer {
        id: volHide
        interval: 1100
        onTriggered: volPill.opacity = 0
      }
    }

    Connections {
      target: win.abs
      ignoreUnknownSignals: true
      function onVolumeChanged() { volPill.flash() }
      function onMutedChanged() { volPill.flash() }
    }
  }
}
