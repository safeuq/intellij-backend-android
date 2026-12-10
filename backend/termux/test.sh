#!/usr/bin/env bash
# Checks how intellij-backend finds the running backend, with a fake IntelliJ launcher, on any
# machine with bash 4+ and jq (no Termux, no IntelliJ). Loads the script's functions and calls them.
#   backend/termux/test.sh
set -euo pipefail

readonly here="$(cd "$(dirname "$0")" && pwd)"
readonly scratch="$(mktemp -d)"
backend_pid=""

cleanup() {
	[[ -z "$backend_pid" ]] || kill "$backend_pid" 2>/dev/null || true
	rm -rf "$scratch"
}
trap cleanup EXIT

export HOME="$scratch/home" PREFIX="$scratch/prefix" INTELLIJ_HOME="$scratch/idea"
export CALLS="$scratch/calls" STATUS_JSON="$scratch/status.json" FAKE_JVM_PID_FILE="$scratch/jvm.pid"
mkdir -p "$HOME/.cache/JetBrains/RemoteDev/active" "$PREFIX/lib/jvm/jbr-25/bin" "$INTELLIJ_HOME/bin" "$scratch/bin"
touch "$PREFIX/lib/jvm/jbr-25/bin/java"
chmod +x "$PREFIX/lib/jvm/jbr-25/bin/java"
# IntelliJ's launcher: logs its arguments, prints a line and then the status JSON, and on stop
# ends the backend (a sleep).
cat >"$INTELLIJ_HOME/bin/remote-dev-server.sh" <<'EOF'
#!/usr/bin/env bash
echo "$*" >>"$CALLS"
case "$1" in
	status) echo "STATUS:"; [[ ! -f "$STATUS_JSON" ]] || jq . "$STATUS_JSON" ;;
	stop) [[ ! -f "$FAKE_JVM_PID_FILE" ]] || kill "$(<"$FAKE_JVM_PID_FILE")" ;;
esac
EOF
# pgrep finds the IntelliJ JVM while the pid file exists.
cat >"$scratch/bin/pgrep" <<'EOF'
#!/usr/bin/env bash
[[ ! -f "$FAKE_JVM_PID_FILE" ]] || cat "$FAKE_JVM_PID_FILE"
EOF
chmod +x "$INTELLIJ_HOME/bin/remote-dev-server.sh" "$scratch/bin/pgrep"
export PATH="$scratch/bin:$PATH"

# The script without its last line (main "$@").
# shellcheck source=intellij-backend
source <(sed '$d' "$here/intellij-backend")
# macOS has no /proc.
process_exists() { kill -0 "$1" 2>/dev/null; }

failures=0
check() {
	local -r name="$1" expected="$2" actual="$3"
	if [[ "$actual" == "$expected" ]]; then
		echo "ok   $name"
	else
		echo "FAIL $name"
		echo "     expected: $expected"
		echo "     actual:   $actual"
		failures=$((failures + 1))
	fi
}
start_fake_backend() {
	sleep 600 &
	backend_pid=$!
	echo "$backend_pid" >"$FAKE_JVM_PID_FILE"
}

check "nothing running" '{"running":false}' "$(command_status --json)"
check "nothing running: launcher not asked" "" "$(cat "$CALLS" 2>/dev/null)"

start_fake_backend
echo '{"appPid":'"$backend_pid"',"unattendedMode":false}' >"$STATUS_JSON"
check "desktop IntelliJ is not a backend" '{"running":false}' "$(command_status --json)"

echo '{"appPid":'"$backend_pid"',"unattendedMode":true,"joinLink":"tcp://127.0.0.1:5999#jt=x"}' >"$STATUS_JSON"
check "no-project backend: status --json" \
	'{"running":true,"project":null,"port":5999,"listenOn":"127.0.0.1","joinLink":"tcp://127.0.0.1:5999#jt=x","controllerConnected":false,"projects":[]}' \
	"$(command_status --json)"
check "no-project backend: link" "tcp://127.0.0.1:5999#jt=x" "$(command_link)"
check "no-project backend: start without a project prints its link" "tcp://127.0.0.1:5999#jt=x" "$(command_start)"
: >"$CALLS"
command_stop 2>/dev/null
check "no-project backend: stop runs IntelliJ's stop with no path" $'status\nstop' "$(cat "$CALLS")"
check "no-project backend: stopped" "1" "$(kill -0 "$backend_pid" 2>/dev/null && echo 0 || echo 1)"
kill "$backend_pid" 2>/dev/null || true
rm -f "$FAKE_JVM_PID_FILE"

# A backend with a project keeps using its status file and passes the project on.
start_fake_backend
echo '{"appPid":'"$backend_pid"',"unattendedMode":true,"joinLink":"tcp://127.0.0.1:5990#jt=y","projects":[{"projectPath":"/p/smoke","controllerConnected":false}]}' >"$STATUS_JSON"
echo '{"joinLink":"tcp://127.0.0.1:5990#jt=old","gatewayLink":"jetbrains-gateway://connect#projectPath=%2Fp%2Fsmoke&x=1"}' \
	>"$HOME/.cache/JetBrains/RemoteDev/active/$backend_pid"
: >"$CALLS"
check "project backend: status --json project" "/p/smoke" "$(command_status --json | jq -r .project)"
check "project backend: launcher asked with the project" "status /p/smoke" "$(cat "$CALLS")"

echo
if [[ $failures -eq 0 ]]; then echo "all passed"; else echo "$failures failed"; exit 1; fi
