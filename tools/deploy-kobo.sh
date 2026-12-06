#!/usr/bin/env bash
# Deploy to a Kobo running KOReader's SSH server (key login, port 2222).
#   tools/deploy-kobo.sh <ip>
# Copies the plugin without development files, and on first deploy backs up
# and removes pnhuy's cas.koplugin ("Graph calculator"), which MathPad replaces.
set -euo pipefail
IP=${1:?usage: tools/deploy-kobo.sh <kobo-ip>}
REPO=$(cd "$(dirname "$0")/.." && pwd)
SSH="ssh -p 2222 -o ConnectTimeout=8 root@$IP"
KO=/mnt/onboard/.adds/koreader
BACKUP="$HOME/Agents/kobo-backup-cas-$(date +%F)"

if $SSH "test -d $KO/plugins/cas.koplugin"; then
    echo "Backing up cas.koplugin and its settings to $BACKUP"
    mkdir -p "$BACKUP"
    $SSH "cd $KO && tar cf - plugins/cas.koplugin \$(ls settings/cas.lua settings/cas_notebook.lua 2>/dev/null)" | tar xf - -C "$BACKUP"
    test -f "$BACKUP/plugins/cas.koplugin/main.lua" || { echo "backup failed"; exit 1; }
    $SSH "rm -rf $KO/plugins/cas.koplugin"
    echo "Removed cas.koplugin from the Kobo"
fi

echo "Copying mathpad.koplugin"
tar cf - -C "$REPO/.." --exclude=.git --exclude=spec --exclude=tools --exclude=screenshots \
    --exclude=README.md --exclude=LICENSE mathpad.koplugin \
  | $SSH "rm -rf $KO/plugins/mathpad.koplugin && tar xf - -C $KO/plugins"
$SSH "ls $KO/plugins/mathpad.koplugin"

echo "Restarting KOReader"
# koreader.sh relaunches KOReader when it exits uncleanly
$SSH 'kill -TERM $(pgrep -o -f "luajit ./reader.lua")' || true
echo "Done. MathPad is in the Tools menu."
