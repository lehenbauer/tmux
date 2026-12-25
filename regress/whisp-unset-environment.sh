#!/bin/sh
# An invalid name must never cause a partial sweep.
set -eu
binary=${TEST_TMUX:-../tmux}
tmp=$(mktemp -d)
tm() {
	"$binary" -S "$tmp/socket" -f /dev/null "$@"
}
cleanup() {
	tm kill-server 2>/dev/null || :
	rm -f "$tmp/socket" "$tmp/child"
	rmdir "$tmp"
}
trap cleanup EXIT
tm new-session -d -s main 'sleep 60'
tm new-session -d -s main2 'sleep 60'
[ "$(tm display-message -p '#{whisp_tmux_protocol_version}')" -ge 11 ]

seed() {
	tm set-environment "$@" WHISP_DROP private
	tm set-environment "$@" -h HIDDEN_DROP hidden
	tm set-environment "$@" KEEP preserved
}
check() {
	[ "$(tm show-environment "$@" KEEP)" = KEEP=preserved ]
	if tm show-environment "$@" WHISP_DROP >/dev/null 2>&1 ||
	    tm show-environment "$@" -h HIDDEN_DROP >/dev/null 2>&1; then
		exit 1
	fi
}
seed -g
seed -t =main
seed -t =main2
for invalid in '' 'bad=value'; do
	if tm whisp-unset-environment WHISP_DROP "$invalid" 2>/dev/null; then
		exit 1
	fi
	[ "$(tm show-environment -g WHISP_DROP)" = WHISP_DROP=private ]
	[ "$(tm show-environment -t =main WHISP_DROP)" = WHISP_DROP=private ]
done
sweep() {
	tm whisp-unset-environment -- WHISP_DROP HIDDEN_DROP MISSING WHISP_DROP
}
[ "$(sweep)" = 2 ]
check -g
check -t =main
check -t =main2
tm new-session -d -s later 'sleep 60'
seed -t =later
seed -g
[ "$(sweep)" = 3 ]
check -g
check -t =later
tm new-window -d -t later: /bin/sh -c \
    'test -z "${WHISP_DROP+x}" && test "$KEEP" = preserved && test -n "$TMUX_PANE" && touch "$1"' sh "$tmp/child"
i=0
while [ ! -f "$tmp/child" ]; do
	i=$((i + 1))
	[ "$i" -lt 50 ]
	sleep 0.02
done
