#!/usr/bin/env python3
"""abs-omarchy daemon: Audiobookshelf playback engine for Omarchy.

Owns one mpv process and one Audiobookshelf playback session, keeps the two in
sync, and exposes a JSON-lines control socket for the CLI and the Quickshell
plugin. mpv sees the whole book as a single continuous stream via a lazy EDL,
so mpv's position is the book position and no offset math is needed anywhere.

The API token is in nothing this daemon writes, spawns, or answers with. It
reaches mpv as a bearer header over mpv's own IPC socket, so the EDL and the
cover addresses the shell sees carry no credential and every helper the daemon
runs is handed a local path. While a book is loaded mpv holds the token in
memory, behind a mode 600 socket in a directory only its owner can enter.
"""

import concurrent.futures
import json
import os
import socket
import subprocess
import sys
import tempfile
import threading
import time
import urllib.error
import urllib.parse
import urllib.request

CONFIG = os.path.expanduser("~/.config/abs/config")
RUNDIR = os.path.join(os.environ.get("XDG_RUNTIME_DIR", "/tmp"), "abs")
CTRL_SOCK = os.path.join(RUNDIR, "control.sock")
MPV_SOCK = os.path.join(RUNDIR, "mpv.sock")
CACHE = os.path.expanduser("~/.cache/abs")
STATE = os.path.expanduser("~/.local/state/abs-omarchy")
COVERS = os.path.join(CACHE, "covers")
SYNC_INTERVAL = 15.0
CLIENT_NAME = "abs-omarchy"
CLIENT_VERSION = "0.1.0"

MIME_TYPES = [
    "audio/flac", "audio/mpeg", "audio/mp4", "audio/aac",
    "audio/x-m4b", "audio/x-m4a", "audio/ogg", "audio/opus", "audio/wav",
]

# Every container an audiobook turns up in reports its audio time base as
# 1/sample_rate, except mp3, which always says 1/14112000. A denominator
# outside this set is describing the container, not the audio.
SAMPLE_RATES = (8000, 11025, 12000, 16000, 22050, 24000, 32000,
                44100, 48000, 64000, 88200, 96000, 176400, 192000)

# Cover art is a JPEG. Anything past this is not one, and reading it would
# only give a hostile or broken server a way to fill this process's memory.
MAX_COVER = 8 << 20


def log(*a):
    print("[absd]", *a, file=sys.stderr, flush=True)


def scrub(text, secret):
    """Keep a credential out of anything the daemon logs or answers with."""
    return str(text).replace(secret, "<token>") if secret else str(text)


def origin(url):
    parts = urllib.parse.urlsplit(url)
    return parts.scheme, parts.netloc


class SameOriginAuth(urllib.request.HTTPRedirectHandler):
    """Drop the bearer header when a redirect leaves the server's origin.

    urllib copies a request's headers onto the redirected request without
    looking at where it is going, so a server that answered with a 302 to
    somewhere else would be handing that host the API token.
    """

    def redirect_request(self, req, fp, code, msg, headers, newurl):
        new = super().redirect_request(req, fp, code, msg, headers, newurl)
        if new is not None and origin(newurl) != origin(req.full_url):
            new.headers = {k: v for k, v in new.headers.items()
                           if k.lower() != "authorization"}
        return new


OPENER = urllib.request.build_opener(SameOriginAuth)


def rate_from_timebase(timebase):
    """Sample rate from an Audiobookshelf audio time base, or None."""
    try:
        num, den = str(timebase).split("/")
        if int(num) == 1 and int(den) in SAMPLE_RATES:
            return int(den)
    except (AttributeError, ValueError):
        pass
    return None


def write_private(path, data):
    """Write a file nobody but the user can open, and return its path."""
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "wb" if isinstance(data, bytes) else "w") as fh:
        fh.write(data)
    os.chmod(path, 0o600)
    return path


def load_config():
    """Read the server address and API token, or (None, None) if unset.

    A missing config is not fatal. The daemon serves its socket either way so
    the panel can tell "not set up yet" apart from "the player will not start",
    and offer its setup form instead of spinning forever.
    """
    cfg = {}
    try:
        with open(CONFIG) as fh:
            for line in fh:
                line = line.strip()
                if not line or line.startswith("#") or "=" not in line:
                    continue
                k, v = line.split("=", 1)
                cfg[k.strip()] = v.strip()
    except FileNotFoundError:
        return None, None
    if not cfg.get("ABS_URL") or not cfg.get("ABS_TOKEN"):
        return None, None
    return cfg["ABS_URL"].rstrip("/"), cfg["ABS_TOKEN"]


def normalize_url(url):
    """Accept what a person actually types: bare hosts, trailing slashes."""
    url = (url or "").strip().rstrip("/")
    if not url:
        return ""
    if "://" not in url:
        url = "https://" + url
    return url


