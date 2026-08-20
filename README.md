# Audiobookshelf Player for Omarchy

Audiobookshelf in the Omarchy bar: a headphones icon that opens a player with
artwork, chapter-scoped scrubbing, playback speed, and a sleep timer. Listening
progress syncs back to the server, so a phone app picks up wherever the desktop
stopped, and the other way around.

## Install

    omarchy plugin add https://github.com/thejko/omarchy-audiobookshelf.git --enable

Everything the plugin needs ships in the folder, so there is nothing to copy
into place afterward. Click the headphones icon in the bar, paste your server
address and an API token, and press Connect.

Create the token in Audiobookshelf under **Settings, Users, your user, API
Token**. If your server is served under a path, include it:
`https://home.example.com/audiobookshelf`.

To change the token or move to a different server later, open the player and
press **Edit API key** at the bottom. **Sign out** on that form deletes the
stored token.

Optionally put the command-line client on your PATH:

    ln -s ~/.config/omarchy/plugins/io.github.thejko.audiobookshelf/bin/abs ~/.local/bin/abs
    abs setup            # the same setup, from a terminal

## Removal

    abs quit                    # the daemon outlives the folder otherwise
    omarchy plugin remove io.github.thejko.audiobookshelf
    rm -rf ~/.config/abs ~/.cache/abs ~/.local/state/abs-omarchy
    rm -f ~/.local/bin/abs      # only if you made the symlink above

That removes the plugin, the stored API token, the cover cache, and the
remembered volume and window geometry. Nothing is installed outside those
paths, and nothing is left running.

## Dependencies

Beyond Omarchy itself:

| Needs | For |
|---|---|
| `python3` (standard library only) | the daemon and both helpers |
| `mpv` | playback, driven over its JSON IPC socket |
| `ffprobe`, from `ffmpeg` | reads one track's sample rate, see the EDL note below |
| `hyprctl` | places the floating mini player; only that window depends on it |

No third-party Python packages, no build step, and no network access at install
time.

## What runs, and with what access

Omarchy plugins run unsandboxed inside the long-running shell process, so it is
worth being precise about what this one does.

- **A background daemon**, `bin/absd.py`, started on demand by the bar widget or
  by the `abs` CLI. It is a plain user process, not a systemd unit. The bar
  widget supervises it, so `abs quit` while the shell is running stops playback
  and the daemon comes back idle; it stays down once the shell is gone, and it
  does not survive logout. Idle it is one Python process with no mpv attached.
  It listens on a unix socket at `$XDG_RUNTIME_DIR/abs/control.sock`, created
  mode 600 in your own runtime directory and not reachable from the network.
- **An mpv child process** with its own IPC socket in the same directory.
- **No elevated privileges.** Nothing runs as root, nothing is installed
  system-wide, and no `sudo` is invoked.
- **Network access** to exactly one host: the Audiobookshelf server you enter.

### Where the token lives

`~/.config/abs/config`, written mode 600 in a directory forced to mode 700.

The setup form hands the token to the daemon **over the control socket**, not as
a command-line argument, so it never appears in your process list. The daemon is
the only thing that reads it; the shell process holds it only for the moment it
takes to submit the form. There is no way to read a stored token back out of the
daemon, so **Sign out** deletes it rather than revealing it.

## How it is put together

Two pieces, deliberately split so the player works with or without the shell:

| Piece | Path | Job |
|---|---|---|
| Daemon | `bin/absd.py` | Owns mpv and the Audiobookshelf session, syncs progress, serves the control socket |
| CLI | `bin/abs` | Drives the daemon from a terminal, and starts it on demand |
| Geometry helper | `bin/abs-mini-geom` | Remembers the floating mini player's size and position |
| Plugin | `*.qml` | Bar icon, player panel, setup form: a thin client over the socket |

### The socket, and why it is rebuilt rather than reconnected

At login the shell starts a second or two before the daemon has bound its
socket, so the shell's first connect always loses that race. A Quickshell
`Socket` cannot recover from that on its own: `QLocalSocket` reports
`ServerNotFoundError` without ever emitting `disconnected`, so the `Socket`
keeps its internal object, never emits `connectionStateChanged`, and every later
`connected = true` is a silent no-op, because it only dials when that internal
object is null. The player would sit on "Starting the Audiobookshelf player..."
until the shell was restarted by hand.

So the socket lives in a `Loader` and the **whole object is destroyed and
rebuilt for each attempt**, with backoff, and a failed attempt also runs
`bin/abs status` to start the daemon. Recovery from a cold start takes about
half a second.

A second trap sits right behind that one: a unix socket connects
*synchronously*, so the success handler runs while the object is still being
built and `Loader.item` is still null. Anything in that handler that reaches the
socket through `item` has to wait a turn with `Qt.callLater`.

