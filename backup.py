#!/usr/bin/env python3
# -*- coding: utf-8 -*-

"""
backup.py – Backup incrementale con hard-link (rsync)
Uso: python3 backup.py [ORIGINE DESTINAZIONE] [totale]
Senza percorsi, lo script li chiede all'avvio.

Requisiti: Python >= 3.8, rsync installato, Linux/macOS
"""

import os
import fcntl
import re
import sys
import time
import atexit
import select
import shutil
import signal
import termios
import tty
import threading
import subprocess
from pathlib import Path
from datetime import datetime
from typing import Optional


# ─────────────────────────────────────────────
# COLORI  (disattivati automaticamente se non è un terminale)
# ─────────────────────────────────────────────
if sys.stdout.isatty():
    BOLD   = '\033[1m';     RESET  = '\033[0m'
    RED    = '\033[1;31m';  GREEN  = '\033[1;32m'
    YELLOW = '\033[1;33m';  CYAN   = '\033[1;36m'
    BLUE   = '\033[1;34m';  DIM    = '\033[2m'
else:
    BOLD = RESET = RED = GREEN = YELLOW = CYAN = BLUE = DIM = ''


# ─────────────────────────────────────────────
# CONFIGURAZIONE  (modifica qui)
# ─────────────────────────────────────────────
GIORNI_RETENTION = 30           # 0 = disabilita pulizia
EXCLUDES = [                    # Pattern rsync da escludere
    '--exclude=.cache/',
    '--exclude=.Trash/',
    '--exclude=*.tmp',
    '--exclude=*.swp',
    '--exclude=node_modules/',
    '--exclude=__pycache__/',
    # Cartelle temporanee e cache – causa comune dell'exit code 24
    # (file che svaniscono durante il backup)
    '--exclude=tmp/',
    '--exclude=temp/',
    '--exclude=/tmp/',
    '--exclude=.local/share/',
    '--exclude=snap/*/common/.cache/',
    '--exclude=.mozilla/firefox/',
    '--exclude=.config/google-chrome/*/Cache/',
    '--exclude=.config/chromium/*/Cache/',
]


# ─────────────────────────────────────────────
# VARIABILI RUNTIME  (non toccare)
# ─────────────────────────────────────────────
LOCK_FILE    = Path(f'/tmp/backup_{os.getuid()}.lock')
DATA         = datetime.now().strftime('%Y-%m-%d_%H-%M')
DIR_DATI: Optional[Path]   = None   # impostati in main() con i percorsi scelti
DIR_BACKUP: Optional[Path] = None
DIR_DEST: Optional[Path]   = None
LOG_FILE: Optional[Path]   = None
INIZIO       = time.time()

_interactive   = sys.stdin.isatty() and sys.stdout.isatty()
_original_tty  = None          # impostazioni terminale originali (salvate una volta)
_bar_on_screen = False          # traccia se c'è qualcosa da mandare a capo
_rsync_proc: Optional[subprocess.Popen] = None   # processo rsync in background
_lock_fd = None               # tenuto aperto per tutta l'esecuzione


# ═══════════════════════════════════════════════
# FUNZIONI DI OUTPUT
# ═══════════════════════════════════════════════

def banner() -> None:
    print(f'\n{BOLD}{BLUE}╔══════════════════════════════════════════╗{RESET}')
    print(f'{BOLD}{BLUE}║      🗄  BACKUP INCREMENTALE  rsync       ║{RESET}')
    print(f'{BOLD}{BLUE}╚══════════════════════════════════════════╝{RESET}\n')

def info(msg: str)    -> None: print(f'  {CYAN}ℹ{RESET}  {msg}')
def ok(msg: str)      -> None: print(f'  {GREEN}✔{RESET}  {msg}')
def warn(msg: str)    -> None: print(f'  {YELLOW}⚠{RESET}  {msg}')
def fail(msg: str)    -> None: print(f'  {RED}✘{RESET}  {msg}')
def step(msg: str)    -> None: print(f'\n{BOLD}{BLUE}▸ {msg}{RESET}')
def divider()         -> None: print(f'{DIM}  ──────────────────────────────────────{RESET}')

def log(level: str, msg: str) -> None:
    if LOG_FILE is None:
        return
    ts = datetime.now().strftime('%Y-%m-%d %H:%M:%S')
    try:
        with open(LOG_FILE, 'a') as f:
            f.write(f'{ts} [{level}] {msg}\n')
    except OSError:
        pass


