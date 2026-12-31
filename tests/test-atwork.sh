#!/bin/bash
# atwork against a small stand-in for Coder; short times. Prints one line per check.
set -u; atwork=${1:?path of atwork}; t=$(mktemp -d); export CODER_AGENT_TOKEN=synthetic ATWORK_POLL=0.2 ATWORK_EVERY=1
python3 - "$t" <<'P' &
import http.server, sys, json
class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def do_PATCH(self):
        b = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        assert self.path == "/api/v2/workspaceagents/me/app-status" and self.headers["Coder-Session-Token"] == "synthetic" and b["app_slug"] == "work"
        open(sys.argv[1] + "/log", "a").write(b["state"] + "\n"); self.send_response(200); self.send_header("Content-Length", "0"); self.end_headers()
s = http.server.ThreadingHTTPServer(("127.0.0.1", 0), H); open(sys.argv[1] + "/port", "w").write(str(s.server_port)); s.serve_forever()
P
server=$!; trap 'kill $server' EXIT; until [ -s "$t/port" ]; do sleep 0.1; done
port=$(cat "$t/port"); export CODER_AGENT_URL=http://127.0.0.1:$port/
ok() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: got '$2', want '$3'"; fails=1; fi; }; fails=0
"$atwork" bash -c 'sleep 2.6; exit 7'; ok "exit code of the command" $? 7
sleep 0.8; ok "ends with idle" "$(tail -1 "$t/log")" idle; ok "reported again while running" "$([ "$(grep -c working "$t/log")" -ge 3 ] && echo yes)" yes
n=$(wc -l <"$t/log"); sleep 1.5; ok "silent afterwards" "$(wc -l <"$t/log")" "$n"
"$atwork" sleep 30 & sleep 0.5; kill $!; wait $! 2>/dev/null; ok "a signal reaches the command" $? 143
sleep 0.8; ok "idle after a killed command" "$(tail -1 "$t/log")" idle
# A closed terminal or a stop of the chat's process signals the whole process group. A command that carries on must
# still be reported: the machine would otherwise be switched off while it works.
for signal in HUP INT TERM; do
  : >"$t/log"
  setsid "$atwork" bash -c "trap '' $signal; sleep 2" & sleep 0.5; kill -s $signal -- -$!; wait $! 2>/dev/null; sleep 0.8
  ok "still reported after $signal to the group" "$(tail -1 "$t/log")" idle
done
# A command can end up as another user's process, which the reporter may not signal. atwork runs here as this user with
# only the right to change the user, and the command takes that way out. Needs sudo without a password.
: >"$t/log"
sudo -n --preserve-env=CODER_AGENT_URL,CODER_AGENT_TOKEN,ATWORK_POLL,ATWORK_EVERY \
  setpriv --reuid="$(id -u)" --regid="$(id -g)" --clear-groups --inh-caps=+setuid --ambient-caps=+setuid \
  "$atwork" setpriv --reuid=65534 sleep 2 &
sleep 1; ok "another user's command still runs: not idle" "$(tail -1 "$t/log")" working
wait $!; ok "another user's command ran" $? 0; sleep 0.8; ok "idle after another user's command" "$(tail -1 "$t/log")" idle
ok "output and arguments" "$("$atwork" printf '%s|' 'a b' c)" 'a b|c|'
ok "Coder unreachable: warns, runs" "$(CODER_AGENT_URL=http://127.0.0.1:1 "$atwork" echo "done" 2>&1 | grep -c -e '^done$' -e 'did not take')" 2
"$atwork" 2>/dev/null; ok "no command" $? 2
exit $fails