def save_config(url, token):
    """Write the token 0600, through a temp file so a crash cannot truncate it."""
    os.makedirs(os.path.dirname(CONFIG), exist_ok=True)
    os.chmod(os.path.dirname(CONFIG), 0o700)
    tmp = CONFIG + ".tmp"
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w") as fh:
        fh.write("# Written by the Audiobookshelf Omarchy plugin.\n")
        fh.write("ABS_URL=%s\n" % url)
        fh.write("ABS_TOKEN=%s\n" % token)
    os.replace(tmp, CONFIG)


class Abs:
    """Minimal Audiobookshelf API client."""

    def __init__(self, base, token):
        self.base = base
        self.token = token
        self.device_id = self._device_id()

    @staticmethod
    def _device_id():
        path = os.path.join(CACHE, "device-id")
        try:
            with open(path) as fh:
                return fh.read().strip()
        except FileNotFoundError:
            did = "omarchy-" + os.urandom(8).hex()
            os.makedirs(CACHE, exist_ok=True)
            with open(path, "w") as fh:
                fh.write(did)
            return did

    def _req(self, method, path, body=None, timeout=20):
        url = self.base + path
        data = json.dumps(body).encode() if body is not None else None
        req = urllib.request.Request(url, data=data, method=method)
        req.add_header("Authorization", "Bearer " + self.token)
        if data:
            req.add_header("Content-Type", "application/json")
        with OPENER.open(req, timeout=timeout) as r:
            raw = r.read()
        if not raw:
            return None
        try:
            return json.loads(raw)
        except ValueError:
            # Some endpoints answer 200 with a bare body; the status is what matters.
            return None

    def get(self, path, timeout=20):
        return self._req("GET", path, timeout=timeout)

    def post(self, path, body=None, timeout=20):
        return self._req("POST", path, body, timeout=timeout)

    def track_url(self, content_url):
        """The address of a track, with no credential in it.

        This goes into the EDL and to anything downstream. mpv authenticates
        with the bearer header the daemon sets over mpv's IPC socket, so the
        token stays in this process instead of riding in a query string
        through a file, a process list, or another program's memory.
        """
        return self.base + content_url

    def head_bytes(self, content_url, length, offset=0):
        """Read the front of a track, authenticated by header.

        Range is a request, not an instruction, so the read is capped too. A
        server that ignored it would otherwise hand back the whole book, and
        an audiobook file runs to hundreds of megabytes.
        """
        req = urllib.request.Request(self.base + content_url)
        req.add_header("Authorization", "Bearer " + self.token)
        req.add_header("Range", "bytes=%d-%d" % (offset, offset + length - 1))
        with OPENER.open(req, timeout=10) as r:
            return r.read(length)

    def open_session(self, item_id, episode_id=None):
        path = "/api/items/%s/play" % item_id
        if episode_id:
            path = "/api/items/%s/play/%s" % (item_id, episode_id)
        return self.post(path, {
            "deviceInfo": {
                "clientName": CLIENT_NAME,
                "clientVersion": CLIENT_VERSION,
                "deviceId": self.device_id,
            },
            "supportedMimeTypes": MIME_TYPES,
            "mediaPlayer": "mpv",
            "forceDirectPlay": True,
            "forceTranscode": False,
        })

    def sync(self, sid, current_time, time_listened, duration):
        return self.post("/api/session/%s/sync" % sid, {
            "currentTime": round(current_time, 3),
            "timeListened": round(time_listened, 3),
            "duration": round(duration, 3),
        }, timeout=12)

    def close_session(self, sid, current_time=None, time_listened=0.0, duration=None):
        body = None
        if current_time is not None:
            body = {
                "currentTime": round(current_time, 3),
                "timeListened": round(time_listened, 3),
                "duration": round(duration or 0, 3),
            }
        return self.post("/api/session/%s/close" % sid, body, timeout=12)

    def cover(self, item_id, timeout=20):
        """Download the cover once and return a local path, or None."""
        os.makedirs(COVERS, exist_ok=True)
        path = os.path.join(COVERS, "%s.jpg" % item_id)
        if os.path.exists(path) and os.path.getsize(path) > 0:
            return path
        try:
            req = urllib.request.Request(
                self.base + "/api/items/%s/cover?format=jpeg" % item_id)
            req.add_header("Authorization", "Bearer " + self.token)
            with OPENER.open(req, timeout=timeout) as r:
                data = r.read(MAX_COVER)
            if not data:
                return None
            tmp = path + ".tmp"
            with open(tmp, "wb") as fh:
                fh.write(data)
            os.replace(tmp, path)
            return path
        except Exception as e:
            log("cover fetch failed:", e)
            return None


