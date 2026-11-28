#!/usr/bin/env python3
"""Barotrauma Jukebox Gateway - turns YouTube links into .ogg files for the
"YouTube Jukebox" Barotrauma mod. Requires yt-dlp, ffmpeg and ffprobe on PATH.
Endpoints: GET /health; POST /info (body: URL) -> metadata; POST /fetch (body:
URL) -> OGG conversion ("OK\t<id>\t<title>\t<dur>" / "ERR\t<msg>"); GET
/audio/<id>.ogg -> serves the file. Cache: ../cache."""
import os
import re
import subprocess
import threading
import time
from contextlib import contextmanager, nullcontext
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from tempfile import TemporaryDirectory
from urllib.parse import parse_qs, unquote, urlparse

HOST = os.environ.get("JUKEBOX_HOST", "127.0.0.1")
PORT = int(os.environ.get("JUKEBOX_PORT", "8077"))
CACHE_DIR = Path(os.environ.get("JUKEBOX_CACHE_DIR", Path(__file__).resolve().parent.parent / "cache"))
MAX_DURATION = int(os.environ.get("JUKEBOX_MAX_DURATION", "900"))  # seconds
DOWNLOAD_TIMEOUT = 420  # seconds per conversion
PLAYER_CLIENT = os.environ.get("JUKEBOX_PLAYER_CLIENT", "")  # optional; can be less stable
YT_RE = re.compile(r"^https?://(www\.|m\.|music\.)?(youtube\.com/(watch|shorts|embed)|youtu\.be/)", re.IGNORECASE)
PRESETS = {
    "stereo_2.1Mb": {"quality": "32K", "args": "-ac 2 -ar 22050"},
    "stereo_1.5Mb": {"quality": "24K", "args": "-ac 2 -ar 16000"},
    "stereo_1.2Mb": {"quality": "16K", "args": "-ac 2 -ar 8000"},
    "stereo_0.9Mb": {"quality": "12K", "args": "-ac 2 -ar 8000 -af dynaudnorm=f=200:p=0.9"},
}
PRESET = os.environ.get("JUKEBOX_PRESET", "stereo_0.9Mb")
if PRESET not in PRESETS:
    raise SystemExit(f"Unknown JUKEBOX_PRESET '{PRESET}'. Available: {', '.join(PRESETS)}")

_locks: dict[str, threading.Lock] = {}
_locks_guard = threading.Lock()

def _lock(vid: str) -> threading.Lock:
    with _locks_guard:
        return _locks.setdefault(vid, threading.Lock())

@contextmanager
def timed(label: str, vid: str = ""):
    start = time.monotonic()
    try:
        yield
    finally:
        tag = f"vid={vid} " if vid else ""
        print(f"[timing] {tag}{label}: {time.monotonic() - start:.2f}s")

def video_id(url: str) -> str | None:
    try:
        q = parse_qs(urlparse(url).query)
        if "v" in q and re.fullmatch(r"[\w-]{6,20}", q["v"][0]):
            return q["v"][0]
        return (re.search(r"(?:youtu\.be/|shorts/|embed/)([\w-]{6,20})", url) or [None, None])[1]
    except Exception:
        return None

def sanitize(s: str, limit: int = 120) -> str:
    return re.sub(r"[\t\r\n\x00]+", " ", s).strip()[:limit] or "Unknown"

def probe_duration(path: Path) -> str:
    try:
        out = subprocess.run(["ffprobe", "-v", "error", "-show_entries", "format=duration",
                              "-of", "default=nw=1:nk=1", str(path)],
                             capture_output=True, text=True, timeout=30)
        if out.returncode != 0: return "0"
        return str(int(float(out.stdout.strip())))
    except Exception:
        return "0"

def cached_track(vid: str) -> tuple[bool, str, str, str] | None:
    ogg, title_file = CACHE_DIR / f"{vid}.ogg", CACHE_DIR / f"{vid}.title"
    if not (ogg.exists() and title_file.exists()):
        return None
    with timed("cache hit", vid):
        duration = probe_duration(ogg)
        if int(duration) <= 0: return None
        title = sanitize(title_file.read_text(encoding="utf-8", errors="replace"))
        return True, "cached", title, duration

def parse_error(stderr: str, stdout: str = "") -> str:
    for line in reversed((stderr or stdout).strip().splitlines()):
        low = line.lower()
        if "duration" in low and "filter" in low:
            return f"track is longer than {MAX_DURATION} seconds"
        if "unavailable" in low or "private" in low or "age" in low or "ERROR" in line:
            return sanitize(line, 200)
    return f"video unavailable or too long (max {MAX_DURATION}s)"

