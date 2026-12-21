#!/usr/bin/env python3
"""
mpv-tui — Interfaccia semigrafica per mpv
Comunica con mpv tramite socket IPC Unix.

Uso:
  mpv-tui <file/cartella/URL...> [opzioni mpv]
  mpv-tui --attach              (si collega a un mpv già in esecuzione)

Requisiti: Python 3.7+, mpv installato
"""

import curses
import json
import os
import signal
import socket
import subprocess
import sys
import time
from pathlib import Path

SOCKET_PATH = "/tmp/mpv-tui.sock"
REFRESH_INTERVAL = 0.4   # secondi tra un aggiornamento di stato e l'altro
SEEK_STEP = 5            # secondi per il seek con ←/→
SEEK_BIG = 30            # secondi per il seek con Shift+←/→


# ──────────────────────────────────────────────────────────────────────────────
# IPC helpers
# ──────────────────────────────────────────────────────────────────────────────

def _ipc_call(sock_path: str, command: list, timeout: float = 1.5):
    """Invia un comando JSON a mpv e restituisce la risposta 'data'."""
    try:
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as s:
            s.settimeout(timeout)
            s.connect(sock_path)
            msg = json.dumps({"command": command}) + "\n"
            s.sendall(msg.encode())
            buf = b""
            while True:
                chunk = s.recv(8192)
                if not chunk:
                    break
                buf += chunk
                if b"\n" in buf:
                    break
        for line in buf.split(b"\n"):
            line = line.strip()
            if not line:
                continue
            try:
                resp = json.loads(line)
                if resp.get("error") == "success" or "data" in resp:
                    return resp.get("data")
            except json.JSONDecodeError:
                pass
    except Exception:
        pass
    return None


def get_prop(path, prop):
    return _ipc_call(path, ["get_property", prop])

def set_prop(path, prop, val):
    return _ipc_call(path, ["set_property", prop, val])

def run_cmd(path, *args):
    return _ipc_call(path, list(args))


def wait_for_socket(sock_path: str, timeout: float = 12.0) -> bool:
    deadline = time.time() + timeout
    while time.time() < deadline:
        if os.path.exists(sock_path):
            try:
                with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as s:
                    s.settimeout(0.5)
                    s.connect(sock_path)
                    return True
            except OSError:
                pass
        time.sleep(0.1)
    return False


# ──────────────────────────────────────────────────────────────────────────────
# Formattazione
# ──────────────────────────────────────────────────────────────────────────────

def fmt_time(seconds) -> str:
    if seconds is None or seconds < 0:
        return "--:--"
    s = int(seconds)
    m, s = divmod(s, 60)
    h, m = divmod(m, 60)
    return f"{h}:{m:02d}:{s:02d}" if h else f"{m:02d}:{s:02d}"


def track_name(item: dict) -> str:
    """Ricava un nome leggibile da una voce della playlist mpv."""
    filename = item.get("filename", "")
    title = item.get("title", "")
    if title:
        return title
    p = Path(filename)
    return p.stem if p.stem else filename


# ──────────────────────────────────────────────────────────────────────────────
# TUI principale
# ──────────────────────────────────────────────────────────────────────────────

class Colors:
    HEADER   = 1   # giallo bold
    CURRENT  = 2   # verde
    SEL      = 3   # selezione cursore (inv. bianco/blu)
    SEL_CUR  = 4   # selezione + riproduzione corrente
    PROGRESS = 5   # ciano
    STATUSBAR= 6   # barra in basso
    DIM      = 7   # grigio/dim
    TITLE    = 8   # bianco bold

def init_colors():
    curses.start_color()
    curses.use_default_colors()
    curses.init_pair(Colors.HEADER,    curses.COLOR_YELLOW,  -1)
    curses.init_pair(Colors.CURRENT,   curses.COLOR_GREEN,   -1)
    curses.init_pair(Colors.SEL,       curses.COLOR_BLACK,   curses.COLOR_WHITE)
    curses.init_pair(Colors.SEL_CUR,   curses.COLOR_BLACK,   curses.COLOR_GREEN)
    curses.init_pair(Colors.PROGRESS,  curses.COLOR_CYAN,    -1)
    curses.init_pair(Colors.STATUSBAR, curses.COLOR_BLACK,   curses.COLOR_CYAN)
    curses.init_pair(Colors.DIM,       curses.COLOR_WHITE,   -1)
    curses.init_pair(Colors.TITLE,     curses.COLOR_WHITE,   -1)


