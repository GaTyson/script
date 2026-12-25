#!/usr/bin/env bash
# ytui: YouTube da terminale. Dipendenze: bash 4+, fzf, mpv, yt-dlp
set -uo pipefail

CONF="${XDG_CONFIG_HOME:-$HOME/.config}/ytui"
DATA="${XDG_DATA_HOME:-$HOME/.local/share}/ytui"
ISCR="$CONF/iscrizioni"   # nome <TAB> url del canale
FEED="$DATA/feed"         # id <TAB> descrizione
VISTI="$DATA/visti"
DOPO="$DATA/dopo"
TAB=$'\t'
QUALITA="${YTUI_QUALITA:-480}"

for cmd in fzf mpv yt-dlp; do
    command -v "$cmd" >/dev/null || { echo "Manca '$cmd': installalo e riprova." >&2; exit 1; }
done
mkdir -p "$CONF" "$DATA/cache"
touch "$ISCR" "$FEED" "$VISTI" "$DOPO"

menu() { fzf --reverse --cycle --height=100% --border "$@"; }
pausa() { read -rp "Premi Invio per continuare..." _; }

# elenco <url> <max>  ->  id <TAB> titolo [durata] canale
elenco() {
    yt-dlp --flat-playlist --no-warnings --playlist-end "$2" \
        --print "%(id)s${TAB}%(title)s  [%(duration_string|?)s]  %(channel|)s" "$1"
}

# video <file> <titolo schermata>
video() {
    local file=$1 out tasto riga id testo opzioni
    while true; do
        [[ -s $file ]] || { echo "Lista vuota."; pausa; return; }
        out=$(awk -F'\t' 'FILENAME==ARGV[1] {v[$1]=1; next}
                  {printf "%s\t%s %s\n", $1, ($1 in v ? "✓" : " "), $2}' "$VISTI" "$file" |
              menu --delimiter="$TAB" --with-nth=2 --prompt="$2 > " \
                   --expect=ctrl-a,ctrl-s \
                   --header="Invio: guarda | Ctrl-A: solo audio | Ctrl-S: guarda più tardi | Esc: indietro") || return
        tasto=$(sed -n 1p <<< "$out")
        riga=$(sed -n 2p <<< "$out")
        [[ -n $riga ]] || continue
        id=${riga%%"$TAB"*}
        testo=${riga#*"$TAB"}
        testo=${testo:2}
        if [[ $tasto == ctrl-s ]]; then
            grep -q -- "^$id$TAB" "$DOPO" || printf '%s\t%s\n' "$id" "$testo" >> "$DOPO"
            continue
        fi
        opzioni=(--save-position-on-quit "--ytdl-format=bv*[height<=$QUALITA]+ba/b")
        [[ $tasto == ctrl-a ]] && opzioni=(--no-video --ytdl-format=ba/b)
        if mpv "${opzioni[@]}" "https://www.youtube.com/watch?v=$id"; then
            grep -q -- "^$id$TAB" "$VISTI" || printf '%s\t%s\n' "$id" "$testo" >> "$VISTI"
        else
            echo "Riproduzione fallita (prova ad aggiornare yt-dlp)."
            pausa
        fi
    done
}

# la ricerca mette prima i risultati per "<testo> italiano", poi quelli normali.
# Inizia il testo con ! per cercare senza preferenza.
cerca() {
    local q
    read -rp "Cerca (! = tutte le lingue): " q
    [[ -n ${q#!} ]] || return
    echo "Cerco..."
    if [[ $q == !* ]]; then
        q=${q#!}
        elenco "ytsearch30:$q" 30 > "$DATA/ricerca"
    else
        { elenco "ytsearch20:$q italiano" 20; elenco "ytsearch20:$q" 20; } |
            awk -F'\t' '!v[$1]++' > "$DATA/ricerca"
    fi
    video "$DATA/ricerca" "$q"
}

aggiorna() {
    local nome url file nuovo
    : > "$DATA/nuovi"
    while IFS="$TAB" read -r nome url <&3; do
        [[ -n $url ]] || continue
        echo "Controllo $nome..."
        file="$DATA/cache/$(printf '%s' "$url" | cksum | cut -d' ' -f1)"
        nuovo="$file.tmp"
        if ! elenco "$url/videos" 15 > "$nuovo" || [[ ! -s $nuovo ]]; then
            rm -f "$nuovo"; continue
        fi
        sed -i.bak "s/\$/  $(printf '%s' "$nome" | sed 's/[\/&]/\\&/g')/" "$nuovo" && rm -f "$nuovo.bak"
        if [[ -s $file ]]; then
            awk -F'\t' 'FILENAME==ARGV[1] {v[$1]=1; next} !($1 in v)' "$file" "$nuovo" >> "$DATA/nuovi"
        else
            head -n 5 "$nuovo" >> "$DATA/nuovi"   # primo controllo
        fi
        mv "$nuovo" "$file"
    done 3< "$ISCR"
    echo "Nuovi video: $(wc -l < "$DATA/nuovi")"
    cat "$DATA/nuovi" "$FEED" | awk -F'\t' '!v[$1]++' | head -n 300 > "$FEED.tmp"
    mv "$FEED.tmp" "$FEED"
}

iscrivi() {   # iscrivi <nome> <url>
    grep -qF -- "$TAB$2" "$ISCR" || printf '%s\t%s\n' "$1" "$2" >> "$ISCR"
}

canali() {
    local scelta nome url file csv id
    scelta=$( { echo "+ Aggiungi canale"; echo "+ Importa da Google Takeout"
                echo "- Rimuovi canale"; cat "$ISCR"; } |
              menu --delimiter="$TAB" --with-nth=1 --prompt="Canali > ") || return
    case $scelta in
        "+ Aggiungi canale")
            read -rp "URL del canale (https://www.youtube.com/@nome): " url
            url=${url%/}
            if [[ $url == https://www.youtube.com/* ]]; then
                iscrivi "${url##*/}" "$url"
            else
                echo "URL non valido."; pausa
            fi ;;
        "+ Importa da Google Takeout")
            read -rp "Percorso del CSV delle iscrizioni: " csv
            [[ -f $csv ]] || { echo "File non trovato."; pausa; return; }
            while IFS=, read -r id url nome; do
                [[ $id == UC* ]] && iscrivi "${nome%$'\r'}" "https://www.youtube.com/channel/$id"
            done < "$csv" ;;
        "- Rimuovi canale")
            scelta=$(menu --delimiter="$TAB" --with-nth=1 --prompt="Rimuovi > " < "$ISCR") || return
            grep -vxF -- "$scelta" "$ISCR" > "$ISCR.tmp"
            mv "$ISCR.tmp" "$ISCR" ;;
        *)
            nome=${scelta%%"$TAB"*}; url=${scelta#*"$TAB"}
            echo "Carico..."
            elenco "$url/videos" 100 > "$DATA/canale"
            video "$DATA/canale" "$nome" ;;
    esac
}

while true; do
    scelta=$(printf '%s\n' "Cerca" "Iscrizioni ($(wc -l < "$FEED"))" "Aggiorna iscrizioni" \
                 "Canali" "Guarda più tardi" "Cronologia" "Esci" |
             menu --prompt="ytui > ") || break
    case $scelta in
        Cerca)       cerca ;;
        Iscrizioni*) video "$FEED" "Iscrizioni" ;;
        Aggiorna*)   aggiorna; pausa ;;
        Canali)      canali ;;
        Guarda*)     video "$DOPO" "Guarda più tardi" ;;
        Cronologia)  video "$VISTI" "Cronologia" ;;
        Esci)        break ;;
    esac
done
