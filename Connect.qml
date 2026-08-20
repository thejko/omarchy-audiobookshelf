import QtQuick
import qs.Commons
import qs.Ui

// First-run setup. Shown by Panel.qml whenever the daemon is reachable but has
// no server yet, so a fresh install lands on something actionable instead of an
// empty player.
//
// The token is handed straight to the daemon over its control socket, which
// writes it to ~/.config/abs/config at mode 600. It is never passed as a
// process argument, never written to a log, and never read back out for
// display: signing out deletes it rather than revealing it.
Column {
  id: root

  property var abs: null
  property color fg: Color.foreground
  property string fontFamily: Style.font.family

  readonly property color dim: Qt.darker(fg, 1.35)
  readonly property color faint: Qt.darker(fg, 1.7)

  // True once a server is stored: the form is then an edit rather than a
  // first run, so it can be backed out of and the account can be dropped.
  property bool canCancel: false

  property bool busy: false
  property string errorText: ""

  signal done()

  spacing: Style.space(10)

  function submit() {
    if (busy || !abs) return
    errorText = ""
    if (urlField.text.trim() === "" || tokenField.text === "") {
      errorText = "Enter both a server address and an API token."
      return
    }
    busy = true
    abs.setConfig(urlField.text, tokenField.text, function (ok, error) {
      root.busy = false
      if (ok) {
        tokenField.text = ""
        root.errorText = ""
        root.done()
      } else {
        root.errorText = error
      }
    })
  }

  // Re-entered on every open, so an edit starts from the stored address with
  // an empty token box rather than whatever was half-typed last time.
  function reset() {
    errorText = ""
    busy = false
    tokenField.text = ""
    if (abs && abs.serverUrl !== "") {
      urlField.text = abs.serverUrl
      // Show the scheme and host rather than the tail of a long address.
      urlField.cursorPosition = 0
    }
    if (urlField.text === "") urlField.forceActiveFocus()
    else tokenField.forceActiveFocus()
  }

  Text {
    width: parent.width
    text: "Connect to Audiobookshelf"
    color: root.fg
    font.family: root.fontFamily
    font.pixelSize: Style.font.body
    font.bold: true
  }

  Text {
    width: parent.width
    text: root.canCancel
      ? "Replace the stored API token, or point the player at a different server."
      : "Point this at your server once. Progress then syncs both ways, so a "
        + "phone app picks up wherever the desktop stopped."
    color: root.dim
    font.family: root.fontFamily
    font.pixelSize: Style.font.caption
    wrapMode: Text.Wrap
  }

  PanelSectionHeader {
    text: "Server address"
    foreground: root.fg
    fontFamily: root.fontFamily
  }

  TextField {
    id: urlField
    width: parent.width
    placeholderText: "https://audiobookshelf.example.com"
    foreground: root.fg
    font.family: root.fontFamily
    enabled: !root.busy
    onAccepted: tokenField.forceActiveFocus()
  }

  Text {
    width: parent.width
    text: "Include the path if the server is served under one, for example "
        + "https://home.example.com/audiobookshelf."
    color: root.faint
    font.family: root.fontFamily
    font.pixelSize: Style.font.caption
    wrapMode: Text.Wrap
  }

  PanelSectionHeader {
    text: "API token"
    foreground: root.fg
    fontFamily: root.fontFamily
  }

  TextField {
    id: tokenField
    width: parent.width
    password: true
    placeholderText: "Paste your API token"
    foreground: root.fg
    font.family: root.fontFamily
    enabled: !root.busy
    onAccepted: root.submit()
  }

  Text {
    width: parent.width
    text: "In Audiobookshelf: Settings, then Users, then your user, then API Token."
    color: root.faint
    font.family: root.fontFamily
    font.pixelSize: Style.font.caption
    wrapMode: Text.Wrap
  }

  Text {
    width: parent.width
    visible: root.errorText !== ""
    text: root.errorText
    color: root.fg
    font.family: root.fontFamily
    font.pixelSize: Style.font.caption
    wrapMode: Text.Wrap
  }

  Row {
    width: parent.width
    spacing: Style.space(6)

    readonly property int slots: root.canCancel ? 3 : 1
    readonly property real slotWidth:
      (width - (slots - 1) * Style.space(6)) / slots

    Button {
      width: parent.slotWidth
      text: root.busy ? "Checking..." : (root.canCancel ? "Save" : "Connect")
      foreground: root.fg
      fontFamily: root.fontFamily
      fontSize: Style.font.body
      bordered: true
      focusable: true
      enabled: !root.busy
      onClicked: root.submit()
    }

    Button {
      width: parent.slotWidth
      visible: root.canCancel
      text: "Cancel"
      foreground: root.fg
      fontFamily: root.fontFamily
      fontSize: Style.font.body
      bordered: true
      focusable: true
      enabled: !root.busy
      onClicked: { root.errorText = ""; root.done() }
    }

    // Deletes the token rather than showing it. There is no way to read a
    // stored token back out of the daemon, by design.
    Button {
      width: parent.slotWidth
      visible: root.canCancel
      text: "Sign out"
      foreground: root.fg
      fontFamily: root.fontFamily
      fontSize: Style.font.body
      bordered: true
      focusable: true
      enabled: !root.busy
      onClicked: {
        if (root.abs) root.abs.signOut()
        urlField.text = ""
        tokenField.text = ""
        root.errorText = ""
        root.done()
      }
    }
  }
}