class MPVTui:
    def __init__(self, stdscr, sock_path: str):
        self.stdscr   = stdscr
        self.sock     = sock_path
        self.cursor   = 0          # voce selezionata in lista
        self.scroll   = 0          # prima riga visibile
        self.running  = True
        self._state   = {}
        self._ts      = 0.0

        curses.curs_set(0)
        self.stdscr.keypad(True)
        self.stdscr.nodelay(True)
        init_colors()

    # ── stato ─────────────────────────────────────────────────────────────────

    def refresh_state(self):
        s = self.sock
        self._state = {
            "playlist": get_prop(s, "playlist") or [],
            "pos":      get_prop(s, "playlist-current-pos"),
            "paused":   get_prop(s, "pause") or False,
            "time":     get_prop(s, "time-pos"),
            "duration": get_prop(s, "duration"),
            "volume":   get_prop(s, "volume") or 100,
            "mute":     get_prop(s, "mute") or False,
            "title":    get_prop(s, "media-title") or "",
            "loop":     get_prop(s, "loop-playlist") or "no",
            "shuffle":  get_prop(s, "shuffle") or False,
        }
        self._ts = time.time()

    def state(self, key, default=None):
        return self._state.get(key, default)

    # ── rendering ─────────────────────────────────────────────────────────────

    def _safe_addstr(self, y, x, text, attr=curses.A_NORMAL):
        h, w = self.stdscr.getmaxyx()
        if y < 0 or y >= h:
            return
        avail = w - x
        if avail <= 0:
            return
        try:
            self.stdscr.addstr(y, x, text[:avail], attr)
        except curses.error:
            pass

    def _hline(self, y, char="─"):
        h, w = self.stdscr.getmaxyx()
        if 0 <= y < h:
            try:
                self.stdscr.addstr(y, 0, char * (w - 1), curses.color_pair(Colors.DIM))
            except curses.error:
                pass

    def _progress_bar(self, y, x, width, pos, dur):
        if dur and dur > 0 and pos is not None:
            filled = int(min(1.0, pos / dur) * width)
        else:
            filled = 0
        bar = "█" * filled + "░" * (width - filled)
        self._safe_addstr(y, x, bar, curses.color_pair(Colors.PROGRESS))

    def draw(self):
        self.stdscr.erase()
        h, w = self.stdscr.getmaxyx()

        playlist = self.state("playlist", [])
        cur_pos  = self.state("pos")
        paused   = self.state("paused", False)
        time_pos = self.state("time")
        duration = self.state("duration")
        volume   = self.state("volume", 100)
        mute     = self.state("mute", False)
        title    = self.state("title", "")
        loop     = self.state("loop", "no")
        shuffle  = self.state("shuffle", False)

        row = 0

        # ── riga 0: titolo app ──────────────────────────────────────────────
        app_title = " ♪ mpv-tui"
        flags = []
        if loop not in ("no", False, None):  flags.append("🔁")
        if shuffle:                           flags.append("🔀")
        if mute:                              flags.append("🔇")
        app_title += (" " + " ".join(flags)) if flags else ""
        self._safe_addstr(row, 0,
            app_title.ljust(w - 1),
            curses.color_pair(Colors.HEADER) | curses.A_BOLD)
        row += 1

        # ── riga 1: ora in riproduzione ─────────────────────────────────────
        icon = "⏸" if paused else "▶"
        disp_title = title if title else "(nessun file)"
        now_line = f" {icon}  {disp_title}"
        self._safe_addstr(row, 0,
            now_line.ljust(w - 1),
            curses.color_pair(Colors.CURRENT) | curses.A_BOLD)
        row += 1

        # ── riga 2: barra progresso ─────────────────────────────────────────
        vol_str  = f"🔈{int(volume):3d}%"
        time_str = f" {fmt_time(time_pos)} / {fmt_time(duration)}  {vol_str} "
        bar_width = max(4, w - len(time_str) - 2)
        self._safe_addstr(row, 0, time_str, curses.color_pair(Colors.PROGRESS))
        self._progress_bar(row, len(time_str), bar_width, time_pos, duration)
        row += 1

        # ── separatore ──────────────────────────────────────────────────────
        self._hline(row)
        row += 1

        # ── intestazione playlist ───────────────────────────────────────────
        pl_hdr = f" PLAYLIST  {len(playlist)} tracce"
        if cur_pos is not None:
            pl_hdr += f"  (corrente: {cur_pos + 1})"
        self._safe_addstr(row, 0,
            pl_hdr.ljust(w - 1),
            curses.color_pair(Colors.HEADER) | curses.A_BOLD)
        row += 1

        # ── area lista ──────────────────────────────────────────────────────
        LIST_TOP    = row
        LIST_BOTTOM = h - 3   # spazio per barra controlli
        list_height = max(1, LIST_BOTTOM - LIST_TOP)

        # clamp cursore
        if playlist:
            self.cursor = max(0, min(self.cursor, len(playlist) - 1))
        else:
            self.cursor = 0

        # scroll automatico
        if self.cursor < self.scroll:
            self.scroll = self.cursor
        elif self.cursor >= self.scroll + list_height:
            self.scroll = self.cursor - list_height + 1

        # numeri di colonna
        num_w = len(str(len(playlist))) + 1

        for i in range(list_height):
            idx = self.scroll + i
            if idx >= len(playlist):
                break
            item   = playlist[idx]
            name   = track_name(item)
            is_cur = (idx == cur_pos)
            is_sel = (idx == self.cursor)

            prefix = "▶ " if is_cur else "  "
            num    = f"{idx + 1:{num_w}d}."
            line   = f" {prefix}{num} {name}"

            if is_sel and is_cur:
                attr = curses.color_pair(Colors.SEL_CUR) | curses.A_BOLD
            elif is_sel:
                attr = curses.color_pair(Colors.SEL)
            elif is_cur:
                attr = curses.color_pair(Colors.CURRENT) | curses.A_BOLD
            else:
                attr = curses.A_NORMAL

            self._safe_addstr(LIST_TOP + i, 0, line.ljust(w - 1), attr)

        # indicatore scroll
        if len(playlist) > list_height and list_height > 0:
            pct = int(self.scroll / max(1, len(playlist) - list_height) * 100)
            self._safe_addstr(LIST_BOTTOM - 1, w - 8,
                f"[{pct:3d}%]", curses.color_pair(Colors.DIM))

        # ── separatore controlli ────────────────────────────────────────────
        self._hline(h - 3)

        # ── barra controlli ─────────────────────────────────────────────────
        keys = [
            ("↑↓",    "naviga"),
            ("Enter", "riproduci"),
            ("Spc",   "pausa"),
            ("←→",    "±5s"),
            ("S←→",   "±30s"),
            ("[/]",   "vol"),
            ("n/p",   "traccia"),
            ("l",     "loop"),
            ("s",     "shuffle"),
            ("q",     "esci"),
        ]
        ctrl = "  ".join(f"[{k}]{v}" for k, v in keys)
        self._safe_addstr(h - 2, 0,
            (" " + ctrl).ljust(w - 1),
            curses.color_pair(Colors.STATUSBAR))

        self.stdscr.refresh()

    # ── input ──────────────────────────────────────────────────────────────────

    def handle_key(self, key):
        playlist = self.state("playlist", [])
        pl_len   = len(playlist)

        if key in (ord('q'), ord('Q'), 27):
            self.running = False
            run_cmd(self.sock, "quit")

        # navigazione lista
        elif key == curses.KEY_UP:
            self.cursor = max(0, self.cursor - 1)
        elif key == curses.KEY_DOWN:
            self.cursor = min(pl_len - 1, self.cursor + 1)
        elif key == curses.KEY_PPAGE:
            self.cursor = max(0, self.cursor - 10)
        elif key == curses.KEY_NPAGE:
            self.cursor = min(pl_len - 1, self.cursor + 10)
        elif key == curses.KEY_HOME:
            self.cursor = 0
        elif key == curses.KEY_END:
            self.cursor = max(0, pl_len - 1)

        # riproduzione
        elif key in (ord('\n'), curses.KEY_ENTER, 10, 13):
            set_prop(self.sock, "playlist-pos", self.cursor)
            set_prop(self.sock, "pause", False)
            self.refresh_state()

        elif key == ord(' '):
            set_prop(self.sock, "pause", not self.state("paused", False))
            self.refresh_state()

        # seek
        elif key == curses.KEY_RIGHT:
            run_cmd(self.sock, "seek",  SEEK_STEP, "relative")
        elif key == curses.KEY_LEFT:
            run_cmd(self.sock, "seek", -SEEK_STEP, "relative")
        elif key == ord('L'):  # Shift+Right simulato con 'L' oppure KEY_SR
            run_cmd(self.sock, "seek",  SEEK_BIG, "relative")
        elif key == ord('H'):
            run_cmd(self.sock, "seek", -SEEK_BIG, "relative")
        elif key == curses.KEY_SR:   # Shift+↑ → +30s
            run_cmd(self.sock, "seek",  SEEK_BIG, "relative")
        elif key == curses.KEY_SF:   # Shift+↓ → -30s
            run_cmd(self.sock, "seek", -SEEK_BIG, "relative")

        # tracce
        elif key in (ord('n'), ord('>')):
            run_cmd(self.sock, "playlist-next")
            self.refresh_state()
        elif key in (ord('p'), ord('<')):
            run_cmd(self.sock, "playlist-prev")
            self.refresh_state()

        # volume
        elif key == ord(']'):
            vol = self.state("volume", 100)
            set_prop(self.sock, "volume", min(150, vol + 5))
        elif key == ord('['):
            vol = self.state("volume", 100)
            set_prop(self.sock, "volume", max(0, vol - 5))
        elif key in (ord('m'), ord('M')):
            run_cmd(self.sock, "cycle", "mute")

        # loop / shuffle
        elif key in (ord('l'), ord('L')):
            cur = self.state("loop", "no")
            next_loop = "inf" if cur in ("no", False, None) else "no"
            set_prop(self.sock, "loop-playlist", next_loop)
            self.refresh_state()
        elif key in (ord('s'), ord('S')):
            run_cmd(self.sock, "playlist-shuffle")
            self.refresh_state()

    # ── loop principale ────────────────────────────────────────────────────────

    def run(self):
        self.refresh_state()

        while self.running:
            now = time.time()
            if now - self._ts >= REFRESH_INTERVAL:
                self.refresh_state()

            self.draw()

            key = self.stdscr.getch()
            if key != curses.ERR:
                self.handle_key(key)
                # aggiornamento immediato dopo un'azione
                if now - self._ts > 0.05:
                    self.refresh_state()

            time.sleep(0.05)


