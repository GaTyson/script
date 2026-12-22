#!/usr/bin/env bash
# ╔══════════════════════════════════════════════════════════════╗
# ║                    P A C M E N U                            ║
# ║          Wrapper semigrafico per pacman (Arch Linux)        ║
# ╚══════════════════════════════════════════════════════════════╝
# Dipendenze: whiptail (preinstallato) oppure dialog
# Uso: chmod +x pacmenu.sh && ./pacmenu.sh
#
# Lo script gira come utente normale.
# La password viene richiesta da sudo solo quando serve (operazioni
# privilegiate). Le credenziali rimangono valide per tutta la sessione
# grazie al keepalive in background.

set -euo pipefail

# ─── Colori ANSI ──────────────────────────────────────────────
RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'
CYAN='\033[0;36m'; BOLD='\033[1m'; RESET='\033[0m'

# ─── Rilevamento TUI ──────────────────────────────────────────
if command -v whiptail &>/dev/null; then
    TUI="whiptail"
elif command -v dialog &>/dev/null; then
    TUI="dialog"
else
    echo -e "${RED}Errore:${RESET} installa 'whiptail' o 'dialog'."
    echo "  sudo pacman -S libnewt    # per whiptail"
    echo "  sudo pacman -S dialog     # per dialog"
    exit 1
fi

# ─── Dimensioni finestra ──────────────────────────────────────
ROWS=$(tput lines); COLS=$(tput cols)
BOX_H=$(( ROWS - 6 )); BOX_W=$(( COLS - 10 ))
[[ $BOX_H -lt 20 ]] && BOX_H=20
[[ $BOX_W -lt 60 ]] && BOX_W=70

# ─── Autenticazione sudo all'avvio ────────────────────────────
# Chiede la password UNA SOLA VOLTA e la mantiene viva in background
# per tutta la sessione con un loop sudo -v ogni 55 secondi.
sudo_init() {
    clear
    echo -e "${BOLD}${CYAN}PacMenu — autenticazione sudo${RESET}"
    echo -e "La password verrà richiesta ${BOLD}una sola volta${RESET} e resterà"
    echo -e "valida per tutta la sessione.\n"
    if ! sudo -v; then
        echo -e "\n${RED}Autenticazione fallita. Uscita.${RESET}"
        exit 1
    fi
    # Keepalive: rinnova il ticket sudo ogni 55 s finché lo script è vivo
    ( while true; do sudo -n true; sleep 55; done ) &
    SUDO_KEEPALIVE_PID=$!
    trap 'kill "$SUDO_KEEPALIVE_PID" 2>/dev/null; clear' EXIT
}

# ─── Helper: messaggi e input ─────────────────────────────────
info_box() { "$TUI" --title "ℹ️  Info"       --msgbox   "$1" 10 $BOX_W; }
confirm()  { "$TUI" --title "⚠️  Conferma"   --yesno    "$1" 10 $BOX_W; }
get_input(){
    local prompt="$1" default="${2:-}"
    "$TUI" --title "✏️  Input" --inputbox "$prompt" 10 $BOX_W "$default" \
        3>&1 1>&2 2>&3
}

# ─── Helper: esegui un comando a tutto schermo ────────────────
# Primo argomento = titolo, il resto = comando da eseguire.
# I comandi privilegiati passano già con "sudo" incorporato nel chiamante.
run_cmd() {
    local title="$1"; shift
    clear
    echo -e "${BOLD}${CYAN}══════════════════════════════════════════${RESET}"
    echo -e "${BOLD}  $title${RESET}"
    echo -e "${BOLD}${CYAN}══════════════════════════════════════════${RESET}\n"
    if "$@"; then
        echo -e "\n${GREEN}✔ Completato con successo.${RESET}"
    else
        local rc=$?
        if [[ $rc -eq 130 ]]; then
            echo -e "\n${YELLOW}⚠ Interrotto dall'utente.${RESET}"
        else
            echo -e "\n${RED}✘ Errore (codice: $rc).${RESET}"
        fi
    fi
    echo -e "${CYAN}Premi INVIO per tornare al menu...${RESET}"
    read -r
}