### Why mpv sees one continuous stream

A book is many files. The daemon writes an mpv EDL that stitches every track
into one virtual stream, so mpv's position **is** the book position and no
offset math is needed in the player, the panel, or the sync loop. Chapters ship
as an ffmetadata file, so mpv's own chapter commands are book chapters.

Each EDL part carries `!delay_open`, so mpv opens a track only when playback
reaches it. Without it, mpv opens all 94 parts of a 34-hour book up front:
**18 seconds to start, against 0.1 seconds with it.**

`!delay_open` needs a sample rate that the Audiobookshelf API does not report,
so the daemon probes the first track with ffprobe and assumes the book is
uniform. If the probe fails it falls back to an eager EDL, which is slow to open
but still correct.

## The two surfaces

**Bar panel** (click the headphones icon): everything. Artwork, chapter-scoped
scrubbing, a read-only whole-book bar, transport, speed, a volume slider with a
mute button, sleep timer, the chapter list, Continue listening, and the server
footer with **Edit API key**.

**Floating mini player** (the pop-out button in the panel, or
`omarchy-shell io.github.thejko.audiobookshelf mini`): a media card with the cover as the
backdrop and only the essentials over a gradient scrim: title, chapter progress,
and the five transport buttons. **Scroll anywhere over the card to change
volume, middle click to mute**, with a readout that fades after a moment. Speed
and the sleep timer are deliberately absent; they live in the panel.

It is a real toplevel window, so Hyprland moves, resizes, and pins it like any
other. A plugin cannot ship a Hyprland window rule, so `bin/abs-mini-geom`
floats the card itself on open rather than asking you to add a rule to your own
config. The dispatcher toggles, so it only fires when the window is actually
tiled: an existing rule of your own still wins and nothing fights over it.
Size and position are remembered between opens by `bin/abs-mini-geom`,
which stores them in `~/.local/state/abs-omarchy/mini-geom.json`. It saves every
few seconds while the window is open and again as it closes, and its restore
waits for Hyprland to map the window first, because dispatching at creation time
is too early.

### Things that fought back

**Quickshell drives its own surface size**, so a Hyprland `size` window rule is
overridden and silently ignored. The window dimensions live in `MiniPlayer.qml`.
The card stops shrinking at 240x240; below that the content pushes the window
back open.

**Volume must be set on mpv's command line, not over IPC after start.**
Observing the `volume` property makes mpv emit its own default of 100 straight
after registration, which clobbers the remembered value. It is persisted in
`~/.local/state/abs-omarchy/volume.json` and survives daemon restarts.

**Omarchy's Hyprland takes `hyprctl dispatch` as a Lua expression**, not the
classic string form. The working call is
`hyprctl dispatch 'hl.dsp.window.move({ exact = true, x = 100, y = 100, window = "title:^(Audiobookshelf)$" })'`,
and note that `resize` also takes its dimensions in `x` and `y`.

## Endpoints

Against Audiobookshelf 2.36.0. The public API docs are wrong about two of these;
what follows is what the live server answers on:

- `GET /api/me` validates the address and token during setup
- `POST /api/items/{id}/play` opens a session, returns tracks, chapters, and the resume point
- `POST /api/session/{id}/sync` every 15s while playing, and on pause
- `POST /api/session/{id}/close` on stop or shutdown
- `GET /api/me/items-in-progress` feeds Continue listening

## Controls

Bar icon: left click opens the player, middle click plays or pauses, right click
skips forward, scroll wheel seeks by the skip amount.

In the panel: `Space` play/pause, arrow keys skip, `[` and `]` change chapter.

From a terminal:

    abs                 status
    abs setup           point the player at a server, store an API token
    abs signout         forget the server and delete the token
    abs pick            choose from in-progress and play
    abs search <words>  search the library and play
    abs toggle          play or pause
    abs ff / abs rw     skip
    abs next / prev     chapter
    abs speed 1.5       playback speed
    abs volume 60       volume, or +5 / -5 to nudge it
    abs mute            toggle mute
    abs sleep 30        sleep timer, 0 cancels
    abs chapter         list chapters
    abs quit            stop playback and shut the daemon down

From a script or a keybinding:

    omarchy-shell io.github.thejko.audiobookshelf toggle       # open or close the panel
    omarchy-shell io.github.thejko.audiobookshelf playPause
    omarchy-shell io.github.thejko.audiobookshelf mini         # the floating player
    omarchy-shell io.github.thejko.audiobookshelf editKey      # open the setup form

## Settings

Per widget in `~/.config/omarchy/shell.json`: `skipSeconds` (default 30),
`showTitle`, `maxTitleWidth`.

## License

MIT. See `LICENSE`.