# ──────────────────────────────────────────────────────────────────────────────
# Entry point
# ──────────────────────────────────────────────────────────────────────────────

def usage():
    print(__doc__)
    sys.exit(0)


def launch_mpv(args: list) -> subprocess.Popen:
    """Avvia mpv con IPC socket e senza terminale."""
    cmd = ["mpv", f"--input-ipc-server={SOCKET_PATH}", "--no-terminal"] + args
    return subprocess.Popen(cmd, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def main():
    args = sys.argv[1:]

    if not args or args[0] in ("-h", "--help"):
        usage()

    attach_mode = "--attach" in args
    if attach_mode:
        args = [a for a in args if a != "--attach"]

    proc = None

    if not attach_mode:
        # pulizia socket precedente
        if os.path.exists(SOCKET_PATH):
            try:
                os.remove(SOCKET_PATH)
            except OSError:
                pass

        try:
            proc = launch_mpv(args)
        except FileNotFoundError:
            sys.exit("Errore: mpv non trovato. Installalo con: sudo apt install mpv  oppure: brew install mpv")

        print("Avvio mpv, attendere…", end="\r", flush=True)
        if not wait_for_socket(SOCKET_PATH, timeout=15):
            proc.terminate()
            sys.exit("Errore: mpv non ha creato il socket IPC in tempo.")
        print(" " * 40, end="\r")
    else:
        if not os.path.exists(SOCKET_PATH):
            sys.exit(f"Errore: socket {SOCKET_PATH} non trovato.\n"
                     "Avvia mpv con:  mpv --input-ipc-server={SOCKET_PATH} <file>")

    def cleanup(signum=None, frame=None):
        if proc and proc.poll() is None:
            proc.terminate()
        if os.path.exists(SOCKET_PATH) and not attach_mode:
            try:
                os.remove(SOCKET_PATH)
            except OSError:
                pass

    signal.signal(signal.SIGTERM, cleanup)
    signal.signal(signal.SIGINT,  cleanup)

    try:
        def _run(stdscr):
            tui = MPVTui(stdscr, SOCKET_PATH)
            tui.run()

        curses.wrapper(_run)
    except KeyboardInterrupt:
        pass
    finally:
        cleanup()


if __name__ == "__main__":
    main()