# ══════════════════════════════════════════════════════════════
#  1. AGGIORNAMENTO
# ══════════════════════════════════════════════════════════════
menu_aggiornamento() {
    local choice
    choice=$("$TUI" --title "🔄  Aggiornamento" --menu \
        "Seleziona l'operazione di aggiornamento:" \
        $BOX_H $BOX_W 5 \
        "1" "Aggiorna tutto il sistema          (sudo pacman -Syu)" \
        "2" "Forza sincronizzazione database     (sudo pacman -Syy)" \
        "3" "Aggiornamento AUR  (yay/paru, nessun sudo)" \
        "4" "Controlla pacchetti aggiornabili    (pacman -Qu)" \
        "0" "← Torna al menu principale" \
        3>&1 1>&2 2>&3) || return

    case "$choice" in
        1)
            confirm "Aggiornare l'intero sistema?" && \
                run_cmd "Aggiornamento sistema" sudo pacman -Syu --noconfirm
            ;;
        2)
            confirm "Forzare la sincronizzazione del database?" && \
                run_cmd "Sincronizzazione DB" sudo pacman -Syy
            ;;
        3)
            # yay/paru vanno eseguiti come utente normale, NON come root
            if command -v yay &>/dev/null; then
                confirm "Aggiornare i pacchetti AUR con yay?" && \
                    run_cmd "Aggiornamento AUR (yay)" yay -Sua --noconfirm
            elif command -v paru &>/dev/null; then
                confirm "Aggiornare i pacchetti AUR con paru?" && \
                    run_cmd "Aggiornamento AUR (paru)" paru -Sua --noconfirm
            else
                info_box "Nessun helper AUR (yay/paru) trovato nel sistema."
            fi
            ;;
        4)
            # -Qu non richiede root
            run_cmd "Pacchetti aggiornabili" pacman -Qu
            ;;
        0) return ;;
    esac
    menu_aggiornamento
}

# ══════════════════════════════════════════════════════════════
#  2. INSTALLAZIONE
# ══════════════════════════════════════════════════════════════
menu_installa() {
    local choice
    choice=$("$TUI" --title "📦  Installazione" --menu \
        "Seleziona l'operazione di installazione:" \
        $BOX_H $BOX_W 5 \
        "1" "Installa pacchetto/i dal repo" \
        "2" "Installa da file .pkg.tar.zst locale" \
        "3" "Installa senza dipendenze  (--nodeps) ⚠" \
        "4" "Reinstalla pacchetto" \
        "0" "← Torna al menu principale" \
        3>&1 1>&2 2>&3) || return

    case "$choice" in
        1)
            local pkg
            pkg=$(get_input "Nome del/i pacchetto/i (separati da spazio):") || return
            [[ -z "$pkg" ]] && { info_box "Nessun pacchetto specificato."; menu_installa; return; }
            confirm "Installare: $pkg?" && \
                run_cmd "Installazione $pkg" sudo pacman -S --noconfirm $pkg
            ;;
        2)
            local fpath
            fpath=$(get_input "Percorso del file .pkg.tar.zst:") || return
            [[ -z "$fpath" ]] && { info_box "Percorso non specificato."; menu_installa; return; }
            confirm "Installare il pacchetto locale:\n$fpath?" && \
                run_cmd "Installazione locale" sudo pacman -U --noconfirm "$fpath"
            ;;
        3)
            local pkg
            pkg=$(get_input "Nome del pacchetto (senza controllo dipendenze):") || return
            [[ -z "$pkg" ]] && { info_box "Nessun pacchetto specificato."; menu_installa; return; }
            confirm "⚠ Installare $pkg SENZA dipendenze?\n(Può rompere il sistema)" && \
                run_cmd "Installazione --nodeps" sudo pacman -S --nodeps --noconfirm $pkg
            ;;
        4)
            local pkg
            pkg=$(get_input "Nome del pacchetto da reinstallare:") || return
            [[ -z "$pkg" ]] && { info_box "Nessun pacchetto specificato."; menu_installa; return; }
            confirm "Reinstallare: $pkg?" && \
                run_cmd "Reinstallazione $pkg" sudo pacman -S --noconfirm $pkg
            ;;
        0) return ;;
    esac
    menu_installa
}