def parse_title_duration(stdout: str) -> tuple[str, str]:
    """Parse the 'title\\tduration' line printed by --print."""
    for line in (stdout or "").strip().splitlines():
        parts = line.split("\t")
        if len(parts) >= 2 and (parts[1].isdigit() or parts[1] == "NA"):
            return sanitize(parts[0]), (parts[1] if parts[1].isdigit() else "")
    return "", ""

def process(vid: str, download: bool) -> tuple[bool, str, str, str]:
    if hit := cached_track(vid):
        return hit
    staging = TemporaryDirectory(dir=CACHE_DIR, prefix=f".{vid}-") if download else nullcontext(CACHE_DIR)
    with staging as directory:
        cmd = ["yt-dlp", "--no-playlist", "--no-warnings", "--match-filter", f"duration<={MAX_DURATION}"]
        if PLAYER_CLIENT:
            cmd += ["--extractor-args", f"youtube:player_client={PLAYER_CLIENT}"]
        if download:
            p = PRESETS[PRESET]
            cmd += ["--downloader", "native", "--concurrent-fragments", "8",
                    "-f", "worstaudio", "-x", "--audio-format", "vorbis",
                    "--audio-quality", p["quality"], "--postprocessor-args", p["args"],
                    "-o", str(Path(directory) / f"{vid}.%(ext)s")]
        cmd += ["--print", ("after_move:" if download else "") + "%(title)s\t%(duration)s",
                "--", f"https://www.youtube.com/watch?v={vid}"]
        with timed("yt-dlp fetch+transcode (uncached)" if download else "yt-dlp metadata lookup", vid):
            try:
                proc = subprocess.run(cmd, capture_output=True, text=True,
                                      timeout=DOWNLOAD_TIMEOUT if download else 60)
            except subprocess.TimeoutExpired:
                return False, "conversion timed out" if download else "metadata request timed out", "", ""
        if proc.returncode != 0:
            return False, parse_error(proc.stderr, proc.stdout), "", ""
        title, dur = parse_title_duration(proc.stdout)
        if not download:
            if title: return True, "info", title, dur or "0"
            return False, parse_error(proc.stderr, proc.stdout), "", ""

        audio = next((Path(directory) / f"{vid}.{ext}" for ext in ("ogg", "oga")
                      if (Path(directory) / f"{vid}.{ext}").is_file()), None)
        duration = probe_duration(audio) if audio else "0"
        if int(duration) <= 0:
            return False, "conversion produced no valid audio", "", ""
        title = title or "Unknown"
        title_file = Path(directory) / f"{vid}.title"
        title_file.write_text(title, encoding="utf-8")
        audio.replace(CACHE_DIR / f"{vid}.ogg")
        title_file.replace(CACHE_DIR / f"{vid}.title")
        return True, "done", title, duration

class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, fmt, *args):
        print("[gateway]", self.address_string(), fmt % args)

    def _send(self, code: int, body: bytes, ctype: str = "text/plain; charset=utf-8"):
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        if self.path == "/health":
            return self._send(200, b"OK")
        if m := re.fullmatch(r"/audio/([\w-]+)\.ogg", unquote(self.path)):
            f = CACHE_DIR / f"{m.group(1)}.ogg"
            if f.exists():
                with timed(f"serve /audio ({f.stat().st_size} bytes)", m.group(1)):
                    self._send(200, f.read_bytes(), "audio/ogg")
                return
        self._send(404, b"not found")

    def do_POST(self):
        if self.path not in ("/fetch", "/info"):
            return self._send(404, b"not found")
        length = min(int(self.headers.get("Content-Length", "0")), 2048)
        url = self.rfile.read(length).decode("utf-8", "replace").strip()
        if not YT_RE.match(url):
            return self._send(400, b"ERR\tonly YouTube links are supported")
        if not (vid := video_id(url)):
            return self._send(400, b"ERR\tcould not parse video id")
        with timed(f"{self.path} request total", vid):
            if self.path == "/info":
                ok, msg, title, dur = process(vid, False)
            else:
                with _lock(vid):
                    ok, msg, title, dur = process(vid, True)
        if ok:
            self._send(200, f"OK\t{vid}\t{title}\t{dur}".encode("utf-8", "replace"))
        else:
            self._send(500, f"ERR\t{msg}".encode("utf-8", "replace"))

def main():
    CACHE_DIR.mkdir(exist_ok=True)
    print(f"Barotrauma Jukebox gateway listening on {HOST}:{PORT}")
    print(f"Cache: {CACHE_DIR} | max duration: {MAX_DURATION}s | preset: {PRESET} -> {PRESETS[PRESET]}")
    print(f"Downloader: native (8 concurrent fragments) | player_client: {PLAYER_CLIENT or 'default'}")
    try:
        ThreadingHTTPServer((HOST, PORT), Handler).serve_forever()
    except KeyboardInterrupt:
        print("\nShutting down.")

if __name__ == "__main__":
    main()
