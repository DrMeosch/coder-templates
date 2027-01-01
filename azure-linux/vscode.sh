#!/bin/bash
# VS Code in the browser (code-server), behind the "VS Code" button. On the machine as /usr/local/bin/coder-vscode;
# Coder's start script runs it beside start.sh, so it uses only what the system image brings. A failure is said in the
# start log and the rest goes on.
set -uo pipefail

version=4.151.0
sha256=91df6a8166151ff511b353a9e6b55eb07ac510c72f22d1ec2b6283e97a3bdd1a
port=13337 # main.tf names it too
lib=/usr/local/lib
data=$HOME/.local/share/code-server
settings=$data/User/settings.json
log=$HOME/.cache/coder-vscode.log
lock=$HOME/.cache/coder-vscode.lock # held as long as the editor runs

# Unpacked aside and then renamed, so that a folder with the version's name is always whole. A stalled download is
# given up after a minute.
download() {
  local file status=1
  file=$(mktemp) &&
    curl -fsSL --retry 3 --connect-timeout 20 --speed-limit 10000 --speed-time 60 -o "$file" \
      "https://github.com/coder/code-server/releases/download/v$version/code-server-$version-linux-amd64.tar.gz" &&
    echo "$sha256  $file" | sha256sum --check --quiet &&
    sudo rm -rf "$lib/code-server.new" &&
    sudo mkdir -p "$lib/code-server.new" &&
    sudo tar -xzf "$file" -C "$lib/code-server.new" --strip-components=1 --no-same-owner &&
    sudo mv -T "$lib/code-server.new" "$lib/code-server-$version" &&
    status=0
  rm -f "$file"
  sudo rm -rf "$lib/code-server.new" # 600 MB of a cut-off unpacking
  return "$status"
}

if [ -d "$lib/code-server-$version" ] || download; then
  sudo ln -sfn "code-server-$version" "$lib/code-server"
else
  echo "VS Code: version $version could not be installed, see above (it comes from github.com). An installed version" \
    "goes on working; the next start of the machine tries again."
fi

# setting <file> <key> <value as JSON>. The file is the person's own and may hold comments, which jq cannot read: only
# this one value is changed.
setting() {
  python3 -I - "$@" <<'P' || echo "VS Code: could not set $2 to $3 in $1"
import os, re, shutil, sys

path = os.path.realpath(sys.argv[1])  # a link to the person's own settings stays a link
key, value = '"%s"' % sys.argv[2], sys.argv[3]
try:
    with open(path, encoding="utf-8", newline="") as file:
        text = file.read()
except FileNotFoundError:
    text = ""

# Strings and comments first, so that nothing inside them counts
pattern = r'"(?:\\.|[^"\\\n])*"|//[^\n]*|/\*.*?\*/|[{}\[\]:,]|[^\s{}\[\]:,"/]+|\S'
tokens = [m for m in re.finditer(pattern, text.lstrip("\ufeff"), re.S) if not m[0].startswith(("//", "/*"))]
start = len(text) - len(text.lstrip("\ufeff"))

if not tokens:
    new = text + ("\n" if text and not text.endswith("\n") else "") + "{\n  %s: %s\n}\n" % (key, value)
else:
    depth, values = 0, []
    for i, token in enumerate(tokens):
        if token[0] in ("{", "["):
            depth += 1
        elif token[0] in ("}", "]"):
            depth -= 1
        elif depth == 1 and token[0] == key and i + 2 < len(tokens) and tokens[i + 1][0] == ":":
            values.append(tokens[i + 2])
    if tokens[0][0] != "{" or tokens[-1][0] != "}" or depth != 0 or any(v[0] in ("{", "[", "}", "]", ",", ":") for v in values):
        sys.exit("not a settings object")
    new = text
    for old in reversed(values):
        new = new[: start + old.start()] + value + new[start + old.end() :]
    if not values:
        at = start + tokens[0].end()
        new = new[:at] + "\n  %s: %s" % (key, value) + ("\n" if tokens[1][0] == "}" else ",") + new[at:]

if new != text:
    os.makedirs(os.path.dirname(path), exist_ok=True)
    # Written beside it first: a full disk must not leave half a file
    if os.path.exists(path):
        shutil.copy2(path, path + ".new")
    with open(path + ".new", "w", encoding="utf-8", newline="") as file:
        file.write(new)
    os.replace(path + ".new", path)
P
}

# Tells extensions that telemetry is off; the editor's own is off by the flags below as well
setting "$settings" telemetry.telemetryLevel '"off"'
# Coder's agent turns the first two off at every start, for a GitHub login of its own: "Push" in VS Code then waits for
# that one without a word, also for a person who is signed in. Not in the terminal: agents run there without asking, and
# would push as the person.
machine=$data/Machine/settings.json
setting "$machine" git.useIntegratedAskPass true
setting "$machine" github.gitAuthentication true
setting "$machine" git.terminalAuthentication false

[ -x "$lib/code-server/bin/code-server" ] || exit 0
mkdir -p "$HOME/.cache"
# This script can run again on a running machine
flock -n "$lock" true || exit 0

# The editor keeps logins (GitHub) in the browser, locked with this key. All machines of a person are under one address
# and so share that store: with a key of its own, each would delete the login made on another. main.tf gives all the same.
key=$data/serve-web-key-half
if [ -n "${VSCODE_KEY:-}" ]; then
  (umask 077 && mkdir -p "${key%/*}" && base64 -d <<<"$VSCODE_KEY" >"$key.new" && mv "$key.new" "$key") ||
    echo "VS Code: could not write $key; a GitHub login may have to be repeated on each machine"
fi

for old in "$lib"/code-server-*; do
  [ "$old" -ef "$lib/code-server" ] || sudo rm -rf "$old"
done

# Coder's VSCODE_PROXY_URI, set when the server has a wildcard address, points to addresses of single ports: without
# it, VS Code previews ports under its own address (/proxy/<port>/). PORT would move the editor.
# The agent's protection against running out of memory is not for the editor and what runs in its terminals (choom).
env -u VSCODE_PROXY_URI -u PORT -u VSCODE_KEY setsid flock -n -o "$lock" choom -n 0 -- "$lib/code-server/bin/code-server" \
  --bind-addr "127.0.0.1:$port" --auth none --disable-telemetry --disable-update-check >"$log" 2>&1 </dev/null &

for _ in $(seq 60); do
  curl -fsS -m 2 -o /dev/null "http://127.0.0.1:$port/healthz" 2>/dev/null && exit 0
  sleep 0.5
done
echo "VS Code: did not answer within 30 seconds, see $log"