# ══════════════════════════════════════════════════════════════
#  3. RIMOZIONE
# ══════════════════════════════════════════════════════════════
menu_rimozione() {
    local choice
    choice=$("$TUI" --title "🗑️  Rimozione" --menu \
        "Seleziona il tipo di rimozione:" \
        $BOX_H $BOX_W 6 \
        "1" "Rimuovi pacchetto                  (-R)" \
        "2" "Rimuovi + dipendenze non usate      (-Rs)" \
        "3" "Rimuovi + dipendenze + file config  (-Rns)" \
        "4" "Rimozione forzata                   (-Rdd) ⚠" \
        "5" "Rimuovi pacchetti orfani" \
        "0" "← Torna al menu principale" \
        3>&1 1>&2 2>&3) || return

    case "$choice" in
        1)
            local pkg
            pkg=$(get_input "Pacchetto/i da rimuovere (separati da spazio):") || return
            [[ -z "$pkg" ]] && { info_box "Nessun pacchetto specificato."; menu_rimozione; return; }
            confirm "Rimuovere: $pkg?" && \
                run_cmd "Rimozione $pkg" sudo pacman -R --noconfirm $pkg
            ;;
        2)
            local pkg
            pkg=$(get_input "Pacchetto/i + dipendenze inutilizzate (-Rs):") || return
            [[ -z "$pkg" ]] && { info_box "Nessun pacchetto specificato."; menu_rimozione; return; }
            confirm "Rimuovere $pkg e le sue dipendenze non usate?" && \
                run_cmd "Rimozione con dipendenze" sudo pacman -Rs --noconfirm $pkg
            ;;
        3)
            local pkg
            pkg=$(get_input "Pacchetto/i + dipendenze + config (-Rns):") || return
            [[ -z "$pkg" ]] && { info_box "Nessun pacchetto specificato."; menu_rimozione; return; }
            confirm "Rimuovere $pkg, dipendenze e file di configurazione?" && \
                run_cmd "Rimozione completa" sudo pacman -Rns --noconfirm $pkg
            ;;
        4)
            local pkg
            pkg=$(get_input "⚠ Pacchetto da rimuovere FORZATAMENTE (-Rdd):") || return
            [[ -z "$pkg" ]] && { info_box "Nessun pacchetto specificato."; menu_rimozione; return; }
            confirm "⚠ ATTENZIONE: La rimozione forzata può rompere il sistema!\nContinuare con: $pkg?" && \
                run_cmd "Rimozione forzata" sudo pacman -Rdd --noconfirm $pkg
            ;;
        5)
            _rimuovi_orfani
            ;;
        0) return ;;
    esac
    menu_rimozione
}

