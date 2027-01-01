#!/bin/bash
# github-app against a small stand-in for GitHub that checks the signature with the public half of a new key. git is the
# real one, with a system settings file of its own; gh is a stand-in. Prints one line per check.
# Needs python3, openssl, curl, jq, git 2.32 or newer.
set -u
script=$(realpath "${1:?path of github-app}")
t=$(mktemp -d)
mkdir -p "$t/bin" "$t/lib" "$t/home" "$t/stubs" "$t/release/gh_new/bin"
export HOME=$t/home GIT_CONFIG_SYSTEM=$t/gitconfig PATH=$t/stubs:$t/bin:$PATH GIT_TERMINAL_PROMPT=0
unset GITHUB_APP_ID GITHUB_APP_PRIVATE_KEY GH_TOKEN GITHUB_TOKEN GIT_ASKPASS SSH_ASKPASS XDG_CONFIG_HOME
cd "$t" || exit 1 # git must not see the settings of this repository
fails=0
ok() {
  if [ "$2" = "$3" ]; then echo "ok   $1"; else
    echo "FAIL $1: got '$2', want '$3'"
    fails=1
  fi
}

openssl genrsa -out "$t/key.pem" 2048 2>/dev/null
openssl rsa -in "$t/key.pem" -pubout -out "$t/public.pem" 2>/dev/null
python3 - "$t" <<'P' &
import base64, http.server, json, os, subprocess, sys, time
t = sys.argv[1]
logins = []
unpad = lambda s: base64.urlsafe_b64decode(s + "=" * (-len(s) % 4))
def is_app(proof):
    try:
        head, body, signature = proof.split(".")
        open(t + "/signature", "wb").write(unpad(signature))
        good = subprocess.run(["openssl", "dgst", "-sha256", "-verify", t + "/public.pem", "-signature", t + "/signature"],
                              input=f"{head}.{body}".encode(), capture_output=True).returncode == 0
        claims = json.loads(unpad(body))
        return good and claims["iss"] == "12345" and claims["iat"] <= time.time() < claims["exp"] <= claims["iat"] + 600
    except ValueError:
        return False
class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def answer(self, status, body):
        data = json.dumps(body).encode()
        self.send_response(status); self.send_header("Content-Length", str(len(data))); self.end_headers(); self.wfile.write(data)
    def handle_any(self):
        if self.command == "POST" and os.path.exists(t + "/hiccup"):
            os.remove(t + "/hiccup")
            return self.answer(503, {"message": "unavailable"})
        bearer = self.headers["Authorization"].removeprefix("Bearer ")
        # As api.github.com answers for an ID that no App has
        try:
            if json.loads(unpad(bearer.split(".")[1]))["iss"] == "999999": return self.answer(404, {"message": "Integration not found"})
        except (IndexError, ValueError):
            pass
        call = self.command + " " + self.path
        if call == "GET /users/helper%5Bbot%5D" and bearer in logins: return self.answer(200, {"id": 777})
        if not is_app(bearer): return self.answer(401, {"message": "A JSON web token could not be decoded"})
        if call == "GET /app": return self.answer(200, {"slug": "helper", "owner": {"login": "alex"}})
        names = open(t + "/installed").read().split()
        if call == "GET /app/installations?per_page=100":
            return self.answer(200, [{"id": 50 + i, "suspended_at": None} for i in range(len(names))])
        for i, n in enumerate(names):
            if call == f"GET /users/{n}/installation": return self.answer(200, {"id": 50 + i})
            if call == f"POST /app/installations/{50 + i}/access_tokens":
                logins.append(f"login-{len(logins) + 1}-{n}")
                return self.answer(201, {"token": logins[-1]})
        self.answer(404, {"message": "Not Found"})
    do_GET = do_POST = handle_any
s = http.server.ThreadingHTTPServer(("127.0.0.1", 0), H)
open(t + "/port.new", "w").write(str(s.server_port)); os.rename(t + "/port.new", t + "/port"); s.serve_forever()
P
server=$!
trap 'kill $server; rm -rf "$t"' EXIT
until [ -s "$t/port" ]; do sleep 0.1; done
echo alex >"$t/installed"

# The download of gh is a copy, or fails while $t/offline exists; sudo runs as this user
# shellcheck disable=SC2016 # for the stand-in to fill in
printf '#!/bin/bash\necho "gh $* login=${GH_TOKEN:-none}"\n' >"$t/release/gh_new/bin/gh"
chmod +x "$t/release/gh_new/bin/gh"
tar -C "$t/release" -czf "$t/release.tar.gz" gh_new
cat >"$t/stubs/curl" <<S
#!/bin/bash
case "\$*" in *cli/releases*) ;; *) exec $(command -v curl) "\$@" ;; esac
[ ! -e "$t/offline" ] || exit 6
while [ "\$1" != -o ]; do shift; done
cp "$t/release.tar.gz" "\$2"
S
printf '#!/bin/sh\nexec "$@"\n' >"$t/stubs/sudo"
chmod +x "$t/stubs/curl" "$t/stubs/sudo"
sed "s|^api=.*|api=http://127.0.0.1:$(cat "$t/port")|; s|^bin=.*|bin=$t/bin|; s|^lib=.*|lib=$t/lib|
  s|^settings=[^ ]*|settings=$t/github-app.gitconfig|
  s|^gh_sha256=.*|gh_sha256=$(sha256sum "$t/release.tar.gz" | cut -d' ' -f1)|" "$script" >"$t/bin/github-app"
