#!/bin/bash
# Runs as "coder" at every start of the machine; commands from the chat wait for it. Installs what is missing and
# writes the settings of the three agents. GATEWAY_URL and BQL_URL come from main.tf, LITELLM_API_KEY, BQL_TOKEN and
# the two of github-app from the person's secrets in Coder.
set -euo pipefail

node=v24.24.0
node_sha256=e18f625c59096773a08eabc889e41a9b44a265478ca3ad36441b66f8216dde17
agents="@openai/codex@0.180.0 @anthropic-ai/claude-code@2.1.358 @earendil-works/pi-coding-agent@1.12.0"
packages="docker.io docker-buildx docker-compose-v2 git jq build-essential python3-venv ripgrep unzip xz-utils"

# The installs below are the only part that needs the internet. If one fails, the start log in Coder says what to do
trap 'echo "SETUP FAILED: an install did not finish, see above. It needs a way to the internet (Ubuntu, nodejs.org, npm): if this machine has none, ask your Coder administrator for one (the network, or the template setting public_ip). Then restart the machine." >&2' ERR

# A stop can cut any install short, so each step notes that it is done only after it has finished
if [ "$(cat /usr/local/share/coder-packages 2>/dev/null)" != "$packages" ]; then
  # Finishes an interrupted run. If another one holds the lock, apt-get below waits for it
  sudo dpkg --configure -a || true
  apt=(sudo DEBIAN_FRONTEND=noninteractive apt-get -qq -o DPkg::Lock::Timeout=600)
  "${apt[@]}" update
  # shellcheck disable=SC2086 # a list of words
  "${apt[@]}" install $packages
  echo "$packages" | sudo tee /usr/local/share/coder-packages >/dev/null
fi

if [ "$(cat /usr/local/share/coder-node 2>/dev/null)" != "$node" ]; then
  file=$(mktemp)
  curl -fsSL --retry 5 -o "$file" "https://nodejs.org/dist/$node/node-$node-linux-x64.tar.xz"
  echo "$node_sha256  $file" | sha256sum --check --quiet
  # Unpacking over an older npm would leave a mix of both
  sudo rm -rf /usr/local/lib/node_modules/npm /usr/local/include/node
  sudo tar -xJf "$file" -C /usr/local --strip-components=1 --no-same-owner
  rm "$file"
  echo "$node" | sudo tee /usr/local/share/coder-node >/dev/null
fi

if [ "$(cat /usr/local/share/coder-agents 2>/dev/null)" != "$agents" ]; then
  # npm cannot replace a package while the folder of a cut-off replacement is still there
  sudo rm -rf /usr/local/lib/node_modules/{@openai/.codex-*,@anthropic-ai/.claude-code-*,@earendil-works/.pi-coding-agent-*}
  # shellcheck disable=SC2086
  sudo /usr/local/bin/npm install --global --no-fund --no-audit $agents
  echo "$agents" | sudo tee /usr/local/share/coder-agents >/dev/null
fi
trap - ERR

# Codex. System files, so ~/.codex stays the person's own. The rule is needed because Codex refuses "rm -f" when it
# may not ask, even with full access.
sudo mkdir -p /etc/codex/rules
sudo tee /etc/codex/config.toml >/dev/null <<S
model = "gpt-6.3-astra"
model_provider = "gateway"
approval_policy = "never"
sandbox_mode = "danger-full-access"
check_for_update_on_startup = false

[model_providers.gateway]
name = "Model gateway"
base_url = "$GATEWAY_URL/v1"
env_key = "LITELLM_API_KEY"
wire_api = "responses"

[mcp_servers.bql]
url = "$BQL_URL/mcp"
bearer_token_env_var = "BQL_TOKEN"
tool_timeout_sec = 600
S
sudo tee /etc/codex/rules/default.rules >/dev/null <<'S'
prefix_rule(pattern = ["rm"], decision = "allow")
prefix_rule(pattern = ["sudo", "rm"], decision = "allow")
S

# Claude Code
sudo mkdir -p /etc/claude-code
sudo tee /etc/claude-code/managed-settings.json >/dev/null <<S
{
  "apiKeyHelper": "printenv LITELLM_API_KEY",
  "model": "claude-opus-5-6",
  "permissions": { "defaultMode": "bypassPermissions" },
  "skipDangerousModePermissionPrompt": true,
  "env": {
    "ANTHROPIC_BASE_URL": "$GATEWAY_URL",
    "ANTHROPIC_DEFAULT_OPUS_MODEL": "claude-opus-5-6",
    "ANTHROPIC_DEFAULT_SONNET_MODEL": "claude-sonnet-5-6",
    "ANTHROPIC_DEFAULT_HAIKU_MODEL": "claude-haiku-5-5",
    "DISABLE_AUTOUPDATER": "1"
  }
}
S

# merge <file> <jq program>: changes our keys in a file that is otherwise the person's own
merge() {
  mkdir -p "$(dirname "$1")"
  [ -s "$1" ] || echo '{}' >"$1"
  local file new
  file=$(readlink -f "$1") # a link to the person's own settings stays a link
  new=$(jq "$2" "$file")
  # Written beside it first: a full disk must not leave half a file
  cp -p "$file" "$file.new"
  printf '%s\n' "$new" >"$file.new"
  mv "$file.new" "$file"
}
# shellcheck disable=SC2016 # the agents fill in the variables, so no key gets into a file
{
  merge ~/.claude.json '.mcpServers.bql = {type: "http", url: (env.BQL_URL + "/mcp"),
    headers: {Authorization: "Bearer ${BQL_TOKEN}"}}'
  merge ~/.pi/agent/mcp.json '.mcpServers.bql = {url: (env.BQL_URL + "/mcp"), timeout: 600,
    headers: {Authorization: "Bearer ${BQL_TOKEN}"}, description: "Web search, reading web pages, news"}'
  merge ~/.pi/agent/models.json '.providers.gateway = {name: "Model gateway", apiKey: "$LITELLM_API_KEY", models: [
    {id: "claude-opus-5-6", api: "anthropic-messages", baseUrl: env.GATEWAY_URL},
    {id: "claude-sonnet-5-6", api: "anthropic-messages", baseUrl: env.GATEWAY_URL},
    {id: "gpt-6.3-astra", api: "openai-responses", baseUrl: (env.GATEWAY_URL + "/v1")}
    ] | map({reasoning: true, input: ["text", "image"], contextWindow: 200000, maxTokens: 32000} + .)}'
  merge ~/.pi/agent/settings.json '{defaultProvider: "gateway", defaultModel: "claude-opus-5-6",
    defaultProjectTrust: "always"} + .'
}

for name in LITELLM_API_KEY BQL_TOKEN; do
  [ -n "${!name:-}" ] || echo "MISSING: add the secret $name in Coder (account settings, Secrets), then restart the machine."
done

/usr/local/bin/github-app setup || echo "GitHub does not work yet, see above. The rest of the machine does."