_rimuovi_orfani() {
    clear
    echo -e "${BOLD}${CYAN}  Ricerca pacchetti orfani...${RESET}\n"
    # pacman -Qdtq non richiede root
    local -a orfani_arr
    mapfile -t orfani_arr < <(pacman -Qdtq 2>/dev/null)

    if [[ ${#orfani_arr[@]} -eq 0 ]]; then
        info_box "✅ Nessun pacchetto orfano trovato. Il sistema è pulito!"
        return
    fi

    local count=${#orfani_arr[@]}
    # Mostra al massimo 30 voci nel dialogo
    local lista
    lista=$(printf '%s\n' "${orfani_arr[@]}" | head -30)
    [[ $count -gt 30 ]] && lista+=$'\n'"...(e altri $(( count - 30 )) pacchetti)"

    if confirm "Trovati $count pacchetti orfani:\n\n$lista\n\nRimuoverli tutti?"; then
        run_cmd "Rimozione orfani" sudo pacman -Rns --noconfirm "${orfani_arr[@]}"
    fi
}

# ══════════════════════════════════════════════════════════════
#  4. CACHE
# ══════════════════════════════════════════════════════════════
menu_cache() {
    local choice
    choice=$("$TUI" --title "🧹  Cache e Pulizia" --menu \
        "Gestione cache pacchetti:" \
        $BOX_H $BOX_W 5 \
        "1" "Rimuovi versioni obsolete  (sudo pacman -Sc)" \
        "2" "Svuota tutta la cache      (sudo pacman -Scc) ⚠" \
        "3" "Mostra dimensione cache attuale" \
        "4" "paccache: mantieni 1 versione per pacchetto" \
        "5" "paccache: mantieni 3 versioni per pacchetto" \
        "0" "← Torna al menu principale" \
        3>&1 1>&2 2>&3) || return

    case "$choice" in
        1)
            confirm "Rimuovere le versioni obsolete dalla cache?" && \
                run_cmd "Pulizia cache parziale" sudo pacman -Sc --noconfirm
            ;;
        2)
            confirm "⚠ Svuotare TUTTA la cache?\n(Il downgrade senza internet non sarà più possibile)" && \
                run_cmd "Svuota cache completa" sudo pacman -Scc --noconfirm
            ;;
        3)
            # du sulla cache: leggibile da utente normale
            run_cmd "Dimensione cache" bash -c \
                "du -sh /var/cache/pacman/pkg/ && \
                 ls /var/cache/pacman/pkg/ | wc -l | xargs echo 'File in cache:'"
            ;;
        4)
            if command -v paccache &>/dev/null; then
                confirm "Mantenere solo 1 versione per pacchetto nella cache?" && \
                    run_cmd "paccache -rk1" sudo paccache -rk1
            else
                info_box "paccache non trovato.\nInstalla pacman-contrib:\n  sudo pacman -S pacman-contrib"
            fi
            ;;
        5)
            if command -v paccache &>/dev/null; then
                confirm "Mantenere 3 versioni per pacchetto nella cache?" && \
                    run_cmd "paccache -rk3" sudo paccache -rk3
            else
                info_box "paccache non trovato.\nInstalla pacman-contrib:\n  sudo pacman -S pacman-contrib"
            fi
            ;;
        0) return ;;
    esac
    menu_cache
}

# ══════════════════════════════════════════════════════════════
#  5. RICERCA  (nessuna operazione richiede root)
# ══════════════════════════════════════════════════════════════
menu_ricerca() {
    local choice
    choice=$("$TUI" --title "🔍  Ricerca" --menu \
        "Seleziona il tipo di ricerca:" \
        $BOX_H $BOX_W 5 \
        "1" "Cerca nel repository           (-Ss)" \
        "2" "Info pacchetto dal repo         (-Si)" \
        "3" "Cerca tra i pacchetti installati (-Qs)" \
        "4" "Info pacchetto installato        (-Qi)" \
        "5" "A quale pacchetto appartiene un file (-Qo)" \
        "0" "← Torna al menu principale" \
        3>&1 1>&2 2>&3) || return

    case "$choice" in
        1)
            local q; q=$(get_input "Termine di ricerca nel repository:") || return
            [[ -z "$q" ]] && { menu_ricerca; return; }
            run_cmd "Ricerca: $q" pacman -Ss "$q"
            ;;
        2)
            local pkg; pkg=$(get_input "Nome del pacchetto (info da repo):") || return
            [[ -z "$pkg" ]] && { menu_ricerca; return; }
            run_cmd "Info repo: $pkg" pacman -Si "$pkg"
            ;;
        3)
            local q; q=$(get_input "Termine di ricerca tra i pacchetti installati:") || return
            [[ -z "$q" ]] && { menu_ricerca; return; }
            run_cmd "Ricerca installati: $q" pacman -Qs "$q"
            ;;
        4)
            local pkg; pkg=$(get_input "Nome del pacchetto installato (info locali):") || return
            [[ -z "$pkg" ]] && { menu_ricerca; return; }
            run_cmd "Info locale: $pkg" pacman -Qi "$pkg"
            ;;
        5)
            local f; f=$(get_input "Percorso del file (es. /usr/bin/ls):") || return
            [[ -z "$f" ]] && { menu_ricerca; return; }
            run_cmd "Proprietario di: $f" pacman -Qo "$f"
            ;;
        0) return ;;
    esac
    menu_ricerca
}