# ═══════════════════════════════════════════════
# BARRA DI AVANZAMENTO E SPINNER
# ═══════════════════════════════════════════════

_SPINNER_FRAMES = ['⠋', '⠙', '⠹', '⠸', '⠼', '⠴', '⠦', '⠧', '⠇', '⠏']


def draw_bar(pct: int, speed: str = '', eta: str = '') -> None:
    """Disegna la barra di avanzamento con colore graduale e info rsync."""
    global _bar_on_screen
    BAR_WIDTH = 42
    filled = int(pct * BAR_WIDTH / 100)
    bar    = '█' * filled + '░' * (BAR_WIDTH - filled)
    color  = RED if pct < 33 else (YELLOW if pct < 66 else GREEN)
    extra  = ''
    if speed: extra += f'  {DIM}{speed}{RESET}'
    if eta:   extra += f'  {DIM}ETA {eta}{RESET}'
    print(f'\r\033[K  {color}[{bar}]{RESET} {BOLD}{pct:3d}%{RESET}{extra}',
          end='', flush=True)
    _bar_on_screen = True


def draw_spinner(idx: int, msg: str = 'Analisi in corso...') -> None:
    """Mostra uno spinner braille durante la fase di scansione iniziale."""
    global _bar_on_screen
    frame = _SPINNER_FRAMES[idx % len(_SPINNER_FRAMES)]
    print(f'\r\033[K  {CYAN}{frame}{RESET}  {DIM}{msg}{RESET}',
          end='', flush=True)
    _bar_on_screen = True


def bar_newline() -> None:
    """Aggiunge \n solo se c'è davvero qualcosa sul terminale."""
    global _bar_on_screen
    if _bar_on_screen:
        print()
        _bar_on_screen = False


# ═══════════════════════════════════════════════
# GESTIONE TERMINALE (modalità raw per tasto Q)
# ═══════════════════════════════════════════════

def setup_tty() -> None:
    """Imposta il terminale in modalità raw per rilevare [Q] senza Invio.
    Salva le impostazioni originali solo la prima volta."""
    global _original_tty
    if not _interactive:
        return
    try:
        fd = sys.stdin.fileno()
        if _original_tty is None:
            _original_tty = termios.tcgetattr(fd)
        tty.setraw(fd)
    except (termios.error, OSError, AttributeError):
        pass


def restore_tty() -> None:
    """Ripristina le impostazioni originali del terminale."""
    if _original_tty is not None:
        try:
            fd = sys.stdin.fileno()
            termios.tcsetattr(fd, termios.TCSADRAIN, _original_tty)
        except (termios.error, OSError, AttributeError):
            pass


def check_key(timeout: float = 0.3) -> str:
    """Attende fino a `timeout` secondi; restituisce il tasto premuto o ''.
    In modalità non-interattiva funge semplicemente da sleep."""
    if not _interactive:
        time.sleep(timeout)
        return ''
    try:
        ready, _, _ = select.select([sys.stdin], [], [], timeout)
        if ready:
            return sys.stdin.read(1)
    except (OSError, ValueError):
        time.sleep(timeout)
    return ''


# ═══════════════════════════════════════════════
# CLEANUP / SEGNALI
# ═══════════════════════════════════════════════

def _atexit_cleanup() -> None:
    """Pulizia garantita all'uscita (terminale, processo rsync)."""
    restore_tty()
    bar_newline()
    if _rsync_proc and _rsync_proc.poll() is None:
        _rsync_proc.terminate()
        try:
            _rsync_proc.wait(timeout=5)
        except subprocess.TimeoutExpired:
            _rsync_proc.kill()

atexit.register(_atexit_cleanup)


def _signal_handler(sig: int, frame) -> None:
    """Gestisce SIGINT/SIGTERM in modo pulito."""
    bar_newline()
    fail('Segnale di interruzione ricevuto.')
    log('WARN', f'Segnale {sig} ricevuto.')
    sys.exit(130)

signal.signal(signal.SIGINT,  _signal_handler)
signal.signal(signal.SIGTERM, _signal_handler)


# ═══════════════════════════════════════════════
# THREAD LETTORE OUTPUT RSYNC
# ═══════════════════════════════════════════════

# Regex per la riga di progresso rsync --info=progress2
# Esempio: "    1.23G  67%   98.76MB/s    0:00:12 (xfr#1234, to-chk=567/8901)"
_PCT_RE = re.compile(
    r'(\d+)%'                         # percentuale
    r'\s+(\d[\d.,]*\s*[kKMGT]?B/s)'  # velocità  (es. 12.34MB/s)
    r'\s+(\d+:\d+:\d+)'               # ETA       (es. 0:01:23)
)


