import QtQuick
import qs.Commons
import qs.Ui

Panel {
  id: root
  moduleName: "io.github.thejko.audiobookshelf"
  ipcTarget: "io.github.thejko.audiobookshelf.panel"
  manageIpc: false

  property var anchorItem: null
  property var hostWidget: null
  readonly property var barIdentity: hostWidget || root
  readonly property var abs: bar && bar.shell
    ? bar.shell.serviceFor("io.github.thejko.audiobookshelf") : null

  readonly property color fg: bar ? bar.foreground : Color.foreground
  readonly property color dim: Qt.darker(fg, 1.35)
  readonly property color faint: Qt.darker(fg, 1.7)
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family

  readonly property int skipSeconds: hostWidget ? Number(hostWidget.skipSeconds || 30) : 30
  readonly property bool playing: abs ? abs.playing === true : false
  readonly property bool hasBook: abs ? abs.hasBook === true : false
  // Reachable daemon, no server yet: show the setup form rather than a player
  // with nothing in it and no way to fix that.
  readonly property bool needsSetup: abs ? (abs.connected && !abs.configured) : false
  // The same form doubles as "edit the API key", reached from the footer.
  property bool editing: false
  readonly property bool showSetup: needsSetup || editing

  property string tab: "chapters"

  // The slider scrubs the current chapter; whole-book progress gets its own
  // read-only bar, because a 34-hour track is useless to drag.
  readonly property real chStart:
    abs && abs.chapterEnd > abs.chapterStart ? abs.chapterStart : 0
  readonly property real chEnd:
    abs && abs.chapterEnd > abs.chapterStart ? abs.chapterEnd : (abs ? abs.duration : 1)
  readonly property real chLength: Math.max(1, chEnd - chStart)
  readonly property real bookProgress:
    abs && abs.duration > 0 ? Math.max(0, Math.min(1, abs.position / abs.duration)) : 0

  readonly property var speeds: [0.75, 1.0, 1.25, 1.5, 1.75, 2.0]
  readonly property var sleeps: [0, 15, 30, 45, 60]

  function fmt(t) { return abs ? abs.formatTime(t) : "0:00" }

  function open() {
    if (abs && abs.configured) {
      abs.refreshContinue()
      abs.refreshChapters()
    }
    controller.show()
  }

  function close() {
    editing = false
    controller.hide()
  }

  // Open straight onto the setup form, for the bar's context entry and
  // `omarchy-shell io.github.thejko.audiobookshelf editKey`.
  function editKey() {
    editing = true
    setupView.reset()
    controller.show()
  }

  onOpenedChanged: {
    if (!opened || !abs) return
    if (root.showSetup) setupView.reset()
    else {
      abs.refreshContinue()
      abs.refreshChapters()
    }
  }

  KeyboardPanel {
    id: panel
    anchorItem: root.anchorItem
    owner: root.barIdentity
    bar: root.bar
    open: root.opened
    focusTarget: keyCatcher
    contentWidth: panel.fittedContentWidth(Style.space(400))
    contentHeight: panel.fittedContentHeight(
      root.showSetup ? setupView.implicitHeight : contentColumn.implicitHeight)

    PanelKeyCatcher {
      id: keyCatcher
      anchors.fill: parent
      onActivateRequested: if (root.abs && !root.showSetup) root.abs.toggle()
      onCloseRequested: root.close()
      onTabRequested: function (direction) { root.switchPanel(direction) }

      Keys.onPressed: function (event) {
        if (!root.abs || root.showSetup) return
        if (event.key === Qt.Key_Space) { root.abs.toggle(); event.accepted = true }
        else if (event.key === Qt.Key_Left) { root.abs.skip(-root.skipSeconds); event.accepted = true }
        else if (event.key === Qt.Key_Right) { root.abs.skip(root.skipSeconds); event.accepted = true }
        else if (event.key === Qt.Key_BracketLeft) { root.abs.chapterPrev(); event.accepted = true }
        else if (event.key === Qt.Key_BracketRight) { root.abs.chapterNext(); event.accepted = true }
      }

      Connect {
        id: setupView
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        visible: root.showSetup
        abs: root.abs
        fg: root.fg
        fontFamily: root.fontFamily
        canCancel: root.abs ? root.abs.configured === true : false
        onDone: root.editing = false
      }

      Column {
        id: contentColumn
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        visible: !root.showSetup
        spacing: Style.space(12)

        // ---------------- now playing ----------------
        Row {
          width: parent.width
          spacing: Style.space(12)
          visible: root.hasBook

          Item {
            width: Style.space(84)
            height: Style.space(84)

            Rectangle {
              anchors.fill: parent
              radius: Style.space(4)
              color: Qt.rgba(root.fg.r, root.fg.g, root.fg.b, 0.12)
              visible: bigCover.status !== Image.Ready
            }

            Image {
              id: bigCover
              anchors.fill: parent
              source: root.abs ? root.abs.cover : ""
              fillMode: Image.PreserveAspectCrop
              asynchronous: true
              cache: true
              smooth: true
              visible: status === Image.Ready
              sourceSize.width: 256
              sourceSize.height: 256
            }
          }

          Column {
            width: parent.width - Style.space(84) - Style.space(12)
            spacing: Style.space(3)
            anchors.verticalCenter: parent.verticalCenter

            Text {
              width: parent.width
              text: root.abs ? root.abs.title : ""
              color: root.fg
              font.family: root.fontFamily
              font.pixelSize: Style.font.body
              font.bold: true
              elide: Text.ElideRight
              maximumLineCount: 2
              wrapMode: Text.Wrap
            }
            Text {
              width: parent.width
              text: root.abs ? root.abs.author : ""
              color: root.dim
              font.family: root.fontFamily
              font.pixelSize: Style.font.bodySmall
              elide: Text.ElideRight
            }
            Text {
              width: parent.width
              visible: root.abs && root.abs.chapterCount > 1
              text: root.abs
                ? "Chapter " + (root.abs.chapterIndex + 1) + " of " + root.abs.chapterCount
                : ""
              color: root.faint
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
              elide: Text.ElideRight
            }
          }
        }

        Text {
          width: parent.width
          visible: !root.hasBook
          text: !root.abs ? ""
            : root.abs.connected ? "Nothing playing. Pick a book below."
            : root.abs.unavailableReason
          color: root.dim
          font.family: root.fontFamily
          font.pixelSize: Style.font.body
          wrapMode: Text.Wrap
        }

        // ---------------- position ----------------
        Column {
          width: parent.width
          spacing: Style.space(4)
          visible: root.hasBook

          readonly property real livePos: seekSlider.dragging
            ? seekSlider.liveValue
            : (root.abs ? Math.max(root.chStart, Math.min(root.chEnd, root.abs.position)) : 0)

          PanelSlider {
            id: seekSlider
            width: parent.width
            bar: root.bar
            minimum: root.chStart
            maximum: Math.max(root.chStart + 1, root.chEnd)
            value: root.abs
              ? Math.max(root.chStart, Math.min(root.chEnd, root.abs.position)) : 0
            step: 5
            onReleased: function (v) { if (root.abs) root.abs.seekTo(v) }
          }

          Item {
            width: parent.width
            height: chapterElapsed.implicitHeight

            Text {
              id: chapterElapsed
              anchors.left: parent.left
              text: root.fmt(parent.parent.livePos - root.chStart)
              color: root.dim
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
            }
            Text {
              anchors.horizontalCenter: parent.horizontalCenter
              width: parent.width * 0.52
              horizontalAlignment: Text.AlignHCenter
              text: root.abs && root.abs.chapterTitle ? root.abs.chapterTitle : ""
              color: root.faint
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
              elide: Text.ElideRight
            }
            Text {
              anchors.right: parent.right
              text: "-" + root.fmt(root.chEnd - parent.parent.livePos)
              color: root.dim
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
            }
          }

          // Whole-book progress. Deliberately not interactive.
          Column {
            width: parent.width
            spacing: Style.space(3)
            topPadding: Style.space(4)

            Rectangle {
              width: parent.width
              height: Math.max(3, Style.space(3))
              radius: height / 2
              color: Qt.rgba(root.fg.r, root.fg.g, root.fg.b, 0.18)

              Rectangle {
                anchors.left: parent.left
                anchors.top: parent.top
                anchors.bottom: parent.bottom
                width: parent.width * root.bookProgress
                radius: parent.radius
                color: Qt.rgba(root.fg.r, root.fg.g, root.fg.b, 0.65)
              }
            }

            Item {
              width: parent.width
              height: bookElapsed.implicitHeight

              Text {
                id: bookElapsed
                anchors.left: parent.left
                text: "Book  " + root.fmt(root.abs ? root.abs.position : 0)
                color: root.faint
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
              }
              Text {
                anchors.right: parent.right
                text: "-" + root.fmt(root.abs ? root.abs.duration - root.abs.position : 0)
                color: root.faint
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
              }
            }
          }
        }

        // ---------------- transport ----------------
        Row {
          width: parent.width
          spacing: Style.space(6)
          visible: root.hasBook

          property real cell: (width - Style.space(6) * 4) / 5

          Button {
            width: parent.cell
            text: "⏮"
            tooltipText: "Previous chapter"
            foreground: root.fg
            fontFamily: root.fontFamily
            bordered: true
            focusable: true
            onClicked: if (root.abs) root.abs.chapterPrev()
          }
          Button {
            width: parent.cell
            text: "↺" + root.skipSeconds
            tooltipText: "Back " + root.skipSeconds + " seconds"
            foreground: root.fg
            fontFamily: root.fontFamily
            bordered: true
            focusable: true
            onClicked: if (root.abs) root.abs.skip(-root.skipSeconds)
          }
          Button {
            width: parent.cell
            text: root.playing ? "❚❚" : "▶"
            tooltipText: root.playing ? "Pause" : "Play"
            foreground: root.fg
            fontFamily: root.fontFamily
            bordered: true
            focusable: true
            active: root.playing
            onClicked: if (root.abs) root.abs.toggle()
          }
          Button {
            width: parent.cell
            text: "↻" + root.skipSeconds
            tooltipText: "Forward " + root.skipSeconds + " seconds"
            foreground: root.fg
            fontFamily: root.fontFamily
            bordered: true
            focusable: true
            onClicked: if (root.abs) root.abs.skip(root.skipSeconds)
          }
          Button {
            width: parent.cell
            text: "⏭"
            tooltipText: "Next chapter"
            foreground: root.fg
            fontFamily: root.fontFamily
            bordered: true
            focusable: true
            onClicked: if (root.abs) root.abs.chapterNext()
          }
        }

        PanelSeparator { foreground: root.fg; visible: root.hasBook }

        // ---------------- speed ----------------
        PanelSectionHeader {
          width: parent.width
          text: "Speed"
          foreground: root.fg
          fontFamily: root.fontFamily
          visible: root.hasBook
        }

        Row {
          width: parent.width
          spacing: Style.space(4)
          visible: root.hasBook
          property real cell: (width - Style.space(4) * (root.speeds.length - 1)) / root.speeds.length

          Repeater {
            model: root.speeds
            delegate: Button {
              required property var modelData
              width: parent.cell
              text: String(modelData) + "x"
              foreground: root.fg
              fontFamily: root.fontFamily
              fontSize: Style.font.caption
              bordered: true
              focusable: true
              selected: root.abs && Math.abs(root.abs.speed - modelData) < 0.01
              onClicked: if (root.abs) root.abs.setSpeed(modelData)
            }
          }
        }

        // ---------------- volume ----------------
        PanelSectionHeader {
          width: parent.width
          text: root.abs && root.abs.muted
            ? "Volume  ·  muted"
            : "Volume  ·  " + Math.round(root.abs ? root.abs.volume : 0) + "%"
          foreground: root.fg
          fontFamily: root.fontFamily
        }

        Row {
          width: parent.width
          spacing: Style.space(8)

          Button {
            id: muteButton
            width: Style.space(40)
            text: root.abs && root.abs.muted ? "\uf026" : "\uf028"
            tooltipText: root.abs && root.abs.muted ? "Unmute" : "Mute"
            foreground: root.fg
            fontFamily: root.fontFamily
            bordered: true
            focusable: true
            selected: root.abs && root.abs.muted
            onClicked: if (root.abs) root.abs.toggleMute()
          }

          PanelSlider {
            width: parent.width - Style.space(40) - Style.space(8)
            anchors.verticalCenter: parent.verticalCenter
            bar: root.bar
            minimum: 0
            maximum: 100
            step: 1
            value: root.abs ? (root.abs.muted ? 0 : root.abs.volume) : 0
            onMoved: function (v) { if (root.abs) root.abs.setVolume(v) }
            onReleased: function (v) { if (root.abs) root.abs.setVolume(v) }
          }
        }

        // ---------------- sleep timer ----------------
        PanelSectionHeader {
          width: parent.width
          text: root.abs && root.abs.sleepRemaining !== null
            ? "Sleep timer  ·  " + root.fmt(root.abs.sleepRemaining) + " left"
            : "Sleep timer"
          foreground: root.fg
          fontFamily: root.fontFamily
          visible: root.hasBook
        }

        Row {
          width: parent.width
          spacing: Style.space(4)
          visible: root.hasBook
          property real cell: (width - Style.space(4) * (root.sleeps.length - 1)) / root.sleeps.length

          Repeater {
            model: root.sleeps
            delegate: Button {
              required property var modelData
              width: parent.cell
              text: modelData === 0 ? "Off" : String(modelData) + "m"
              foreground: root.fg
              fontFamily: root.fontFamily
              fontSize: Style.font.caption
              bordered: true
              focusable: true
              selected: root.abs
                && ((modelData === 0 && root.abs.sleepRemaining === null)
                  || (modelData > 0 && root.abs.sleepRemaining !== null
                      && Math.abs(root.abs.sleepRemaining - modelData * 60) < 90))
              onClicked: if (root.abs) root.abs.setSleep(modelData)
            }
          }
        }

        PanelSeparator { foreground: root.fg }

        // ---------------- chapters / library ----------------
        Row {
          width: parent.width
          spacing: Style.space(6)

          Button {
            width: Style.space(40)
            text: "⧉"
            tooltipText: "Pop out the mini player"
            foreground: root.fg
            fontFamily: root.fontFamily
            fontSize: Style.font.caption
            bordered: true
            focusable: true
            selected: root.abs && root.abs.miniOpen === true
            onClicked: if (root.abs) root.abs.toggleMini()
          }
          Button {
            width: (parent.width - Style.space(6) * 2 - Style.space(40)) / 2
            text: "Chapters"
            foreground: root.fg
            fontFamily: root.fontFamily
            fontSize: Style.font.caption
            bordered: true
            focusable: true
            selected: root.tab === "chapters"
            enabled: root.hasBook
            onClicked: { root.tab = "chapters"; if (root.abs) root.abs.refreshChapters() }
          }
          Button {
            width: (parent.width - Style.space(6) * 2 - Style.space(40)) / 2
            text: "Continue listening"
            foreground: root.fg
            fontFamily: root.fontFamily
            fontSize: Style.font.caption
            bordered: true
            focusable: true
            selected: root.tab === "books"
            onClicked: { root.tab = "books"; if (root.abs) root.abs.refreshContinue() }
          }
        }

        Item {
          width: parent.width
          height: Style.space(150)

          ListView {
            id: chapterList
            anchors.fill: parent
            visible: root.tab === "chapters" && root.hasBook
            clip: true
            model: root.abs ? root.abs.chapters : []
            spacing: Style.space(1)

            // ListView resets currentIndex whenever the model is replaced, so the
            // active chapter is tracked separately and drives the scroll position.
            property int activeChapter: root.abs ? root.abs.chapterIndex : -1

            function revealActive() {
              if (visible && activeChapter >= 0 && count > activeChapter)
                positionViewAtIndex(activeChapter, ListView.Center)
            }

            onActiveChapterChanged: revealActive()
            onVisibleChanged: revealActive()
            onCountChanged: Qt.callLater(revealActive)

            delegate: Rectangle {
              required property var modelData
              required property int index
              width: chapterList.width
              height: Style.space(24)
              radius: Style.space(3)
              readonly property bool isActive: index === chapterList.activeChapter
              color: chapterMouse.containsMouse
                ? Qt.rgba(root.fg.r, root.fg.g, root.fg.b, 0.12)
                : (isActive ? Qt.rgba(root.fg.r, root.fg.g, root.fg.b, 0.10) : "transparent")

              Text {
                anchors.left: parent.left
                anchors.leftMargin: Style.space(6)
                anchors.verticalCenter: parent.verticalCenter
                width: parent.width - Style.space(70)
                text: (index + 1) + ".  " + String(modelData.title || "")
                color: parent.isActive ? root.fg : root.dim
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
                font.bold: parent.isActive
                elide: Text.ElideRight
              }
              Text {
                anchors.right: parent.right
                anchors.rightMargin: Style.space(6)
                anchors.verticalCenter: parent.verticalCenter
                text: root.fmt(modelData.start)
                color: root.faint
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
              }

              MouseArea {
                id: chapterMouse
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: if (root.abs) root.abs.chapterAt(index)
              }
            }
          }

          ListView {
            id: bookList
            anchors.fill: parent
            visible: root.tab === "books" || !root.hasBook
            clip: true
            model: root.abs ? root.abs.continueItems : []
            spacing: Style.space(2)

            delegate: Rectangle {
              required property var modelData
              width: bookList.width
              height: Style.space(44)
              radius: Style.space(3)
              color: bookMouse.containsMouse
                ? Qt.rgba(root.fg.r, root.fg.g, root.fg.b, 0.12) : "transparent"

              Row {
                anchors.fill: parent
                anchors.margins: Style.space(4)
                spacing: Style.space(8)

                Image {
                  width: Style.space(36)
                  height: Style.space(36)
                  anchors.verticalCenter: parent.verticalCenter
                  source: String(modelData.cover || "")
                  fillMode: Image.PreserveAspectCrop
                  asynchronous: true
                  cache: true
                  sourceSize.width: 96
                  sourceSize.height: 96
                }

                Column {
                  anchors.verticalCenter: parent.verticalCenter
                  width: parent.width - Style.space(36) - Style.space(8)
                  spacing: Style.space(1)

                  Text {
                    width: parent.width
                    text: String(modelData.title || "")
                    color: root.abs && root.abs.itemId === modelData.id ? root.fg : root.dim
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.caption
                    font.bold: root.abs && root.abs.itemId === modelData.id
                    elide: Text.ElideRight
                  }
                  Text {
                    width: parent.width
                    text: String(modelData.author || "")
                    color: root.faint
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.caption
                    elide: Text.ElideRight
                  }
                }
              }

              MouseArea {
                id: bookMouse
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: if (root.abs) root.abs.play(modelData.id)
              }
            }
          }

          Text {
            anchors.centerIn: parent
            visible: bookList.visible && bookList.count === 0
            text: "Nothing in progress"
            color: root.faint
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
          }
        }

        // ---------------- server ----------------
        PanelSeparator {
          width: parent.width
          foreground: root.fg
        }

        Item {
          width: parent.width
          height: Math.max(serverLabel.implicitHeight, editKeyButton.implicitHeight)

          Text {
            id: serverLabel
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
            width: parent.width - editKeyButton.width - Style.space(8)
            text: root.abs && root.abs.serverUrl !== ""
              ? String(root.abs.serverUrl).replace(/^https?:\/\//, "")
              : "No server"
            color: root.faint
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
            elide: Text.ElideLeft
          }

          Button {
            id: editKeyButton
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            text: root.abs && root.abs.configured ? "Edit API key" : "Add API key"
            foreground: root.fg
            fontFamily: root.fontFamily
            fontSize: Style.font.caption
            bordered: true
            focusable: true
            onClicked: { root.editing = true; setupView.reset() }
          }
        }
      }
    }
  }
}