# ══════════════════════════════════════════════════════════════
#  6. STORICO  (solo lettura log, nessun root)
# ══════════════════════════════════════════════════════════════
menu_storico() {
    local choice
    choice=$("$TUI" --title "📋  Storico" --menu \
        "Visualizza lo storico delle operazioni pacman:" \
        $BOX_H $BOX_W 6 \
        "1" "Ultime 50 operazioni (log completo)" \
        "2" "Solo installazioni recenti" \
        "3" "Solo rimozioni recenti" \
        "4" "Solo aggiornamenti recenti" \
        "5" "Cerca nel log per parola chiave" \
        "6" "Pacchetti installati esplicitamente" \
        "0" "← Torna al menu principale" \
        3>&1 1>&2 2>&3) || return

    case "$choice" in
        1)
            run_cmd "Ultime 50 operazioni" bash -c \
                "grep -E '^\[' /var/log/pacman.log | tail -50"
            ;;
        2)
            run_cmd "Installazioni recenti" bash -c \
                "grep 'installed' /var/log/pacman.log | tail -50"
            ;;
        3)
            run_cmd "Rimozioni recenti" bash -c \
                "grep 'removed' /var/log/pacman.log | tail -50"
            ;;
        4)
            run_cmd "Aggiornamenti recenti" bash -c \
                "grep 'upgraded' /var/log/pacman.log | tail -50"
            ;;
        5)
            local q; q=$(get_input "Parola chiave da cercare nel log:") || return
            [[ -z "$q" ]] && { menu_storico; return; }
            run_cmd "Log: $q" bash -c "grep -i '$q' /var/log/pacman.log | tail -80"
            ;;
        6)
            run_cmd "Installati esplicitamente" pacman -Qe
            ;;
        0) return ;;
    esac
    menu_storico
}

# ══════════════════════════════════════════════════════════════
#  7. INTEGRITÀ
# ══════════════════════════════════════════════════════════════
menu_integrita() {
    local choice
    choice=$("$TUI" --title "🔬  Integrità Sistema" --menu \
        "Controllo e riparazione del sistema:" \
        $BOX_H $BOX_W 6 \
        "1" "Verifica file modificati        (pacman -Qkk)" \
        "2" "Lista pacchetti con file corrotti" \
        "3" "Controlla dipendenze mancanti   (pacman -Dk)" \
        "4" "Reinstalla pacchetti con file corrotti" \
        "5" "Aggiorna keyring GPG            (risolve errori firma)" \
        "6" "Ottimizza database pacman" \
        "0" "← Torna al menu principale" \
        3>&1 1>&2 2>&3) || return

    case "$choice" in
        1)
            # -Qkk non richiede root
            run_cmd "Verifica file modificati" pacman -Qkk
            ;;
        2)
            run_cmd "Pacchetti con file corrotti" bash -c \
                "pacman -Qkk 2>&1 | grep -v ': 0 altered' \
                 || echo 'Nessun file corrotto trovato.'"
            ;;
        3)
            # -Dk non richiede root
            run_cmd "Dipendenze mancanti" bash -c "pacman -Dk 2>&1 || true"
            ;;
        4)
            confirm "Reinstallare tutti i pacchetti con file modificati/corrotti?" && \
                run_cmd "Reinstallazione pacchetti corrotti" bash -c \
                    "pkgs=\$(pacman -Qkk 2>&1 | grep -v ': 0 altered' | cut -d: -f1)
                     if [[ -z \"\$pkgs\" ]]; then
                         echo 'Nessun pacchetto da reinstallare.'
                     else
                         sudo pacman -S --noconfirm \$pkgs
                     fi"
            ;;
        5)
            confirm "Aggiornare il keyring di Arch Linux?\n(Risolve errori 'invalid or corrupted package')" && \
                run_cmd "Aggiornamento keyring" sudo pacman -S --noconfirm archlinux-keyring
            ;;
        6)
            confirm "Ottimizzare il database pacman?" && \
                run_cmd "Ottimizzazione DB" sudo pacman-db-upgrade
            ;;
        0) return ;;
    esac
    menu_integrita
}