class RsyncState:
    """Stato di avanzamento condiviso tra thread lettore e thread principale."""

    def __init__(self) -> None:
        self._lock  = threading.Lock()
        self.pct    = -1   # -1 = fase scansione (nessuna % ancora disponibile)
        self.speed  = ''
        self.eta    = ''

    def update(self, pct: int, speed: str, eta: str) -> None:
        with self._lock:
            self.pct   = pct
            self.speed = speed
            self.eta   = eta

    def snapshot(self) -> tuple:
        with self._lock:
            return self.pct, self.speed, self.eta


def rsync_reader(proc: subprocess.Popen,
                 state: RsyncState,
                 log_path: Path) -> None:
    """Legge stdout di rsync riga per riga, aggiorna lo stato e scrive nel log."""
    try:
        for raw_line in proc.stdout:                  # type: ignore[union-attr]
            line = raw_line.rstrip('\r\n')
            try:
                with open(log_path, 'a') as lf:
                    lf.write(line + '\n')
            except OSError:
                pass
            m = _PCT_RE.search(line)
            if m:
                state.update(int(m.group(1)), m.group(2), m.group(3))
    except ValueError:
        pass  # stream chiuso anticipatamente


# ═══════════════════════════════════════════════
# SCELTA DELLE CARTELLE
# ═══════════════════════════════════════════════

def _percorso(testo: str) -> Path:
    """Percorso assoluto, con ~ espansa e senza eventuali virgolette."""
    testo = testo.strip().strip('\'"')
    if not testo:
        fail('Percorso vuoto. Uscita.')
        sys.exit(1)
    return Path(os.path.abspath(os.path.expanduser(testo)))


def scegli_cartelle(args: list) -> tuple:
    """Legge origine e destinazione dagli argomenti, oppure le chiede."""
    if len(args) == 2:
        origine, destinazione = args
    elif not args and _interactive:
        step('Scelta delle cartelle')
        origine      = input('  Cartella da salvare     : ')
        destinazione = input('  Cartella di destinazione: ')
    else:
        fail('Uso: backup.py [ORIGINE DESTINAZIONE] [totale]')
        sys.exit(1)
    return _percorso(origine), _percorso(destinazione)


# ═══════════════════════════════════════════════
# MAIN
# ═══════════════════════════════════════════════

