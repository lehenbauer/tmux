#!/bin/sh

PATH=/bin:/usr/bin
TERM=screen

[ -z "$TEST_TMUX" ] && TEST_TMUX=$(readlink -f ../tmux)
SOCK="test-ro-sendkeys-$$"
TMUX="$TEST_TMUX -L$SOCK -f/dev/null"
$TMUX kill-server 2>/dev/null

OUT_RO=$(mktemp)
OUT_BYPASS=$(mktemp)
OUT_COPY=$(mktemp)
PIDS=""
cleanup() {
	for p in $PIDS; do
		kill "$p" 2>/dev/null
	done
	$TMUX kill-server 2>/dev/null
	rm -f "$OUT_RO" "$OUT_BYPASS" "$OUT_COPY"
}
trap cleanup 0 1 2 15

$TMUX new-session -d -s s1 "cat" || exit 1
$TMUX new-window -t s1 -n w2 "cat" || exit 1
PANE1=$($TMUX display-message -p -t s1:0 '#{pane_id}') || exit 1
WIN2=$($TMUX display-message -p -t s1:1 '#{window_id}') || exit 1
PANE2=$($TMUX display-message -p -t s1:1 '#{pane_id}') || exit 1

# Case 1: With only a read-only control client attached to s1, a standalone CLI
# send-keys invoked from inside a pane (TMUX_PANE set) must succeed.
(
	echo "refresh-client -f read-only,ignore-size"
	sleep 4
) | $TMUX -C attach-session -t s1 >/dev/null 2>&1 &
PIDS="$PIDS $!"
sleep 0.5

RO_FLAG=$($TMUX list-clients -F '#{client_readonly}' | head -n 1)
[ "$RO_FLAG" = "1" ] || { echo "expected read-only client, got '$RO_FLAG'" >&2; exit 1; }

TMUX_PANE="$PANE1" $TMUX send-keys -t "$WIN2" "HELLO_FROM_CLI" C-m || {
	echo "FAIL: CLI send-keys failed while read-only client attached" >&2
	exit 1
}
sleep 0.3
$TMUX capture-pane -p -t "$PANE2" | grep -q "HELLO_FROM_CLI" || {
	echo "FAIL: expected HELLO_FROM_CLI in target pane $PANE2" >&2
	exit 1
}

# Case 2: A read-only control client running send-keys itself must still fail
# with "client is read-only".
(
	echo "refresh-client -f read-only,ignore-size"
	echo "send-keys -t $PANE2 BLOCKED_RO C-m"
	echo "detach-client"
) | $TMUX -C attach-session -t s1 >"$OUT_RO" 2>&1
grep -q "client is read-only" "$OUT_RO" || {
	echo "FAIL: read-only client send-keys was not rejected" >&2
	cat "$OUT_RO" >&2
	exit 1
}
if $TMUX capture-pane -p -t "$PANE2" | grep -q "BLOCKED_RO"; then
	echo "FAIL: read-only client injected BLOCKED_RO" >&2
	exit 1
fi

# Case 3: A read-only client passing -c <writable-client> must not bypass
# read-only enforcement.
(
	echo "refresh-client -f ignore-size"
	sleep 4
) | $TMUX -C attach-session -t s1 >/dev/null 2>&1 &
PIDS="$PIDS $!"
sleep 0.5

WRITABLE_CLIENT=$($TMUX list-clients -F '#{client_readonly} #{client_name}' | awk '$1 == 0 { print $2; exit }')
[ -n "$WRITABLE_CLIENT" ] || { echo "FAIL: no writable client found" >&2; exit 1; }

(
	echo "refresh-client -f read-only,ignore-size"
	echo "send-keys -c $WRITABLE_CLIENT -t $PANE2 BLOCKED_BYPASS C-m"
	echo "detach-client"
) | $TMUX -C attach-session -t s1 >"$OUT_BYPASS" 2>&1
grep -q "client is read-only" "$OUT_BYPASS" || {
	echo "FAIL: read-only client -c <writable> bypass was not rejected" >&2
	cat "$OUT_BYPASS" >&2
	exit 1
}
if $TMUX capture-pane -p -t "$PANE2" | grep -q "BLOCKED_BYPASS"; then
	echo "FAIL: read-only client bypassed via -c" >&2
	exit 1
fi

# Case 4: A read-only client cannot use -X against another client (-c),
# but can still issue copy-mode send-keys -X commands on itself.
$TMUX copy-mode -t "$PANE2" || exit 1
(
	echo "refresh-client -f read-only,ignore-size"
	echo "send-keys -c $WRITABLE_CLIENT -t $PANE2 -X cancel"
	echo "detach-client"
) | $TMUX -C attach-session -t s1 >"$OUT_COPY" 2>&1
grep -q "client is read-only" "$OUT_COPY" || {
	echo "FAIL: read-only client send-keys -c <writable> -X cancel was not rejected" >&2
	cat "$OUT_COPY" >&2
	exit 1
}

(
	echo "refresh-client -f read-only,ignore-size"
	echo "send-keys -t $PANE2 -X cancel"
	echo "detach-client"
) | $TMUX -C attach-session -t s1 >"$OUT_COPY" 2>&1
if grep -q "client is read-only" "$OUT_COPY"; then
	echo "FAIL: read-only client send-keys -X cancel was rejected" >&2
	cat "$OUT_COPY" >&2
	exit 1
fi
IN_MODE=$($TMUX display-message -p -t "$PANE2" '#{pane_in_mode}')
[ "$IN_MODE" = "0" ] || { echo "FAIL: expected pane out of copy-mode, got '$IN_MODE'" >&2; exit 1; }

exit 0