# ══════════════════════════════════════════════════════════════
#  8. DOWNGRADE
# ══════════════════════════════════════════════════════════════
menu_downgrade() {
    local choice
    choice=$("$TUI" --title "⬇️  Downgrade" --menu \
        "Opzioni di downgrade:" \
        $BOX_H $BOX_W 3 \
        "1" "Downgrade da cache locale  (sudo pacman -U)" \
        "2" "Downgrade con tool 'downgrade' da AUR" \
        "0" "← Torna al menu principale" \
        3>&1 1>&2 2>&3) || return

    case "$choice" in
        1)
            local pkg
            pkg=$(get_input "Nome del pacchetto di cui fare downgrade:") || return
            [[ -z "$pkg" ]] && { menu_downgrade; return; }
            clear
            echo -e "${BOLD}${CYAN}  Versioni disponibili in cache per: $pkg${RESET}\n"
            local files
            files=$(ls /var/cache/pacman/pkg/${pkg}-*.pkg.tar.* 2>/dev/null || true)
            if [[ -z "$files" ]]; then
                info_box "Nessuna versione in cache per '$pkg'.\nProva il downgrade tool da AUR."
                menu_downgrade; return
            fi
            echo "$files"
            echo -e "\n${CYAN}Premi INVIO per continuare...${RESET}"; read -r
            local ver
            ver=$(get_input "Incolla il percorso completo da installare:") || return
            [[ -z "$ver" ]] && { menu_downgrade; return; }
            confirm "Installare:\n$ver?" && \
                run_cmd "Downgrade $pkg" sudo pacman -U --noconfirm "$ver"
            ;;
        2)
            if command -v downgrade &>/dev/null; then
                local pkg
                pkg=$(get_input "Nome del pacchetto di cui fare downgrade:") || return
                [[ -z "$pkg" ]] && { menu_downgrade; return; }
                # downgrade gestisce sudo internamente
                run_cmd "Downgrade $pkg" downgrade "$pkg"
            else
                info_box "Il tool 'downgrade' non è installato.\nInstallalo con:\n  yay -S downgrade"
            fi
            ;;
        0) return ;;
    esac
    menu_downgrade
}

# ══════════════════════════════════════════════════════════════
#  9. INFORMAZIONI  (tutto in sola lettura, nessun root)
# ══════════════════════════════════════════════════════════════
menu_info() {
    local choice
    choice=$("$TUI" --title "📊  Informazioni Sistema" --menu \
        "Statistiche e informazioni:" \
        $BOX_H $BOX_W 6 \
        "1" "Numero totale pacchetti installati" \
        "2" "Pacchetti installati esplicitamente" \
        "3" "Pacchetti installati come dipendenze" \
        "4" "Pacchetti stranieri / AUR" \
        "5" "I 20 pacchetti più grandi" \
        "6" "File appartenenti a un pacchetto  (-Ql)" \
        "0" "← Torna al menu principale" \
        3>&1 1>&2 2>&3) || return

    case "$choice" in
        1)
            run_cmd "Totale pacchetti" bash -c \
                "pacman -Q | wc -l | xargs echo 'Pacchetti installati:'"
            ;;
        2)
            run_cmd "Installati esplicitamente" pacman -Qe
            ;;
        3)
            run_cmd "Installati come dipendenze" pacman -Qd
            ;;
        4)
            run_cmd "Pacchetti stranieri / AUR" pacman -Qm
            ;;
        5)
            run_cmd "I 20 pacchetti più grandi" bash -c \
                "pacman -Qi \
                 | awk '/^Name/{name=\$3} /^Installed Size/{print \$4\$5, name}' \
                 | sort -rh | head -20"
            ;;
        6)
            local pkg; pkg=$(get_input "Nome del pacchetto di cui listare i file:") || return
            [[ -z "$pkg" ]] && { menu_info; return; }
            run_cmd "File di $pkg" pacman -Ql "$pkg"
            ;;
        0) return ;;
    esac
    menu_info
}

