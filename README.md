# Audiobookshelf Player for Omarchy

![The player panel and the floating mini player](preview.png)

A bar widget and player for a self-hosted [Audiobookshelf](https://www.audiobookshelf.org)
server. Artwork, chapter-scoped scrubbing, playback speed, a sleep timer, and a
detachable floating mini player. Progress syncs back to the server, so a phone
app picks up wherever the desktop stopped.

## Install

    omarchy plugin add https://github.com/thejko/omarchy-audiobookshelf.git --enable

Click the headphones icon, paste your server address and an API token, press
Connect. There is nothing to copy into place afterward.

Audiobookshelf keeps the token under Settings, Users, your user, API Token. If
your server is served under a path, include it, as in
`https://home.example.com/audiobookshelf`.

Change it later with **Edit API key** at the bottom of the panel. **Sign out**
there deletes it.

## Using it

The bar icon opens the player on left click, plays or pauses on middle click,
skips forward on right click, and seeks on scroll.

In the panel, `Space` plays or pauses, the arrows skip, and `[` and `]` change
chapter. The pop-out button detaches the mini player, a floating card you can
scroll over to change volume and middle click to mute.

There is a CLI in `bin/abs`. Symlink it if you want it on PATH:

    ln -s ~/.config/omarchy/plugins/io.github.thejko.audiobookshelf/bin/abs ~/.local/bin/abs

    abs                  status
    abs pick             choose from in-progress and play
    abs search <words>   search the library and play
    abs setup            set the server and token from a terminal
    abs toggle | ff | rw | next | prev | speed 1.5 | volume 60 | sleep 30

Widget settings live in `~/.config/omarchy/shell.json`: `skipSeconds`,
`showTitle`, `maxTitleWidth`.

## Dependencies

`python3` with only the standard library and `mpv`. `ffprobe` from `ffmpeg` is
used for one thing: reading the sample rate of a book split into mp3 files,
which Audiobookshelf does not report for that format. Without it those books
still play, but they take several seconds to start instead of a fraction of
one. No Python packages, no build step, and nothing fetched at install time.

## What it runs, and what it can reach

`bin/absd.py` is a background daemon that owns mpv and one Audiobookshelf
session. The bar widget starts it on demand and talks to it over a unix socket
at `$XDG_RUNTIME_DIR/abs/control.sock`, mode 600. It reaches one host, the
server you enter.

No sudo or pkexec is required. There is no systemd unit, no root, and no
second Quickshell process.

Your API token is stored in `~/.config/abs/config` at mode 600, and only when
you press Connect. You type it into the panel, so the shell handles it once on
the way in. After that it travels over the control socket, and the daemon never
sends it back.

It is never a command-line argument. mpv is given a bearer header over its own
IPC socket, so the playback EDL under `$XDG_RUNTIME_DIR` holds bare addresses
and is written mode 600. Cover art reaches the bar widget as a path to a file
the daemon has already fetched. `ffprobe`, on the one path that still runs it,
is handed a local file. A redirect away from your server's origin gets the
request without the header.

While a book is loaded, mpv holds the token in memory and will hand it to
anything that can talk to `$XDG_RUNTIME_DIR/abs/mpv.sock`. That socket is mode
600 inside a directory only you can enter, the same reach as the config file
itself. Signing out deletes the token and unloads the book.

`bin/abs-mini-geom` calls `hyprctl` to float and place the mini player window,
because a plugin cannot ship a Hyprland window rule. It touches that one window.

## Removal

    abs quit
    omarchy plugin remove io.github.thejko.audiobookshelf
    rm -rf ~/.config/abs ~/.cache/abs ~/.local/state/abs-omarchy
    rm -f ~/.local/bin/abs      # only if you made the symlink

## License

MIT, see `LICENSE`. Built and tested against Audiobookshelf 2.36.0.