chmod +x "$t/bin/github-app"

# What git gets for an address at GitHub
ask() { printf 'protocol=https\nhost=%s\npath=%s\n\n' "${1:-github.com}" "${2:-}" | git credential fill 2>&1; }
password() { ask "$@" | sed -n 's/^password=//p'; }
said() { grep -c -- "$1" <<<"$out"; }

out=$(github-app setup 2>&1)
ok "without the secrets: nothing happens" "$? '$out' $(find "$t/lib" "$t/gitconfig" -mindepth 1 2>/dev/null | wc -l)" "0 '' 0"

export GITHUB_APP_ID=12345 GITHUB_APP_PRIVATE_KEY
GITHUB_APP_PRIVATE_KEY=$(cat "$t/key.pem")
: >"$t/offline"
out=$(github-app setup 2>&1)
ok "gh cannot be loaded: said, and git works" "$? $(said 'could not be installed') $(password)" "0 1 login-2-alex"
rm "$t/offline"
out=$(github-app setup 2>&1)
ok "set up, and says under which name" "$? $out" "0 GitHub: git and gh work as helper[bot]."
ok "a new login for every call" "$(password) $(password)" "login-4-alex login-5-alex"
ok "git gets a user name with it" "$(ask | grep -c '^username=x-access-token$')" 1
ok "no login for another host" "$(password example.com)" ""
ok "gh has a login too, and its arguments" "$(gh pr create --title 'a b')" "gh pr create --title a b login=login-7-alex"
ok "a login of the person's own stays" "$(GH_TOKEN=own gh x)" "gh x login=own"
git init -q "$t/repo"
git -C "$t/repo" commit -q --allow-empty -m test
ok "commits carry the App's name" "$(git -C "$t/repo" log -1 --format='%an %ae %cn')" \
  "helper[bot] 777+helper[bot]@users.noreply.github.com helper[bot]"
git config --global user.name Alex
ok "a name of the person's own comes first" "$(git config user.name)" Alex
github-app setup >/dev/null 2>&1
ok "a second start adds nothing twice" "$(git config --system --get-all include.path | wc -l)" 1
ok "no key and no login on the disk" "$(grep -rlE 'PRIVATE KEY-----$|login-[0-9]' "$t/home" "$t/gitconfig" \
  "$t/github-app.gitconfig" "$t/lib" | wc -l)" 0