# ══════════════════════════════════════════════════════════════
#  MENU PRINCIPALE
# ══════════════════════════════════════════════════════════════
main_menu() {
    while true; do
        local choice
        choice=$("$TUI" \
            --title "  🎯  PACMENU — Wrapper per pacman  🎯  " \
            --cancel-button "Esci" \
            --menu "\n  Sistema: $(uname -r)  |  Pacchetti: $(pacman -Q | wc -l)  |  $(date '+%d/%m/%Y %H:%M')\n" \
            $BOX_H $BOX_W 10 \
            "1" "🔄  Aggiornamento sistema" \
            "2" "📦  Installa pacchetti" \
            "3" "🗑️  Rimuovi pacchetti" \
            "4" "🧹  Gestione cache" \
            "5" "🔍  Ricerca pacchetti" \
            "6" "📋  Storico installazioni" \
            "7" "🔬  Integrità e riparazione" \
            "8" "⬇️  Downgrade pacchetti" \
            "9" "📊  Informazioni sistema" \
            "0" "❌  Esci" \
            3>&1 1>&2 2>&3) || {
                clear
                echo -e "${GREEN}Uscita da PacMenu. Alla prossima!${RESET}\n"
                exit 0
            }

        case "$choice" in
            1) menu_aggiornamento ;;
            2) menu_installa      ;;
            3) menu_rimozione     ;;
            4) menu_cache         ;;
            5) menu_ricerca       ;;
            6) menu_storico       ;;
            7) menu_integrita     ;;
            8) menu_downgrade     ;;
            9) menu_info          ;;
            0)
                clear
                echo -e "${GREEN}Uscita da PacMenu. Alla prossima!${RESET}\n"
                exit 0
                ;;
        esac
    done
}

# ══════════════════════════════════════════════════════════════
#  AVVIO
# ══════════════════════════════════════════════════════════════
clear
"$TUI" --title "PACMENU" \
    --msgbox "\n\
  ██████╗  █████╗  ██████╗███╗   ███╗███████╗███╗   ██╗██╗   ██╗\n\
  ██╔══██╗██╔══██╗██╔════╝████╗ ████║██╔════╝████╗  ██║██║   ██║\n\
  ██████╔╝███████║██║     ██╔████╔██║█████╗  ██╔██╗ ██║██║   ██║\n\
  ██╔═══╝ ██╔══██║██║     ██║╚██╔╝██║██╔══╝  ██║╚██╗██║██║   ██║\n\
  ██║     ██║  ██║╚██████╗██║ ╚═╝ ██║███████╗██║ ╚████║╚██████╔╝\n\
  ╚═╝     ╚═╝  ╚═╝ ╚═════╝╚═╝     ╚═╝╚══════╝╚═╝  ╚═══╝ ╚═════╝\n\
\n\
        Wrapper semigrafico per pacman — Arch Linux\n\        
        Verrà chiesta la password sudo una sola volta.\n\
        Premi OK per continuare.\n" \
    15 $BOX_W 2>/dev/null || true

sudo_init   # chiede la password UNA SOLA VOLTA qui
main_menu
