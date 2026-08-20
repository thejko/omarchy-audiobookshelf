import QtQuick
import Quickshell
import Quickshell.Io

// Shared state for the bar widget and the player panel. All playback and all
// Audiobookshelf traffic belong to the abs daemon; this is a thin client over
// its JSON-lines control socket. The setup form is the one place the shell
// touches the API token, on its way to the daemon; nothing the daemon sends
// back carries it.
Item {
  id: root

  visible: false
  width: 0
  height: 0

  property var shell: null
  property var manifest: null
  property var pluginRegistry: null

  readonly property string socketPath:
    String(Quickshell.env("XDG_RUNTIME_DIR") || "/tmp") + "/abs/control.sock"

  // The daemon and the two helpers ship inside the plugin, so a plain
  // `omarchy plugin add <repo>` is the entire install and nothing has to be
  // copied to a fixed path. Everything is addressed relative to this file.
  readonly property string binDir:
    Qt.resolvedUrl("bin").toString().replace(/^file:\/\//, "")
  readonly property string absCli: binDir + "/abs"
  readonly property string geomCli: binDir + "/abs-mini-geom"

  // ---- now playing ----
  property bool connected: false
  // Set up means the daemon holds a server address and a working API token.
  // Until then the panel shows its setup form instead of an empty player.
  property bool configured: false
  property string serverUrl: ""
  property bool loaded: false
  property bool loading: false
  property bool playing: false
  property string itemId: ""
  property string title: ""
  property string author: ""
  property string cover: ""
  property real position: 0
  property real duration: 0
  property real speed: 1.0
  property real volume: 100
  property bool muted: false
  property int chapterIndex: -1
  property string chapterTitle: ""
  property real chapterStart: 0
  property real chapterEnd: 0
  property int chapterCount: 0
  property var sleepRemaining: null

  // ---- lists, filled on demand ----
  property var continueItems: []
  property var chapters: []

  readonly property bool hasBook: loaded && title !== ""
  readonly property real progress: duration > 0 ? position / duration : 0

  property int nextId: 1
  property var pending: ({})

  signal bookChanged()

  function send(cmd, args, cb) {
    if (!sock || !sock.connected) {
      scheduleRetry(true)
      if (typeof cb === "function") cb(null)
      return
    }
    var id = nextId++
    var payload = { cmd: String(cmd), args: args || {}, id: id }
    if (typeof cb === "function") {
      var next = ({})
      for (var k in pending) next[k] = pending[k]
      next[String(id)] = cb
      pending = next
    }
    sock.write(JSON.stringify(payload) + "\n")
    sock.flush()
  }

  function applyState(s) {
    if (!s) return
    var previous = itemId
    configured = s.configured === true
    serverUrl = String(s.serverUrl || "")
    loaded = s.loaded === true
    loading = s.loading === true
    playing = s.playing === true
    itemId = String(s.itemId || "")
    title = String(s.title || "")
    author = String(s.author || "")
    cover = s.cover ? "file://" + String(s.cover) : ""
    position = Number(s.position || 0)
    duration = Number(s.duration || 0)
    speed = Number(s.speed || 1)
    volume = Number(s.volume === undefined ? 100 : s.volume)
    muted = s.muted === true
    chapterIndex = Number(s.chapterIndex === undefined ? -1 : s.chapterIndex)
    chapterTitle = String(s.chapterTitle || "")
    chapterStart = Number(s.chapterStart || 0)
    chapterEnd = Number(s.chapterEnd || 0)
    chapterCount = Number(s.chapterCount || 0)
    sleepRemaining = s.sleepRemaining === null ? null : Number(s.sleepRemaining)
    if (itemId !== previous) {
      chapters = []
      root.bookChanged()
    }
  }

  function handleLine(line) {
    var msg
    try {
      msg = JSON.parse(String(line))
    } catch (e) {
      return
    }
    if (msg.type === "state") {
      applyState(msg.state)
      return
    }
    if (msg.state) applyState(msg.state)
    if (msg.id !== undefined) {
      var key = String(msg.id)
      var cb = pending[key]
      if (cb) {
        var next = ({})
        for (var k in pending) if (k !== key) next[k] = pending[k]
        pending = next
        cb(msg)
      }
    }
  }

  // ---- commands ----
  function toggle() { send("toggle", {}) }
  function pause() { send("pause", {}) }
  function resume() { send("resume", {}) }
  function skip(seconds) { send("seek", { delta: Number(seconds) }) }
  function seekTo(pos) { send("seekto", { pos: Number(pos) }) }
  function setSpeed(v) { send("speed", { value: Number(v) }) }
  function setVolume(v) { send("volume", { value: Number(v) }) }
  function volumeDelta(d) { send("volumedelta", { delta: Number(d) }) }
  function toggleMute() { send("mute", {}) }
  function chapterNext() { send("chapnext", {}) }
  function chapterPrev() { send("chapprev", {}) }
  function chapterAt(i) { send("chapter", { index: Number(i) }) }
  function setSleep(minutes) { send("sleep", { minutes: Number(minutes) }) }
  function stop() { send("stop", {}) }

  function play(id) {
    loading = true
    send("play", { itemId: String(id) }, function (msg) {
      loading = false
    })
  }

  // ---- setup ----
  //
  // The token travels over the control socket, never as a process argument, so
  // it does not show up in anyone's process list. It is written once and never
  // read back out of the daemon.
  function setConfig(url, token, cb) {
    send("setconfig", { url: String(url), token: String(token) }, function (msg) {
      if (typeof cb === "function")
        cb(msg && msg.ok === true, msg ? String(msg.error || "") : "The player is not responding.")
      if (msg && msg.ok) root.refreshContinue()
    })
  }

  function signOut() {
    send("signout", {}, function () { root.continueItems = [] })
  }

  // Covers arrive as paths to files the daemon has already fetched, never as
  // addresses with a credential in them, so nothing here has to be kept out
  // of the image cache.
  function withCovers(items) {
    return items.map(function (item) {
      item.cover = item.cover ? "file://" + String(item.cover) : ""
      return item
    })
  }

  function refreshContinue() {
    if (!configured) return
    send("continue", {}, function (msg) {
      if (msg && msg.ok && msg.items) root.continueItems = root.withCovers(msg.items)
    })
  }

  function refreshChapters() {
    if (chapters.length > 0 || !configured) return
    send("chapters", {}, function (msg) {
      if (msg && msg.ok && msg.chapters) root.chapters = msg.chapters
    })
  }

  // ---- detachable mini player ----
  property bool miniOpen: false

  function showMini() { miniOpen = true }

  // Capture geometry before the window goes away, so the next open matches.
  function hideMini() {
    if (miniOpen) geomSave.running = true
    miniCloseTimer.restart()
  }

  function toggleMini() {
    if (miniOpen) hideMini()
    else showMini()
  }

  function ensureDaemon() {
    if ((sock && sock.connected) || starter.running) return
    starter.running = true
  }

  function formatTime(t) {
    var n = Math.max(0, Math.floor(Number(t) || 0))
    var h = Math.floor(n / 3600)
    var m = Math.floor((n % 3600) / 60)
    var s = n % 60
    function pad(x) { return x < 10 ? "0" + x : String(x) }
    return h > 0 ? h + ":" + pad(m) + ":" + pad(s) : m + ":" + pad(s)
  }

  Loader {
    id: miniLoader
    active: root.miniOpen
    source: Qt.resolvedUrl("MiniPlayer.qml")
    onLoaded: {
      item.abs = root
      item.dismissed.connect(function () { root.hideMini() })
      geomRestoreTimer.restart()
    }
  }

  // Wayland gives the client no say over its position, so size and position are
  // restored through Hyprland once the window exists.
  Process {
    id: geomRestore
    command: [root.geomCli, "restore"]
  }

  Process {
    id: geomSave
    command: [root.geomCli, "save"]
  }

  Timer {
    id: geomRestoreTimer
    interval: 350
    repeat: false
    onTriggered: geomRestore.running = true
  }

  Timer {
    id: miniCloseTimer
    interval: 220
    repeat: false
    onTriggered: root.miniOpen = false
  }

  // Track moves and resizes the user makes by hand.
  Timer {
    interval: 4000
    running: root.miniOpen
    repeat: true
    onTriggered: if (!geomSave.running) geomSave.running = true
  }

  // ---- control socket ----
  //
  // The socket lives in a Loader and the whole object is thrown away and
  // rebuilt for every attempt, because a Quickshell Socket cannot re-dial once
  // a connect has failed. QLocalSocket reports ServerNotFoundError without ever
  // emitting `disconnected`, so Socket keeps its internal QLocalSocket, leaves
  // `connected` false, and never emits connectionStateChanged; from then on
  // `connected = true` is a silent no-op because it only dials when that
  // internal object is null. This is not a corner case: at login the shell
  // starts before the daemon has created the socket, so the first connect
  // always loses that race and the player would stay stuck on "starting".

  readonly property var sock: sockLoader.item

  property int retryDelay: 300
  property bool retryPending: false
  property int failedAttempts: 0

  // Shown by the panel and the bar tooltip while there is no connection.
  readonly property string unavailableReason: failedAttempts < 4
    ? "Starting the Audiobookshelf player..."
    : "The Audiobookshelf player will not start. Run `abs status` in a terminal for the reason."

  function socketReady() {
    if (!sock || !sock.connected) return
    send("subscribe", {}, function (msg) {
      if (msg && msg.state) applyState(msg.state)
      if (root.configured) root.refreshContinue()
    })
  }

  function scheduleRetry(startDaemon) {
    root.connected = false
    if (retryPending) return
    retryPending = true
    if (startDaemon !== false) ensureDaemon()
    // Tear the failed socket down outside its own signal handler.
    Qt.callLater(function () { sockLoader.active = false })
    retryTimer.interval = retryDelay
    retryDelay = Math.min(Math.floor(retryDelay * 1.8), 8000)
    retryTimer.restart()
  }

  Component {
    id: sockComponent

    Socket {
      path: root.socketPath
      connected: true


      parser: SplitParser {
        splitMarker: "\n"
        onRead: function (line) { root.handleLine(line) }
      }

      onConnectionStateChanged: {
        if (connected) {
          root.connected = true
          root.retryDelay = 300
          root.failedAttempts = 0
          root.pending = ({})
          // A unix socket connects synchronously, so this runs while the object
          // is still being built and sockLoader.item is null. Anything that has
          // to reach the socket waits a turn for the Loader to catch up.
          Qt.callLater(root.socketReady)
        } else {
          root.loaded = false
          root.playing = false
          root.failedAttempts++
          root.scheduleRetry(true)
        }
      }

      // A failed connect only ever arrives here, never as a state change.
      onError: function (err) {
        root.failedAttempts++
        root.scheduleRetry(true)
      }
    }
  }

  Loader {
    id: sockLoader
    active: true
    sourceComponent: sockComponent
  }

  Timer {
    id: retryTimer
    repeat: false
    onTriggered: {
      root.retryPending = false
      sockLoader.active = false
      sockLoader.active = true
    }
  }

  // The daemon starts on demand; `abs status` is the cheapest way to trigger it.
  Process {
    id: starter
    command: [root.absCli, "status"]
    // Do not shorten the backoff here. If the daemon cannot start at all, `abs
    // status` exits immediately and a reset would spin the CLI in a hot loop.
    onExited: { if (!root.retryPending) root.scheduleRetry(false) }
  }
}