class Mpv:
    """mpv JSON IPC client with a background event reader."""

    def __init__(self, path):
        self.path = path
        self.sock = None
        self.lock = threading.Lock()
        self.rid = 0
        self.pending = {}
        self.buf = b""
        self.on_event = None

    def connect(self, timeout=10.0):
        deadline = time.time() + timeout
        while time.time() < deadline:
            try:
                s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
                s.connect(self.path)
                self.sock = s
                threading.Thread(target=self._reader, daemon=True).start()
                return True
            except (FileNotFoundError, ConnectionRefusedError):
                time.sleep(0.05)
        return False

    def _reader(self):
        sock = self.sock
        while True:
            try:
                chunk = sock.recv(65536)
            except OSError:
                break
            if not chunk:
                break
            self.buf += chunk
            while b"\n" in self.buf:
                line, self.buf = self.buf.split(b"\n", 1)
                if not line.strip():
                    continue
                try:
                    msg = json.loads(line)
                except ValueError:
                    continue
                if "request_id" in msg:
                    ev = self.pending.get(msg["request_id"])
                    if ev:
                        ev[1] = msg
                        ev[0].set()
                elif self.on_event:
                    try:
                        self.on_event(msg)
                    except Exception as e:
                        log("event handler:", e)
        if self.on_event:
            try:
                self.on_event({"event": "ipc-closed"})
            except Exception:
                pass

    def command(self, *args, timeout=10.0):
        if not self.sock:
            return None
        with self.lock:
            self.rid += 1
            rid = self.rid
            ev = [threading.Event(), None]
            self.pending[rid] = ev
            payload = json.dumps({"command": list(args), "request_id": rid}) + "\n"
            try:
                self.sock.sendall(payload.encode())
            except OSError:
                self.pending.pop(rid, None)
                return None
        ok = ev[0].wait(timeout)
        self.pending.pop(rid, None)
        if not ok:
            return None
        msg = ev[1]
        if msg.get("error") != "success":
            return None
        return msg.get("data")

    def get(self, prop, default=None):
        v = self.command("get_property", prop)
        return default if v is None else v

    def set(self, prop, value):
        return self.command("set_property", prop, value)

    def observe(self, oid, prop):
        return self.command("observe_property", oid, prop)


