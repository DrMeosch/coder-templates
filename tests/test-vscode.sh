#!/bin/bash
# vscode.sh with an own home and install folder; a stand-in for the editor and for the download. Prints one line per
# check. Needs python3, curl, flock, choom (Linux).
set -u
script=${1:?path of vscode.sh}
t=$(mktemp -d)
export HOME=$t/home
lib=$t/lib
mkdir -p "$HOME" "$lib" "$t/bin" "$t/release/code-server-new/bin"
trap 'pkill -f "$lib/code-server" 2>/dev/null; rm -rf "$t"' EXIT
fails=0
ok() {
  if [ "$2" = "$3" ]; then echo "ok   $1"; else
    echo "FAIL $1: got '$2', want '$3'"
    fails=1
  fi
}

# The editor: notes how it was started and keeps running
cat >"$t/release/code-server-new/bin/code-server" <<S
#!/bin/bash
echo "\$0 \$* proxy=\${VSCODE_PROXY_URI:-none} port=\${PORT:-none} key=\${VSCODE_KEY:-none} oom=\$(cat /proc/self/oom_score_adj)" >>"$t/started"
exec -a "\$0" sleep 60
S
chmod +x "$t/release/code-server-new/bin/code-server"
tar -C "$t/release" -czf "$t/release.tar.gz" code-server-new
sum=$(sha256sum "$t/release.tar.gz" | cut -d' ' -f1)
: >"$t/started"

# The download is a copy, or fails while $t/offline exists; sudo runs as this user; the editor answers at once
cat >"$t/bin/curl" <<S
#!/bin/bash
case "\$*" in *healthz*) sleep 0.3; exit 0 ;; esac
[ ! -e "$t/offline" ] || exit 6
while [ "\$1" != -o ]; do shift; done
cp "$t/release.tar.gz" "\$2"
S
printf '#!/bin/sh\nexec "$@"\n' >"$t/bin/sudo"
chmod +x "$t/bin/curl" "$t/bin/sudo"
export PATH=$t/bin:$PATH

# copy <version> <checksum>: the script as a template with that version would have it
copy() { sed "s|^version=.*|version=$1|; s|^sha256=.*|sha256=$2|; s|^lib=.*|lib=$lib|" "$script" >"$t/vscode.sh"; }
secret=$(head -c 32 /dev/urandom | base64)
run() { VSCODE_KEY=$secret VSCODE_PROXY_URI=https://x.example.com PORT=1 bash "$t/vscode.sh" 2>&1; }
starts() { wc -l <"$t/started"; }
stop() {
  pkill -f "$lib/code-server"
  while ! flock -n "$HOME/.cache/coder-vscode.lock" true; do sleep 0.1; done
}
data=$HOME/.local/share/code-server
settings=$data/User/settings.json

: >"$t/offline"
copy 1.0.0 "$sum"
out=$(run)
ok "no download: the start goes on" $? 0
ok "and says so" "$(grep -c 'could not be installed' <<<"$out")" 1
ok "and nothing is started" "$(starts)" 0

rm "$t/offline"
copy 1.0.0 0000000000000000000000000000000000000000000000000000000000000000
run >/dev/null
installed() { (cd "$lib" && shopt -s nullglob && echo *); }
ok "another checksum: nothing installed" "$(installed)" ""

copy 1.0.0 "$sum"
out=$(run)
ok "installed and started" "$? $(starts) $out" "0 1 "
line=$(tail -1 "$t/started")
for flag in "--bind-addr 127.0.0.1:13337" "--auth none" --disable-telemetry --disable-update-check; do
  ok "started with $flag" "$(grep -c -- "$flag" <<<"$line")" 1
done
ok "without Coder's proxy address and PORT, killable when memory runs out" "${line#*proxy=}" "none port=none key=none oom=0"
ok "telemetry off in a new settings file" "$(jq -r '."telemetry.telemetryLevel"' "$settings")" off
ok "the key for logins is the given one, for this user only" \
  "$(base64 "$data/serve-web-key-half") $(stat -c %a "$data/serve-web-key-half")" "$secret 600"
ok "git in VS Code uses its own GitHub login, the terminal does not" \
  "$(jq -c '[."git.useIntegratedAskPass", ."github.gitAuthentication", ."git.terminalAuthentication"]' "$data/Machine/settings.json")" \
  "[true,true,false]"
run >/dev/null
ok "a second run starts no second editor" "$(starts)" 1
stop
# As Coder's agent writes it at every start
printf '{\n\t"git.useIntegratedAskPass": false,\n\t"github.gitAuthentication": false\n}' >"$data/Machine/settings.json"
secret=
run >/dev/null
ok "what Coder's agent switched off is on again" \
  "$(jq -c '[."git.useIntegratedAskPass", ."github.gitAuthentication"]' "$data/Machine/settings.json")" "[true,true]"
ok "without a given key the old one stays" "$(stat -c %s "$data/serve-web-key-half")" 32
stop

: >"$t/offline"
copy 2.0.0 "$sum"
out=$(run)
ok "a newer version that cannot be loaded: the old one starts" "$? $(starts) $(readlink "$lib/code-server")" \
  "0 3 code-server-1.0.0"
stop
rm "$t/offline"
run >/dev/null
ok "the newer version at a later start, the old one removed" "$(installed)" "code-server code-server-2.0.0"
ok "and it is the one that runs" "$(starts) $(grep -c "$lib/code-server/bin" <<<"$(tail -1 "$t/started")")" "4 1"
stop

# The person's own settings file: <name> <content> <expected content>
edit() {
  printf '%b' "$2" >"$settings"
  run >/dev/null
  ok "settings: $1" "$(cat "$settings")" "$(printf '%b' "$3")"
}
key='"telemetry.telemetryLevel"'
edit "empty object" '{}\n' "{\n  $key: \"off\"\n}\n"
edit "comments and a trailing comma stay" '// mine\n{\n  "a": "//no {comment}", /* b */\n}\n' \
  "// mine\n{\n  $key: \"off\",\n  \"a\": \"//no {comment}\", /* b */\n}\n"
edit "another level is turned off" "{\n  // was on\n  $key: \"all\"\n}\n" "{\n  // was on\n  $key: \"off\"\n}\n"
edit "the same key deeper or in a comment is not ours" "{\n  // $key: 1\n  \"[x]\": {$key: \"all\"}\n}\n" \
  "{\n  $key: \"off\",\n  // $key: 1\n  \"[x]\": {$key: \"all\"}\n}\n"
edit "only a comment" '// nothing yet' "// nothing yet\n{\n  $key: \"off\"\n}\n"
edit "Windows line ends stay" "{\r\n  $key: \"all\"\r\n}\r\n" "{\r\n  $key: \"off\"\r\n}\r\n"
edit "a broken file is left alone" '{ "a": \n' '{ "a": \n'
edit "a key without its value is left alone" "{$key: , \"a\": 1}\n" "{$key: , \"a\": 1}\n"
edit "also as the last one" "{$key: }\n" "{$key: }\n"
stop
printf '\xff\xfe' >"$settings"
out=$(run)
ok "an unreadable file: said, and the editor starts" \
  "$? $(grep -c 'could not set' <<<"$out") $(flock -n "$HOME/.cache/coder-vscode.lock" true || echo running)" "0 1 running"
stop
echo '{}' >"$t/own.json"
ln -sf "$t/own.json" "$settings"
run >/dev/null
ok "a linked file stays a link" "$([ -L "$settings" ] && jq -r '."telemetry.telemetryLevel"' "$t/own.json")" off
exit $fails