# Other forms of the same key. Newer OpenSSL writes PKCS#8 and GitHub the older PKCS#1, so both are here
pem=$GITHUB_APP_PRIVATE_KEY
for form in "without line breaks:${pem//$'\n'/}" "with spaces for them:${pem//$'\n'/ }" "with \\n for them:${pem//$'\n'/\\n}" \
  "with Windows line ends:${pem//$'\n'/$'\r\n'}" "as PKCS#8:$(openssl pkcs8 -topk8 -nocrypt -in "$t/key.pem")" \
  "as PKCS#1:$(openssl rsa -traditional -in "$t/key.pem" 2>/dev/null)"; do
  GITHUB_APP_PRIVATE_KEY=${form#*:}
  ok "key ${form%%:*}" "$(github-app token 2>&1 | grep -c '^login-')" 1
done
GITHUB_APP_PRIVATE_KEY=$pem

# The installation of the account that owns the repository, also among those of strangers
echo stranger alex acme >"$t/installed"
account() { sed 's/.*login-[0-9]*-//'; }
ok "git: the login of the repository's account" \
  "$(password github.com acme/tool.git | account) $(password github.com alex/x | account)" "acme alex"
git init -q "$t/work"
git -C "$t/work" remote add origin git@github.com:acme/tool.git
for args in "pr list -R acme/tool" "pr list -Rgithub.com/acme/tool" "pr list --repo=https://github.com/acme/tool" \
  "repo clone acme/tool" "pr view https://github.com/acme/tool/pull/1" "api repos/acme/tool/pulls" "api /orgs/acme" \
  "repo list acme" "secret list -o acme" "repo list --limit 5 acme" \
  "pr merge -s -d https://github.com/acme/tool/pull/1" "pr close -d https://github.com/acme/tool/pull/1" \
  "pr view -c https://github.com/acme/tool/pull/1" "pr create -d --repo=acme/tool" "pr create -d -R acme/tool" \
  "pr view -wR acme/tool" "repo create --private -c acme/new" \
  "api https://api.github.com/repos/acme/tool/pulls" "api https://api.github.com/orgs/acme/repos"; do
  # shellcheck disable=SC2086 # the arguments
  ok "gh $args" "$(gh $args | account)" acme
done
ok "gh: a URL in a text names no repository" "$(gh pr create --body 'see https://github.com/acme/tool' | account)" alex
ok "gh: GH_REPO" "$(GH_REPO=acme/tool gh pr list | account)" acme
ok "gh: the repository of the folder" "$(cd "$t/work" && gh pr list | account)" acme
ok "gh: a text that is a link to an account without the App leaves the folder's" \
  "$(cd "$t/work" && gh pr create --title Fix --body https://github.com/cli/x/issues/1 2>/dev/null | account)" acme
for args in "pr comment 3 --body" "pr create --title Fix --body" "issue create -t Fix -b" "release create v1 --notes" \
  "release create v1 -n" "pr merge 3 --subject" "repo edit --description" "repo create new --homepage"; do
  # shellcheck disable=SC2086 # the arguments
  ok "gh: $args with only a link leaves the folder's" \
    "$(cd "$t/work" && gh $args https://github.com/alex/x/pull/1 | account)" acme
done
ok "gh: -R after a switch that takes no text" "$(gh browse -n -R acme/tool | account)" acme
ok "gh: -R comes before a link as text" \
  "$(cd "$t/work" && gh pr create --title Fix --body https://github.com/alex/x/issues/1 -R acme/tool | account)" acme
git -C "$t/work" remote add upstream https://github.com/stranger/tool
ok "gh: upstream before origin" "$(cd "$t/work" && gh pr list | account)" stranger
git -C "$t/work" config remote.origin.gh-resolved base
ok "gh: the repository set as default first" "$(cd "$t/work" && gh pr list | account)" acme
ok "gh outside a repository: the App's own account" "$(gh api user | account)" alex
out=$(ask github.com nobody/x)
ok "git: a missing installation names the account" \
  "$(said 'not installed on the account nobody') $(said 'Username\|terminal prompts')" "1 0"
out=$(gh issue list -R cli/cli 2>"$t/err")
ok "gh: a public repository of an account without the App" "$? ${out%-*-alex}" "0 gh issue list -R cli/cli login=login"
out=$(cat "$t/err")
ok "gh: and says why a private one would fail" "$(said 'not installed on the account cli') $(wc -l <"$t/err")" "1 1"
out=$(gh repo list --limit 100 cli 2>&1 >/dev/null)
ok "gh: every account that may be meant is named" "$(said 'not installed on the account 100 or cli\.')" 1
echo acme >"$t/installed"
out=$(github-app setup 2>&1 && gh api user 2>&1)
ok "only on an organization: set up, and gh outside a repository works" "$? $(account <<<"$out" | tail -n 1) $(wc -l <<<"$out")" \
  "0 acme 2"
: >"$t/installed"
out=$(gh issue list -R cli/cli 2>&1)
ok "no installation at all: gh stops and names the account" "$? $(said 'not installed on the account cli')" "1 1"
echo stranger alex acme >"$t/installed"
: >"$t/hiccup"
ok "a passing error of GitHub leaves one clean login" \
  "$(password | grep -c '^login-[0-9]*-alex$') $(password | wc -l)" "1 1"
echo alex >"$t/installed"

# wrong <what> <part of the message>: setup, git and gh all say why, and git does not go on to ask for a password
wrong() {
  out=$(github-app setup 2>&1)
  ok "$1: the start says so" "$? $(said "$2")" "1 1"
  out=$(ask)
  ok "$1: git says so" "$(said "$2") $(said 'Username\|terminal prompts')" "1 0"
  out=$(gh x 2>&1)
  ok "$1: gh says so" "$? $(said "$2")" "1 1"
}
GITHUB_APP_ID='' wrong "no App ID" "GITHUB_APP_ID is missing"
GITHUB_APP_PRIVATE_KEY='' wrong "no key" "GITHUB_APP_PRIVATE_KEY is missing"
GITHUB_APP_PRIVATE_KEY=SHA256:abc wrong "not a key" "is not a private key"
GITHUB_APP_ID=999 wrong "another App's ID" "GitHub refuses the key: A JSON web token could not be decoded"
GITHUB_APP_ID=999999 wrong "an ID no App has" "GITHUB_APP_ID and GITHUB_APP_PRIVATE_KEY are wrong"
GITHUB_APP_PRIVATE_KEY=$(openssl genrsa 2048 2>/dev/null) wrong "another App's key" "GitHub refuses the key"
: >"$t/installed"
wrong "not installed" "the App is not installed"
echo alex >"$t/installed"
ok "a failed start keeps the App's name" "$(git config --system --includes user.name)" "helper[bot]"

# A newer gh, then the secrets removed
sed -i 's/^gh_version=.*/gh_version=9.0.0/' "$t/bin/github-app"
github-app setup >/dev/null 2>&1
ok "a newer gh takes the place of the old" "$(cd "$t/lib" && echo *)" "gh gh-9.0.0"
unset GITHUB_APP_ID GITHUB_APP_PRIVATE_KEY
ok "secrets gone: gh without a login" "$(gh x)" "gh x login=none"
ok "secrets gone: git gets nothing from here" "$(github-app get </dev/null; echo $?)" 0
github-app setup
ok "and after a start no name either" "$(git config --system --includes user.name)" ""
exit $fails
