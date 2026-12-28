#!/bin/sh
# A throwaway rex host for nom's hand runs, never your own.
# Usage: tools/throwaway_rex.sh run|start|stop|wait|sock|cli <rex args...>
#   NOM_REX_ROOT  the host's root (default ~/.local/state/nom-rex/a)
#   NOM_REX_TCP=1 also listen on 127.0.0.1:$NOM_REX_TCP_PORT (default any)
#                 with anonymous access
#   NOM_REX_RESTORE=true save sessions under the root and restore them (default false)
# run stays in the foreground; start backgrounds it with its log beside the root.
set -eu
root=${NOM_REX_ROOT:-${XDG_STATE_HOME:-$HOME/.local/state}/nom-rex/a}
sock=$root/run/rex.sock
if [ ${#sock} -ge 108 ]; then echo "throwaway_rex: socket path $sock is too long" >&2; exit 2; fi
for v in $(env | sed -n 's/^\(REX_[A-Za-z0-9_]*\)=.*/\1/p'); do unset "$v"; done
export XDG_RUNTIME_DIR=$root/run XDG_CONFIG_HOME=$root/cfg XDG_STATE_HOME=$root/xstate \
    XDG_CACHE_HOME=$root/cache HOME=$root/home ZDOTDIR=$root/home
cli() {
    for a in "$@"; do
        case $a in -S*|--server*|--autostart*) echo "throwaway_rex: $a is pinned" >&2; exit 2;; esac
    done
    rex --autostart=false -S "unix://$sock" "$@"
}
serve() {
    mkdir -p "$root/run" "$root/cfg/rex" "$root/xstate" "$root/cache" "$root/home" "$root/state"
    printf '%s\n' "PS1='%# '" 'bindkey -e' > "$root/home/.zshrc"
    chmod 700 "$root/run"
    [ -e "$root/cfg/rex/init.lua" ] || : > "$root/cfg/rex/init.lua"
    set -- server run --restore="${NOM_REX_RESTORE:-false}" --state-dir "$root/state" --config "$root/cfg/rex/init.lua" --listen "unix://$sock"
    [ "${NOM_REX_TCP:-0}" = 1 ] && set -- "$@" --extra-listen "127.0.0.1:${NOM_REX_TCP_PORT:-0}" --allow-anonymous
    exec rex "$@"
}
wait_ready() {
    i=0
    until cli api call server.version >/dev/null 2>&1; do
        i=$((i + 1)); [ $i -lt 100 ] || { echo "throwaway_rex: no answer on $sock" >&2; exit 1; }
        sleep 0.1
    done
}
cmd=${1:-}; [ $# -gt 0 ] && shift
case $cmd in
    run) serve ;;
    start) mkdir -p "$root"; serve > "$root.log" 2>&1 & wait_ready; echo "unix://$sock" ;;
    wait) wait_ready ;;
    stop) cli server stop ;;
    sock) echo "unix://$sock" ;;
    cli) cli "$@" ;;
    *) echo "usage: $0 run|start|stop|wait|sock|cli <rex args...>" >&2; exit 2 ;;
esac