class Daemon:
    def __init__(self):
        self.base, self.token = load_config()
        self.abs = Abs(self.base, self.token) if self.base else None
        self.mpv = None
        self.proc = None
        self.lock = threading.RLock()
        self.subscribers = []
        self.stop_flag = threading.Event()

        # current book
        self.session_id = None
        self.item_id = None
        self.title = ""
        self.author = ""
        self.cover_path = None
        self.duration = 0.0
        self.chapters = []
        self.position = 0.0
        self.speed = 1.0
        self.paused = True
        self.loading = False
        self.volume = self.load_volume()
        self.muted = False

        # sync bookkeeping
        self.last_sync = 0.0
        self.listened_accum = 0.0
        self.last_tick = None

        # sleep timer
        self.sleep_until = None

    # ---------- volume persistence ----------

    @staticmethod
    def load_volume():
        try:
            with open(os.path.join(STATE, "volume.json")) as fh:
                return max(0.0, min(130.0, float(json.load(fh).get("volume", 100))))
        except Exception:
            return 100.0

    def save_volume(self):
        try:
            os.makedirs(STATE, exist_ok=True)
            tmp = os.path.join(STATE, "volume.json.tmp")
            with open(tmp, "w") as fh:
                json.dump({"volume": round(self.volume, 1)}, fh)
            os.replace(tmp, os.path.join(STATE, "volume.json"))
        except Exception as e:
            log("volume save failed:", e)

    def apply_volume(self):
        if self.mpv:
            self.mpv.set("volume", round(self.volume, 1))
            self.mpv.set("mute", bool(self.muted))

    # ---------- state ----------

    def chapter_index(self):
        for i, c in enumerate(self.chapters):
            if c["start"] <= self.position < c["end"]:
                return i
        return len(self.chapters) - 1 if self.chapters else -1

    def state(self):
        idx = self.chapter_index()
        ch = self.chapters[idx] if 0 <= idx < len(self.chapters) else None
        remaining = None
        if self.sleep_until:
            remaining = max(0, int(self.sleep_until - time.time()))
        return {
            "configured": self.abs is not None,
            "serverUrl": self.base or "",
            "loaded": self.item_id is not None,
            "loading": self.loading,
            "playing": (not self.paused) and self.item_id is not None,
            "itemId": self.item_id,
            "title": self.title,
            "author": self.author,
            "cover": self.cover_path,
            "position": round(self.position, 2),
            "duration": round(self.duration, 2),
            "speed": self.speed,
            "volume": round(self.volume, 1),
            "muted": self.muted,
            "chapterIndex": idx,
            "chapterTitle": ch["title"] if ch else "",
            "chapterStart": ch["start"] if ch else 0,
            "chapterEnd": ch["end"] if ch else 0,
            "chapterCount": len(self.chapters),
            "sleepRemaining": remaining,
            "sessionId": self.session_id,
        }

    def push_state(self):
        payload = json.dumps({"type": "state", "state": self.state()}) + "\n"
        dead = []
        for conn in list(self.subscribers):
            try:
                conn.sendall(payload.encode())
            except OSError:
                dead.append(conn)
        for conn in dead:
            self.subscribers.remove(conn)

    # ---------- mpv ----------

    def ensure_mpv(self):
        if self.proc and self.proc.poll() is None and self.mpv and self.mpv.sock:
            return True
        try:
            os.unlink(MPV_SOCK)
        except FileNotFoundError:
            pass
        # Volume goes on the command line: observing the property makes mpv emit
        # its own default of 100 straight after registration, which would
        # clobber the remembered value before it could be applied.
        cmd = [
            "mpv", "--no-video", "--idle=yes", "--really-quiet",
            "--no-terminal", "--keep-open=no",
            "--audio-display=no",
            "--cache=yes", "--demuxer-max-bytes=64MiB",
            "--volume=%.1f" % self.volume,
            "--mute=%s" % ("yes" if self.muted else "no"),
            "--input-ipc-server=" + MPV_SOCK,
        ]
        self.proc = subprocess.Popen(cmd, stdout=subprocess.DEVNULL,
                                     stderr=subprocess.DEVNULL,
                                     start_new_session=True)
        self.mpv = Mpv(MPV_SOCK)
        if not self.mpv.connect():
            log("could not connect to mpv IPC")
            return False
        self.mpv.on_event = self.on_mpv_event
        self.apply_auth()
        for i, prop in enumerate(
                ["time-pos", "pause", "speed", "eof-reached", "volume", "mute"], start=1):
            self.mpv.observe(i, prop)
        return True

    def apply_auth(self):
        """Hand mpv the bearer header over its IPC socket.

        The EDL carries bare addresses, so this is what makes them play. It
        goes over the socket rather than on mpv's command line for the same
        reason the token reaches this daemon over a socket: a command line is
        readable by every process on the machine, and a running mpv would
        publish the credential to anyone who ran `ps`.
        """
        if not self.mpv:
            return
        self.mpv.set("http-header-fields",
                     ["Authorization: Bearer " + self.token] if self.token else [])

    def on_mpv_event(self, msg):
        ev = msg.get("event")
        if ev == "property-change":
            name, data = msg.get("name"), msg.get("data")
            with self.lock:
                if name == "time-pos" and isinstance(data, (int, float)):
                    self.position = float(data)
                elif name == "pause" and data is not None:
                    was = self.paused
                    self.paused = bool(data)
                    if was != self.paused:
                        self.tick_listen()
                        self.do_sync(force=True)
                        self.push_state()
                elif name == "speed" and data:
                    self.speed = float(data)
                    self.push_state()
                elif name == "volume" and data is not None:
                    self.volume = float(data)
                    self.push_state()
                elif name == "mute" and data is not None:
                    self.muted = bool(data)
                    self.push_state()
        elif ev == "ipc-closed":
            log("mpv IPC closed")

    # ---------- book loading ----------

    def build_edl(self, session):
        """Stitch every track into one virtual stream.

        mpv's position is then the book position, so nothing downstream needs
        offset math. Each part carries !delay_open so mpv opens a track only
        when playback reaches it: without it, a 94-part 34-hour book takes 18
        seconds to start against 0.1 seconds with it.

        The addresses are bare. mpv reaches them with the bearer header set
        over its IPC socket, so this file holds no credential.
        """
        lines = ["# mpv EDL v0"]
        sr = self.probe_samplerate(session["audioTracks"][0])
        for t in session["audioTracks"]:
            url = self.abs.track_url(t["contentUrl"])
            codec = t.get("codec") or "mp3"
            ch = t.get("channels") or 2
            if sr:
                lines.append("!delay_open,media_type=audio,codec=%s,samplerate=%d,channels=%d"
                             % (codec, sr, ch))
            lines.append("%%%d%%%s,0,%.6f" % (len(url), url, float(t["duration"])))
        return write_private(os.path.join(RUNDIR, "book.edl"),
                             "\n".join(lines) + "\n")

    def probe_samplerate(self, track):
        """The sample rate !delay_open needs, without leaking the token.

        The play session already carries it for every container but mp3. For
        those, the daemon reads the front of the file itself and hands ffprobe
        a local path: an address with the token in it would sit in argv, where
        every process on the machine can read it, and in the exception text
        the log would keep if the probe timed out.
        """
        rate = rate_from_timebase(track.get("timeBase"))
        if rate:
            return rate
        return self.probe_head(track)

    def probe_head(self, track, span=1 << 20):
        # A fresh name per probe: two plays arriving together would otherwise
        # truncate or unlink each other's input.
        fd, path = tempfile.mkstemp(prefix="probe.", suffix=".tmp", dir=RUNDIR)
        os.close(fd)
        try:
            data = self.abs.head_bytes(track["contentUrl"], span)
            if data[:3] == b"ID3" and len(data) >= 10:
                # An ID3 tag longer than the window, usually cover art, would
                # hide every audio frame from ffprobe. Read again past it.
                size = 0
                for byte in data[6:10]:
                    size = (size << 7) | (byte & 0x7F)
                # v2.4 may repeat the header as a footer after the tag.
                skip = 10 + size + (10 if data[5] & 0x10 else 0)
                if skip >= len(data):
                    data = self.abs.head_bytes(track["contentUrl"], span, skip)
            write_private(path, data)
            out = subprocess.run(
                ["ffprobe", "-v", "error", "-select_streams", "a:0",
                 "-show_entries", "stream=sample_rate", "-of", "csv=p=0", path],
                capture_output=True, text=True, timeout=25)
            # csv=p=0 leaves a trailing comma, so int() on the raw line throws.
            first = out.stdout.strip().splitlines()[0]
            return int(first.split(",")[0].strip())
        except Exception as e:
            log("samplerate probe failed, falling back to eager EDL:", e)
            return None
        finally:
            try:
                os.unlink(path)
            except OSError:
                pass

    def write_chapters(self, chapters):
        out = [";FFMETADATA1"]
        for c in chapters:
            out += ["[CHAPTER]", "TIMEBASE=1/1000",
                    "START=%d" % int(float(c["start"]) * 1000),
                    "END=%d" % int(float(c["end"]) * 1000),
                    "title=%s" % str(c.get("title", "")).replace("\n", " ")]
        path = os.path.join(RUNDIR, "book.ffmeta")
        with open(path, "w") as fh:
            fh.write("\n".join(out) + "\n")
        return path

    def play_item(self, item_id, episode_id=None):
        with self.lock:
            self.loading = True
            self.push_state()
        try:
            if self.session_id:
                self.close_current()
            session = self.abs.open_session(item_id, episode_id)
            meta = session.get("mediaMetadata") or {}
            with self.lock:
                self.session_id = session["id"]
                self.item_id = session.get("libraryItemId", item_id)
                self.title = session.get("displayTitle") or meta.get("title") or ""
                self.author = session.get("displayAuthor") or meta.get("authorName") or ""
                self.duration = float(session.get("duration") or 0)
                self.chapters = [
                    {"start": float(c["start"]), "end": float(c["end"]),
                     "title": str(c.get("title", ""))}
                    for c in (session.get("chapters") or [])
                ]
                if not self.chapters and self.duration:
                    self.chapters = [{"start": 0.0, "end": self.duration,
                                      "title": self.title}]
                start_at = float(session.get("currentTime") or 0)
                self.position = start_at
                self.listened_accum = 0.0
                self.last_tick = None
                self.last_sync = time.time()

            self.cover_path = self.abs.cover(self.item_id)
            edl = self.build_edl(session)
            chfile = self.write_chapters(self.chapters)

            if not self.ensure_mpv():
                raise RuntimeError("mpv unavailable")

            opts = {
                "start": "%.3f" % start_at,
                "chapters-file": chfile,
                "force-media-title": self.title,
            }
            if self.cover_path:
                opts["cover-art-files"] = self.cover_path
            res = self.mpv.command("loadfile", edl, "replace", 0, opts)
            if res is None:
                # Older mpv without the options argument: restart with CLI opts.
                log("loadfile with options failed; restarting mpv")
                self.restart_mpv_with(edl, opts)
            with self.lock:
                self.paused = False
                self.loading = False
            self.apply_volume()
            self.mpv.set("pause", False)
            self.push_state()
            log("playing:", self.title, "at %.1fs" % start_at)
            return True, None
        except Exception as e:
            with self.lock:
                self.loading = False
            log("play failed:", scrub(e, self.token))
            self.push_state()
            return False, scrub(e, self.token)

    def restart_mpv_with(self, edl, opts):
        """Restart for a build whose loadfile ignores the options argument.

        The options go on the command line but the book does not: mpv comes up
        idle so the header is in place before any stream opens.
        """
        try:
            if self.proc:
                self.proc.terminate()
        except Exception:
            pass
        try:
            os.unlink(MPV_SOCK)
        except FileNotFoundError:
            pass
        cmd = ["mpv", "--no-video", "--idle=yes", "--really-quiet", "--no-terminal",
               "--audio-display=no", "--cache=yes", "--demuxer-max-bytes=64MiB",
               "--volume=%.1f" % self.volume,
               "--mute=%s" % ("yes" if self.muted else "no"),
               "--input-ipc-server=" + MPV_SOCK]
        for k, v in opts.items():
            cmd.append("--%s=%s" % (k, v))
        self.proc = subprocess.Popen(cmd, stdout=subprocess.DEVNULL,
                                     stderr=subprocess.DEVNULL, start_new_session=True)
        self.mpv = Mpv(MPV_SOCK)
        if not self.mpv.connect():
            raise RuntimeError("mpv IPC unavailable after restart")
        self.mpv.on_event = self.on_mpv_event
        self.apply_auth()
        for i, prop in enumerate(
                ["time-pos", "pause", "speed", "eof-reached", "volume", "mute"], start=1):
            self.mpv.observe(i, prop)
        self.mpv.command("loadfile", edl, "replace")

    # ---------- progress sync ----------

    def tick_listen(self):
        now = time.time()
        if self.last_tick is not None and not self.paused:
            self.listened_accum += max(0.0, now - self.last_tick)
        self.last_tick = now

    def do_sync(self, force=False):
        if not self.session_id:
            return
        now = time.time()
        if not force and now - self.last_sync < SYNC_INTERVAL:
            return
        listened, self.listened_accum = self.listened_accum, 0.0
        self.last_sync = now
        pos, dur = self.position, self.duration
        try:
            self.abs.sync(self.session_id, pos, listened, dur)
        except Exception as e:
            # Put the time back so it is not lost on a transient failure.
            self.listened_accum += listened
            log("sync failed:", e)

    def close_current(self):
        if not self.session_id:
            return
        sid = self.session_id
        self.tick_listen()
        listened, self.listened_accum = self.listened_accum, 0.0
        try:
            self.abs.close_session(sid, self.position, listened, self.duration)
            log("closed session at %.1fs" % self.position)
        except Exception as e:
            log("close failed:", e)
        self.session_id = None

    def ticker(self):
        while not self.stop_flag.is_set():
            time.sleep(1.0)
            with self.lock:
                if self.item_id and not self.paused:
                    self.tick_listen()
                    self.do_sync()
                if self.sleep_until and time.time() >= self.sleep_until:
                    self.sleep_until = None
                    if self.mpv:
                        self.mpv.set("pause", True)
                    log("sleep timer expired")
                self.push_state()

    # ---------- control commands ----------

    LOCAL_COMMANDS = ("status", "subscribe", "setconfig", "signout", "quit")

    def handle(self, req, conn):
        cmd = req.get("cmd", "")
        a = req.get("args", {})

        if cmd == "status":
            return {"ok": True, "state": self.state()}

        if cmd == "subscribe":
            self.subscribers.append(conn)
            return {"ok": True, "state": self.state()}

        if cmd == "setconfig":
            return self.set_config(a.get("url", ""), a.get("token", ""))

        if cmd == "signout":
            return self.sign_out()

        # Everything past here talks to Audiobookshelf.
        if self.abs is None:
            return {"ok": False, "error": "not configured"}

        if cmd == "continue":
            d = self.abs.get("/api/me/items-in-progress")
            return {"ok": True, "items": self.briefs(d.get("libraryItems", []))}

        if cmd == "libraries":
            d = self.abs.get("/api/libraries")
            return {"ok": True, "libraries": [
                {"id": l["id"], "name": l["name"], "mediaType": l.get("mediaType")}
                for l in d.get("libraries", [])]}

        if cmd == "search":
            q = a.get("q", "")
            lib = a.get("library")
            if not lib:
                libs = self.abs.get("/api/libraries").get("libraries", [])
                books = [l for l in libs if l.get("mediaType") == "book"]
                lib = (books or libs)[0]["id"]
            d = self.abs.get("/api/libraries/%s/search?q=%s&limit=25"
                             % (lib, urllib.parse.quote(q)))
            items = [r["libraryItem"] for r in (d.get("book") or [])]
            return {"ok": True, "items": self.briefs(items)}

        if cmd == "recent":
            lib = a.get("library")
            if not lib:
                libs = self.abs.get("/api/libraries").get("libraries", [])
                books = [l for l in libs if l.get("mediaType") == "book"]
                lib = (books or libs)[0]["id"]
            d = self.abs.get("/api/libraries/%s/items?limit=%d&sort=addedAt&desc=1"
                             % (lib, int(a.get("limit", 40))))
            return {"ok": True, "items": self.briefs(d.get("results", []))}

        if cmd == "play":
            ok, err = self.play_item(a["itemId"], a.get("episodeId"))
            return {"ok": ok, "error": err, "state": self.state()}

        if not self.mpv or not self.item_id:
            # volume and mute are intentionally absent: they are meaningful
            # before a book is loaded and are remembered for the next one.
            if cmd in ("toggle", "pause", "resume", "seek", "seekto", "speed",
                       "chapter", "chapnext", "chapprev"):
                return {"ok": False, "error": "nothing loaded"}

        if cmd == "toggle":
            self.mpv.command("cycle", "pause")
            return {"ok": True}
        if cmd == "pause":
            self.mpv.set("pause", True)
            return {"ok": True}
        if cmd == "resume":
            self.mpv.set("pause", False)
            return {"ok": True}
        if cmd == "seek":
            self.mpv.command("seek", float(a.get("delta", 0)), "relative")
            return {"ok": True}
        if cmd == "seekto":
            self.mpv.command("seek", float(a.get("pos", 0)), "absolute")
            return {"ok": True}
        if cmd == "speed":
            v = max(0.25, min(4.0, float(a.get("value", 1.0))))
            self.mpv.set("speed", v)
            return {"ok": True, "speed": v}
        if cmd == "chapter":
            i = int(a.get("index", 0))
            if 0 <= i < len(self.chapters):
                self.mpv.command("seek", self.chapters[i]["start"] + 0.05, "absolute")
                return {"ok": True}
            return {"ok": False, "error": "no such chapter"}
        if cmd in ("chapnext", "chapprev"):
            i = self.chapter_index()
            if cmd == "chapprev" and self.position - self.chapters[i]["start"] > 3:
                target = i
            else:
                target = i + (1 if cmd == "chapnext" else -1)
            target = max(0, min(len(self.chapters) - 1, target))
            self.mpv.command("seek", self.chapters[target]["start"] + 0.05, "absolute")
            return {"ok": True}
        if cmd == "chapters":
            return {"ok": True, "chapters": self.chapters}
        if cmd == "volume":
            v = max(0.0, min(130.0, float(a.get("value", 100))))
            self.volume = v
            self.muted = False
            self.apply_volume()
            self.save_volume()
            return {"ok": True, "volume": v}
        if cmd == "volumedelta":
            v = max(0.0, min(130.0, self.volume + float(a.get("delta", 0))))
            self.volume = v
            if v > 0:
                self.muted = False
            self.apply_volume()
            self.save_volume()
            return {"ok": True, "volume": v}
        if cmd == "mute":
            self.muted = not self.muted if a.get("value") is None else bool(a.get("value"))
            self.apply_volume()
            return {"ok": True, "muted": self.muted}
        if cmd == "sleep":
            m = float(a.get("minutes", 0))
            self.sleep_until = (time.time() + m * 60) if m > 0 else None
            return {"ok": True, "sleepRemaining": int(m * 60) if m > 0 else None}
        if cmd == "stop":
            with self.lock:
                self.tick_listen()
                self.close_current()
                if self.mpv:
                    self.mpv.command("stop")
                self.item_id = None
                self.title = self.author = ""
                self.chapters = []
                self.position = self.duration = 0.0
                self.paused = True
            self.push_state()
            return {"ok": True}
        if cmd == "quit":
            threading.Thread(target=self.shutdown, daemon=True).start()
            return {"ok": True}

        return {"ok": False, "error": "unknown command: %s" % cmd}

    # ---------- setup ----------

    def set_config(self, url, token):
        """Validate a server address and token, then save them.

        The token arrives over the control socket rather than as an argument,
        so it never appears in anyone's process list.
        """
        url = normalize_url(url)
        token = (token or "").strip()
        if not url or not token:
            return {"ok": False, "error": "Enter both a server address and an API token."}
        # http.client puts the offending value in the exception it raises for
        # a header it cannot send, and this method answers with that text.
        # Catch a pasted line break here instead, where the token is not in
        # the message.
        if not token.isascii() or any(ord(c) < 0x20 or ord(c) == 0x7F for c in token):
            return {"ok": False, "error":
                    "That token has a line break or another character a request "
                    "cannot carry. Paste it again without the surrounding text."}

        probe = Abs(url, token)
        try:
            me = probe.get("/api/me", timeout=10)
        except urllib.error.HTTPError as e:
            if e.code in (401, 403):
                return {"ok": False, "error": "The server rejected that API token."}
            if e.code == 404:
                return {"ok": False, "error":
                        "No Audiobookshelf API at %s. If it is served under a path, "
                        "include it, for example https://host/audiobookshelf." % url}
            return {"ok": False, "error": "The server answered HTTP %d." % e.code}
        except Exception as e:
            return {"ok": False, "error": "Cannot reach %s (%s)." % (url, scrub(e, token))}

        if not isinstance(me, dict) or not me.get("id"):
            return {"ok": False, "error": "That address answered, but not like Audiobookshelf."}

        save_config(url, token)
        self.unload_book()
        with self.lock:
            self.base, self.token = url, token
            self.abs = probe
        self.apply_auth()
        log("configured for", url, "as", me.get("username") or "?")
        self.push_state()
        return {"ok": True, "user": me.get("username") or ""}

    def unload_book(self):
        """Close the session and take the current book off mpv.

        Signing out and changing servers both come through here, and the
        second is why it exists: mpv opens the rest of an EDL lazily, so a
        book left loaded across a credential change would send the new
        server's token to the host the old EDL points at. The file goes too,
        since it names every path in the library.
        """
        with self.lock:
            if self.abs is not None:
                self.tick_listen()
                self.close_current()
            if self.mpv:
                self.mpv.command("stop")
            self.item_id = None
            self.title = self.author = ""
            self.chapters = []
            self.position = self.duration = 0.0
            self.paused = True
        try:
            os.unlink(os.path.join(RUNDIR, "book.edl"))
        except OSError:
            pass

    def sign_out(self):
        """Forget the server. Closes the open session first so nothing is lost."""
        self.unload_book()
        with self.lock:
            self.base = self.token = None
            self.abs = None
        self.apply_auth()
        try:
            os.unlink(CONFIG)
        except FileNotFoundError:
            pass
        self.push_state()
        return {"ok": True}

    def brief(self, item, cover=None):
        media = item.get("media") or {}
        meta = media.get("metadata") or {}
        return {
            "id": item.get("id"),
            "title": meta.get("title") or "",
            "author": meta.get("authorName") or "",
            "duration": media.get("duration") or 0,
            "cover": cover or "",
        }

    def briefs(self, items):
        """Describe a list of books for the shell, artwork included.

        A cover address with the token in its query string would put the
        credential inside the Quickshell process and into whatever it caches
        or logs, so the daemon fetches the art itself and passes a path to the
        file instead. Already-cached covers come back immediately; a slow
        server costs the list its artwork, not its books.
        """
        items = [i for i in items if i.get("id")]
        # Held rather than read through self, so a sign-out arriving while
        # this runs costs the list its artwork instead of raising.
        client = self.abs
        if not items or client is None:
            return [self.brief(i) for i in items]
        covers = {}
        pool = concurrent.futures.ThreadPoolExecutor(max_workers=4)
        try:
            jobs = {i["id"]: pool.submit(client.cover, i["id"], 8) for i in items}
            deadline = time.time() + 12.0
            for item_id, job in jobs.items():
                try:
                    covers[item_id] = job.result(timeout=max(0.0, deadline - time.time()))
                except Exception:
                    covers[item_id] = None
        finally:
            pool.shutdown(wait=False, cancel_futures=True)
        return [self.brief(i, covers.get(i["id"])) for i in items]

    # ---------- server ----------

    def serve(self):
        os.makedirs(RUNDIR, exist_ok=True)
        try:
            os.unlink(CTRL_SOCK)
        except FileNotFoundError:
            pass
        srv = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        srv.bind(CTRL_SOCK)
        os.chmod(CTRL_SOCK, 0o600)
        srv.listen(16)
        threading.Thread(target=self.ticker, daemon=True).start()
        log("listening on", CTRL_SOCK)
        while not self.stop_flag.is_set():
            try:
                conn, _ = srv.accept()
            except OSError:
                break
            threading.Thread(target=self.client, args=(conn,), daemon=True).start()

    def client(self, conn):
        buf = b""
        try:
            while True:
                chunk = conn.recv(65536)
                if not chunk:
                    break
                buf += chunk
                while b"\n" in buf:
                    line, buf = buf.split(b"\n", 1)
                    if not line.strip():
                        continue
                    try:
                        req = json.loads(line)
                    except ValueError:
                        resp = {"ok": False, "error": "bad json"}
                    else:
                        try:
                            resp = self.handle(req, conn)
                        except Exception as e:
                            log("command error:", e)
                            resp = {"ok": False, "error": str(e)}
                    resp["type"] = "reply"
                    if "id" in req:
                        resp["id"] = req["id"]
                    conn.sendall((json.dumps(resp) + "\n").encode())
        except OSError:
            pass
        finally:
            if conn in self.subscribers:
                self.subscribers.remove(conn)
            try:
                conn.close()
            except OSError:
                pass

    def shutdown(self):
        log("shutting down")
        with self.lock:
            self.tick_listen()
            self.close_current()
        try:
            if self.proc:
                self.proc.terminate()
        except Exception:
            pass
        self.stop_flag.set()
        try:
            os.unlink(CTRL_SOCK)
        except FileNotFoundError:
            pass
        os._exit(0)


def main():
    os.makedirs(RUNDIR, exist_ok=True)
    if os.path.exists(CTRL_SOCK):
        probe = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        try:
            probe.connect(CTRL_SOCK)
            probe.close()
            log("daemon already running")
            sys.exit(0)
        except OSError:
            os.unlink(CTRL_SOCK)
    d = Daemon()
    import signal
    for sig in (signal.SIGTERM, signal.SIGINT):
        signal.signal(sig, lambda *_: d.shutdown())
    d.serve()


if __name__ == "__main__":
    main()