def main() -> None:
    global _rsync_proc, INIZIO
    global DIR_DATI, DIR_BACKUP, DIR_DEST, LOG_FILE

    args   = sys.argv[1:]
    totale = bool(args) and args[-1].lower() == 'totale'
    if totale:
        args = args[:-1]

    # ── 1. LOCK – evita esecuzioni concorrenti ───────────────────────────
    global _lock_fd
    _lock_fd = open(LOCK_FILE, 'a')
    try:
        # Il lock si libera da solo quando il processo termina, anche se va in crash
        fcntl.flock(_lock_fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        fail(f'Un backup è già in esecuzione (lock: {LOCK_FILE}). Uscita.')
        sys.exit(1)

    # ── 2. PREREQUISITI ──────────────────────────────────────────────────
    banner()
    step('Controllo prerequisiti')

    rsync_bin = shutil.which('rsync')
    if not rsync_bin:
        fail('rsync non trovato. Installalo con: sudo apt install rsync')
        sys.exit(1)
    version_out = subprocess.check_output([rsync_bin, '--version'],
                                          text=True, stderr=subprocess.DEVNULL)
    ok(f'rsync trovato: {version_out.splitlines()[0]}')

    DIR_DATI, DIR_BACKUP = scegli_cartelle(args)
    INIZIO = time.time()    # il tempo di digitazione non conta nella durata

    if not DIR_DATI.is_dir():
        fail(f'Cartella di origine non esiste: {DIR_DATI}')
        sys.exit(1)
    ok(f'Origine: {BOLD}{DIR_DATI}{RESET}')

    origine_reale = DIR_DATI.resolve()
    dest_reale    = DIR_BACKUP.resolve()
    if dest_reale == origine_reale or origine_reale in dest_reale.parents:
        fail('La destinazione non può stare dentro la cartella da salvare.')
        sys.exit(1)

    # Niente parents=True: se il disco non è montato ci si ferma qui
    try:
        DIR_BACKUP.mkdir(exist_ok=True)
        (DIR_BACKUP / 'backup.log').touch(exist_ok=True)
    except OSError as e:
        fail(f'Destinazione non utilizzabile (disco montato?): {e}')
        sys.exit(1)
    DIR_DEST = DIR_BACKUP / f'back-{DATA}'
    LOG_FILE = DIR_BACKUP / 'backup.log'
    ok(f'Destinazione: {BOLD}{DIR_BACKUP}{RESET}')

    # ── 3. TIPO DI BACKUP ─────────────────────────────────────────────────
    step('Tipo di backup')
    link_sym = DIR_BACKUP / 'precedente'
    tipo_bk: list[str] = []

    # 'precedente' deve essere un link: si controlla PRIMA di copiare
    if link_sym.exists() and not link_sym.is_symlink():
        if link_sym.is_dir():
            fail(f'{link_sym} è una cartella vera, non un link: controllala a mano.')
            sys.exit(1)
        da_parte = link_sym.with_name(f'precedente.vecchio-{DATA}')
        link_sym.rename(da_parte)
        warn(f"'precedente' non era un link: rinominato in {da_parte.name}")
        log('WARN', f"'precedente' non era un link, rinominato in {da_parte.name}")

    if totale:
        tipo_label = 'TOTALE (forzato)'
        warn('Modalità TOTALE: verrà copiato tutto da zero.')
        log('INFO', 'Avvio backup TOTALE (forzato)')
    elif link_sym.is_symlink() and link_sym.is_dir():
        link_dest = str(link_sym.resolve())
        tipo_bk   = [f'--link-dest={link_dest}']
        tipo_label = 'INCREMENTALE'
        ok(f'Backup precedente trovato: {DIM}{link_dest}{RESET}')
        log('INFO', f'Avvio backup INCREMENTALE basato su {link_dest}')
    else:
        tipo_label = 'TOTALE (nessun precedente)'
        warn('Nessun backup precedente trovato. Eseguo backup completo.')
        log('INFO', 'Avvio backup TOTALE (nessun precedente)')

    info(f'Modalità: {BOLD}{tipo_label}{RESET}')
    info(f'Destinazione: {BOLD}{DIR_DEST}{RESET}')
    divider()

    # ── 4. RSYNC CON BARRA DI AVANZAMENTO ────────────────────────────────
    step('Sincronizzazione in corso...')
    log('INFO', f'Inizio rsync → {DIR_DEST}')

    cmd = [
        rsync_bin,
        # NTFS: niente permessi/proprietario, altrimenti gli hard link saltano
        '-rltH', '--delete',
        '--info=progress2',
        '--no-inc-recursive',   # scansiona tutto prima → % accurata fin dall'inizio
        '--stats',
    ] + tipo_bk + EXCLUDES + [str(DIR_DATI), str(DIR_DEST)]

    # stdbuf -oL: forza il flush riga per riga (parte di coreutils)
    stdbuf = shutil.which('stdbuf')
    if stdbuf:
        cmd = [stdbuf, '-oL'] + cmd

    _rsync_proc = subprocess.Popen(
        cmd,
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        text=True,
        bufsize=1,
    )

    # Thread che legge l'output di rsync in background
    state  = RsyncState()
    reader = threading.Thread(
        target=rsync_reader,
        args=(_rsync_proc, state, LOG_FILE),
        daemon=True,
        name='rsync-reader',
    )
    reader.start()

    # Attiva la modalità raw per rilevare [Q] senza Invio
    setup_tty()
    print()
    if _interactive:
        info(f'Premi {BOLD}[Q]{RESET} per interrompere il backup')
    print()

    spinner_idx = 0

    while _rsync_proc.poll() is None:
        pct, speed, eta = state.snapshot()

        if pct >= 0:
            draw_bar(min(pct, 100), speed, eta)
        else:
            draw_spinner(spinner_idx, 'Analisi struttura directory in corso...')
            spinner_idx += 1

        # ── Rilevamento tasto [Q] ──────────────────────────────────────
        key = check_key(0.3)
        if key.lower() == 'q':
            restore_tty()
            bar_newline()
            print()
            sys.stdout.write(f'  {YELLOW}⚠{RESET}  Interrompere il backup in corso? [s/N]: ')
            sys.stdout.flush()
            try:
                confirm = sys.stdin.readline().strip().lower()
            except (EOFError, OSError):
                confirm = ''
            print()

            if confirm == 's':
                _rsync_proc.terminate()
                try:
                    _rsync_proc.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    _rsync_proc.kill()
                fail("Backup interrotto dall'utente.")
                log('WARN', "Backup interrotto dall'utente.")
                sys.exit(130)
            else:
                info('Backup ripreso.')
                print()
                setup_tty()   # ripristina modalità raw per i prossimi tasti

    # ── Fine trasferimento ────────────────────────────────────────────────
    restore_tty()
    bar_newline()
    reader.join(timeout=5)

    rsync_exit = _rsync_proc.returncode
    _rsync_proc = None

    # ── 5. VERIFICA ESITO E AGGIORNAMENTO LINK ────────────────────────────
    # Codici rsync considerati non fatali:
    #   0  = successo pieno
    #  24  = alcuni file svaniti durante il trasferimento (tmp/cache volatili)
    RSYNC_OK_CODES = {0, 24}

    step('Risultato')
    if rsync_exit in RSYNC_OK_CODES:
        tmp = link_sym.with_name('precedente.tmp')
        tmp.unlink(missing_ok=True)
        tmp.symlink_to(DIR_DEST.name)   # relativo: valido anche se cambia il mount
        if not tmp.is_symlink():
            fail('Il disco non crea link simbolici riconoscibili.')
            log('ERROR', 'Creazione del link simbolico non riuscita')
            sys.exit(1)
        tmp.replace(link_sym)           # sostituzione atomica
        if rsync_exit == 24:
            warn('Alcuni file sono svaniti durante il trasferimento (codice 24): '
                 'backup considerato valido.')
            log('WARN', 'rsync exit 24: file svaniti durante trasferimento (ignorato)')
        else:
            ok('Sincronizzazione completata con successo.')
        log('INFO', f'Backup completato con successo -> {DIR_DEST}')
    else:
        fail(f'rsync ha restituito il codice: {rsync_exit}')
        log('ERROR', f'rsync fallito con codice {rsync_exit}')
        sys.exit(rsync_exit)

    # ── 6. RETENTION – elimina backup troppo vecchi ───────────────────────
    if GIORNI_RETENTION > 0:
        step(f'Pulizia backup vecchi (>{GIORNI_RETENTION} giorni)')
        cutoff    = time.time() - GIORNI_RETENTION * 86_400
        eliminati = 0
        for old in sorted(DIR_BACKUP.glob('back-*')):
            if not old.is_dir() or old.is_symlink():
                continue
            # La data si legge dal nome: l'mtime è quello della cartella di origine
            try:
                quando = datetime.strptime(old.name, 'back-%Y-%m-%d_%H-%M')
            except ValueError:
                continue    # nome non riconosciuto: non toccare
            if old != DIR_DEST and quando.timestamp() < cutoff:
                warn(f'Elimino: {old}')
                shutil.rmtree(old)
                log('INFO', f'Rimosso backup obsoleto: {old}')
                eliminati += 1
        if eliminati == 0:
            ok('Nessun backup da eliminare.')
        else:
            ok(f'Eliminati {eliminati} backup obsoleti.')

    # ── 7. RIEPILOGO FINALE ───────────────────────────────────────────────
    durata          = int(time.time() - INIZIO)
    minuti, secondi = divmod(durata, 60)

    try:
        out = subprocess.check_output(['du', '-sh', str(DIR_DEST)], text=True)
        spazio_usato = out.split()[0]
    except (subprocess.CalledProcessError, IndexError):
        spazio_usato = 'N/D'

    try:
        out = subprocess.check_output(['df', '-h', str(DIR_BACKUP)], text=True)
        spazio_libero = out.splitlines()[1].split()[3]
    except (subprocess.CalledProcessError, IndexError):
        spazio_libero = 'N/D'

    print()
    print(f'{BOLD}{GREEN}╔══════════════════════════════════════════╗{RESET}')
    print(f'{BOLD}{GREEN}║           BACKUP COMPLETATO ✔            ║{RESET}')
    print(f'{BOLD}{GREEN}╚══════════════════════════════════════════╝{RESET}')
    print(f'  {DIM}Tipo          :{RESET} {BOLD}{tipo_label}{RESET}')
    print(f'  {DIM}Cartella      :{RESET} {DIR_DEST}')
    print(f'  {DIM}Spazio usato  :{RESET} {spazio_usato}')
    print(f'  {DIM}Spazio libero :{RESET} {spazio_libero}')
    print(f'  {DIM}Durata        :{RESET} {minuti}m {secondi}s')
    print(f'  {DIM}Log           :{RESET} {LOG_FILE}')
    print()

    log('INFO', f'Fine. Durata: {minuti}m {secondi}s. Spazio usato: {spazio_usato}')


if __name__ == '__main__':
    main()
