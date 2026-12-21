# Script

Piccoli script personali per Arch Linux.

| Script | Cosa fa |
|---|---|
| [`backup.py`](backup.py) | Backup incrementale della home con rsync e hard link |
| [`pacmenu.sh`](pacmenu.sh) | Menu testuale per gestire i pacchetti con pacman |
| [`mpv-tui.py`](mpv-tui.py) | Interfaccia da terminale per mpv |
| [`show-cal.sh`](show-cal.sh) | Mostra il calendario del mese in una notifica |

## Installazione

```bash
git clone https://github.com/GaTyson/script.git
cd script
chmod +x backup.py pacmenu.sh mpv-tui.py show-cal.sh
```

Dipendenze:

```bash
sudo pacman -S --needed python rsync mpv libnewt libnotify util-linux ttf-jetbrains-mono-nerd
```

---

## backup

Copia la cartella scelta in `<destinazione>/back-AAAA-MM-GG_HH-MM/`. I file non modificati sono collegati con hard link al backup precedente, quindi non occupano altro spazio.

### Uso

```bash
./backup.py                                  # chiede le due cartelle
./backup.py ORIGINE DESTINAZIONE             # incrementale
./backup.py ORIGINE DESTINAZIONE totale      # forza una copia completa
```

Per esempio:

```bash
./backup.py ~/Documenti /run/media/$USER/disco/backup
```

Senza un backup precedente la copia è completa. La destinazione deve stare fuori dalla cartella da salvare, e la cartella che la contiene deve già esistere. Giorni di conservazione (`GIORNI_RETENTION`) ed esclusioni (`EXCLUDES`) si cambiano nella sezione `CONFIGURAZIONE` dello script.

- Il link `precedente` punta all'ultimo backup riuscito.
- I backup più vecchi di 30 giorni vengono eliminati.
- Il registro è in `backup.log`, nella cartella di destinazione.
- Durante la copia, `q` permette di interrompere.

**Da sapere:**

- Sono escluse, tra le altre, `.cache/`, `.local/share/`, `.mozilla/firefox/`, `node_modules/` e le cartelle `tmp/` e `temp/`. In `.local/share/` molti programmi tengono dati importanti (per esempio i portachiavi).
- Permessi e proprietari dei file non vengono salvati (scelta adatta a dischi NTFS): dopo un ripristino vanno risistemati, per esempio quelli di `~/.ssh`.

## pacmenu

Menu per aggiornare, installare, rimuovere e cercare pacchetti, gestire la cache, consultare lo storico, controllare l'integrità del sistema e fare downgrade.

```bash
./pacmenu.sh
```

Va avviato come utente normale: chiede la password di `sudo` all'inizio. Molte operazioni usano `--noconfirm`, quindi leggi bene la finestra di conferma.

Facoltativi: `yay` o `paru` (AUR), `pacman-contrib` (`paccache`), `downgrade` (AUR).

## mpv-tui

```bash
./mpv-tui.py <file | cartella | URL> [opzioni di mpv]
./mpv-tui.py --attach     # si collega a un mpv già avviato
```

Per `--attach`, mpv deve essere stato avviato con `--input-ipc-server=/tmp/mpv-tui.sock`.

| Tasto | Azione |
|---|---|
| `↑` `↓`, `PagSu` `PagGiù`, `Inizio` `Fine` | Scorre la playlist |
| `Invio` | Riproduce la traccia selezionata |
| `Spazio` | Pausa / riprendi |
| `←` `→` | Indietro / avanti di 5 secondi |
| `H` `L` (maiuscole) | Indietro / avanti di 30 secondi |
| `n` `p` | Traccia successiva / precedente |
| `[` `]` | Volume giù / su |
| `m` | Muto |
| `l` | Ripetizione della playlist |
| `s` | Mescola la playlist |
| `q`, `Esc` | Esce e chiude mpv |

## show-cal

Mostra in una notifica il calendario del mese, con il giorno di oggi evidenziato.

```bash
./show-cal.sh
```

Serve un gestore di notifiche attivo che supporti la formattazione del testo (per esempio `dunst` o `mako`). Si presta a essere associato a una scorciatoia da tastiera.
