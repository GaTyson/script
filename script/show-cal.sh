#!/usr/bin/env bash
oggi=$(date +%-d)
corpo=$(cal --color=never | sed "s/\b${oggi}\b/<b><u>&<\/u><\/b>/")
notify-send -a cal -t 8000 "$(date '+%A %-d %B %Y')" \
    "<span font_family=\"JetBrainsMono Nerd Font\">${corpo}</span>"
