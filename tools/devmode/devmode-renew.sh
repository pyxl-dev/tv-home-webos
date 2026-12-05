#!/usr/bin/env bash
# Keeps the LG Developer Mode session alive. When it expires (about 1000 h after the last renewal),
# webOS deletes every app installed in developer mode (the Homebrew Channel, this app, Bolli YouTube...).
# Runs daily on the always-on home server through a systemd user timer (devmode-renew.timer).
#
#   devmode-renew.sh            renew now: token from the TV (cached), then ResetDevModeSession, then CheckDevModeSession
#   devmode-renew.sh status     last runs from the journal, and the time left on the session
#
# Settings: ~/.config/tv-home/devmode.env
#   TV_HOST=<TV address>   TV_KEY=<unencrypted dev-mode SSH key, mode 600>   (port 9922, user prisoner)
#   HUB_URL=... HUB_TOKEN=...   optional: alert on every failure (Hub ntfy endpoint)
# Token cache: ~/.config/tv-home/devmode-token (lets renewal work while the TV is off).
# Journal: ~/.local/state/tv-home/devmode.jsonl (one JSON line per run).
#
# LG's endpoints only accept the session token as a URL query parameter; it never leaves this machine otherwise.
set -uo pipefail
umask 077
CONF="$HOME/.config/tv-home"
STATE="${XDG_STATE_HOME:-$HOME/.local/state}/tv-home"
LOG="$STATE/devmode.jsonl"
CACHE="$CONF/devmode-token"
mkdir -p "$STATE" "$CONF"
[ -r "$CONF/devmode.env" ] && . "$CONF/devmode.env"
LG=https://developer.lge.com/secure

journal() { # ok action detail
  jq -cn --arg t "$(date -u +%FT%TZ)" --arg a "$2" --argjson ok "$1" --arg d "$3" \
    '{time:$t,action:$a,ok:$ok,detail:$d}' >>"$LOG"
}
alert() {
  [ -n "${HUB_TOKEN:-}" ] && [ -n "${HUB_URL:-}" ] || return 0
  printf '%s' "$1" | curl -sS -m 15 -o /dev/null -H "Authorization: Bearer $HUB_TOKEN" -H "Priority: 4" \
    -H "Title: TV : mode développeur LG" --data-binary @- "$HUB_URL/ntfy/action" || true
}
fail() { journal false "$1" "$2"; alert "$2"; echo "$2" >&2; exit 1; }
valid() { case "$1" in ''|*[!0-9a-zA-Z]*) return 1 ;; *) return 0 ;; esac; }

# Time left as LG reports it (errorMsg of a successful check, "HH:MM:SS").
remaining() {
  curl -sS -m 10 "$LG/CheckDevModeSession.dev?sessionToken=$1" | jq -r 'if .result=="success" then .errorMsg else "erreur: \(.errorCode) \(.errorMsg)" end'
}

token() {
  local t=""
  if [ -n "${TV_HOST:-}" ] && [ -r "${TV_KEY:-/nonexistent}" ]; then
    # The TV signs with ssh-rsa (SHA-1); Fedora's crypto policy refuses it. Allow SHA-1 for this one connection only.
    local cnf="$STATE/openssl-sha1.cnf"
    printf 'openssl_conf = d\n[d]\nalg_section = a\n[a]\nrh-allow-sha1-signatures = yes\n' >"$cnf"
    t=$(OPENSSL_CONF="$cnf" ssh -n -i "$TV_KEY" -p 9922 -o BatchMode=yes -o ConnectTimeout=5 -o StrictHostKeyChecking=accept-new \
      -o HostKeyAlgorithms=+ssh-rsa -o PubkeyAcceptedKeyTypes=+ssh-rsa \
      "prisoner@$TV_HOST" cat /var/luna/preferences/devmode_enabled 2>/dev/null | tr -d '\r\n')
  fi
  if valid "$t"; then printf '%s\n' "$t" >"$CACHE"; printf '%s' "$t"; return; fi
  t=$(cat "$CACHE" 2>/dev/null)
  valid "$t" && printf '%s' "$t"
}

case "${1:-renew}" in
  status)
    tail -n 5 "$LOG" 2>/dev/null | jq -r '"\(.time)  \(if .ok then "OK " else "ÉCHEC" end)  \(.action)  \(.detail)"'
    t=$(cat "$CACHE" 2>/dev/null); valid "$t" && echo "Temps restant (LG) : $(remaining "$t")" || echo "Pas de jeton en cache."
    ;;
  renew)
    t=$(token) || true
    valid "${t:-}" || fail token "Jeton du mode développeur introuvable (télé éteinte et pas de cache). Lance devmode-renew.sh télé allumée."
    before=$(remaining "$t")
    res=$(curl -sS -m 15 "$LG/ResetDevModeSession.dev?sessionToken=$t") || fail renew "Renouvellement : LG injoignable."
    printf '%s' "$res" | jq -e '.result=="success"' >/dev/null 2>&1 \
      || fail renew "Renouvellement refusé par LG ($res). Session sans doute expirée : rouvre Developer Mode sur la télé."
    after=$(remaining "$t")
    journal true renew "avant $before, après $after"
    echo "Session renouvelée : avant $before, après $after"
    ;;
  *) sed -n 2,16p "$0"; exit 2 ;;
esac
