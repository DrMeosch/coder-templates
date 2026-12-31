#!/bin/bash
# The whole life of an azure-linux machine with the real Terraform and providers against a fake Azure: create, stop,
# start with another size, a newer template, delete. Also the public address switched on and off, and two machines of
# one person side by side. The environment is what Coder gives to Terraform.
# Needs terraform, python3, openssl, curl, jq. With TF_PLUGIN_DIR set, providers come from there instead of the
# registry (their checksums may then differ from the lock file, so it is left out).
# lifecycle.sh [life|address|several]: only this part; without it all three at the same time, on three ports.
set -euo pipefail

port=${FAKE_AZURE_PORT:-8443}
part=${1:-}
if [ -z "$part" ]; then
  parts=()
  for part in life address several; do
    FAKE_AZURE_PORT=$((port + ${#parts[@]})) bash "$0" "$part" &
    parts+=($!)
  done
  failed=0
  for part in "${parts[@]}"; do wait "$part" || failed=1; done
  exit "$failed"
fi

repo=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
server=
trap '[ -z "$server" ] || kill "$server"; rm -rf "$work"' EXIT

fail() {
  echo "FAIL $*" >&2
  exit 1
}
ok() { echo "ok   $*"; }

openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj /CN=localhost -addext 'subjectAltName=DNS:localhost' \
  -keyout "$work/key.pem" -out "$work/cert.pem" 2>/dev/null
python3 "$repo/tests/fake_azure.py" "$port" "$work/cert.pem" "$work/key.pem" &
server=$!
for _ in $(seq 50); do
  curl -fsS --cacert "$work/cert.pem" "https://localhost:$port/_store" >/dev/null 2>&1 && break
  sleep 0.2
done

store() { curl -fsS --cacert "$work/cert.pem" "https://localhost:$port/_store"; }
machine() { store | jq -r ".objects | to_entries[] | select(.key | contains(\"/virtualmachines/\")) | .value | $1"; }
power() { store | jq -r '.power | to_entries[].value'; }
addresses() { store | jq '[.objects | keys[] | select(contains("/publicipaddresses/"))] | length'; }
card_address() { store | jq -r '.objects | to_entries[] | select(.key | contains("/networkinterfaces/")) |
  .value.properties.ipConfigurations[0].properties.publicIPAddress.id // "none"'; }

# A login and ids that exist nowhere
export SSL_CERT_FILE="$work/cert.pem" ARM_METADATA_HOSTNAME="localhost:$port"
export ARM_CLIENT_ID=test ARM_CLIENT_SECRET=test
export ARM_TENANT_ID=00000000-0000-0000-0000-000000000000 ARM_SUBSCRIPTION_ID=00000000-0000-0000-0000-000000000000
export TF_VAR_resource_group=machines TF_VAR_location=westeurope
export TF_VAR_subnet_id="/subscriptions/$ARM_SUBSCRIPTION_ID/resourceGroups/machines/providers/Microsoft.Network/virtualNetworks/net/subnets/machines"
export TF_VAR_gateway_url=https://llm.example.com TF_VAR_bql_url=https://search.example.com

export CODER_AGENT_URL=https://coder.example.com/
export CODER_WORKSPACE_ID=11111111-2222-3333-4444-555555555555 CODER_WORKSPACE_NAME=linux
export CODER_WORKSPACE_OWNER=alex CODER_WORKSPACE_TEMPLATE_ID=66666666-7777-8888-9999-000000000000
parameter="CODER_PARAMETER_$(printf size | sha256sum | cut -d' ' -f1)"

cp -r "$repo/azure-linux" "$work/template"
cd "$work/template"
if [ -n "${TF_PLUGIN_DIR:-}" ]; then
  rm .terraform.lock.hcl
  terraform init -input=false -no-color -plugin-dir="$TF_PLUGIN_DIR" >"$work/init.log" || fail "init: $(cat "$work/init.log")"
else
  terraform init -input=false -no-color -lockfile=readonly >"$work/init.log" || fail "init: $(cat "$work/init.log")"
fi
terraform validate -no-color >/dev/null
ok "init and validate"

# build <start|stop> <size>: what one build in Coder does
build() {
  env "CODER_WORKSPACE_TRANSITION=$1" "$parameter=$2" \
    terraform apply -input=false -auto-approve -no-color >"$work/apply.log" 2>&1 || fail "$1: $(cat "$work/apply.log")"
}

delete() {
  CODER_WORKSPACE_TRANSITION=destroy terraform destroy -input=false -auto-approve -no-color >"$work/apply.log" 2>&1 ||
    fail "delete: $(cat "$work/apply.log")"
}

if [ "$part" = several ]; then
  # Two machines of one person, the second with a name as Coder suggests them. Each has a state of its own in Coder
  first=$CODER_WORKSPACE_ID
  second=99999999-2222-3333-4444-555555555555
  export TF_VAR_public_ip=true
  cp -r "$work/template" "$work/second"
  build start Standard_E2as_v5
  cd "$work/second"
  export CODER_WORKSPACE_ID=$second CODER_WORKSPACE_NAME=Teal-Lynx-42
  build start Standard_D8as_v5
  hosts=$(store | jq -r '[.objects[].properties.osProfile.computerName // empty] | sort | join(" ")')
  [ "$hosts" = "alex-linux alex-teal-lynx-42" ] || fail "host names of two machines: $hosts"
  [ "$(addresses)" = 2 ] || fail "two machines have $(addresses) public addresses"
  ok "a second machine with another name: its own host name and address"

  build stop Standard_D8as_v5
  [ "$(store | jq -r --arg id "$first" '.power | to_entries[] | select(.key | endswith($id)) | .value')" = running ] ||
    fail "a stop of the second machine reached the first"
  ok "a stop of one leaves the other running"

  cd "$work/template"
  CODER_WORKSPACE_ID=$first CODER_WORKSPACE_NAME=linux delete
  # Machine, disk, network card and address of the second
  left=$(store | jq -r --arg id "$second" '.objects | keys | map(contains($id)) | "\(length) \(all)"')
  [ "$left" = "4 true" ] || fail "after deleting the first machine: $(store | jq -r '.objects | keys | join(" ")')"
  ok "deleting one leaves the other whole"
  exit 0
fi

if [ "$part" = address ]; then
  build start Standard_E2as_v5
  id=$(machine .properties.vmId)
  [ "$(addresses) $(card_address)" = "0 none" ] || fail "a public address without the setting"
  ok "no public address unless asked for"

  export TF_VAR_public_ip=true
  build start Standard_E2as_v5
  [[ $(addresses) = 1 && $(card_address) != none ]] || fail "switched on: no public address on the card"
  [ "$(machine .properties.vmId)" = "$id" ] || fail "switching the address on replaced the machine"
  ok "public address switched on: same machine"

  export TF_VAR_public_ip=false
  build start Standard_E2as_v5
  [ "$(addresses) $(card_address)" = "0 none" ] || fail "switched off: the public address is still there"
  [ "$(machine .properties.vmId)" = "$id" ] || fail "switching the address off replaced the machine"
  ok "public address switched off: same machine"

  TF_VAR_public_ip=true TF_VAR_location=northeurope build start Standard_E2as_v5
  region=$(store | jq -r '[.objects | to_entries[] | select(.key | contains("/publicipaddresses/")) | .value.location] | join(" ")')
  [ "$region" = westeurope ] || fail "address of a machine in westeurope created in: $region"
  [ "$(machine .properties.vmId)" = "$id" ] || fail "an address after a move replaced the machine"
  ok "public address after a move: in the machine's region"
  exit 0
fi

# How Coder tries out a pushed template
CODER_WORKSPACE_NAME=default CODER_WORKSPACE_TEMPLATE_ID='' CODER_WORKSPACE_TRANSITION=start \
  terraform plan -input=false -no-color >"$work/plan.log" 2>&1 || fail "template push: $(cat "$work/plan.log")"
ok "a template push passes"
# The longest names that Coder allows
owner=$(printf 'A%.0s' {1..32})
CODER_WORKSPACE_NAME=$(printf '7%.0s' {1..29})-77 CODER_WORKSPACE_OWNER=$owner CODER_WORKSPACE_TRANSITION=start \
  terraform plan -input=false -no-color -out="$work/long.plan" >"$work/plan.log" 2>&1 || fail "long names: $(cat "$work/plan.log")"
host=$(terraform show -json "$work/long.plan" |
  jq -r '.resource_changes[] | select(.address == "azurerm_linux_virtual_machine.machine") | .change.after.computer_name')
[ "$host" = "${owner,,}-$(printf '7%.0s' {1..29})" ] || fail "host name from long names: $host"
ok "the longest names give a valid host name"
# Those names are too long for VS Code's address: the machine's page has to say so. The server's proxy relies on the rest
note=$(terraform show -json "$work/long.plan" |
  jq -r '.resource_changes[] | select(.address == "coder_metadata.machine") | [.change.after.item[].key] | join(" ")')
[ "$note" = "Public IP VS Code" ] || fail "page of a machine with long names: $note"
app=$(terraform show -json "$work/long.plan" |
  jq -r '.resource_changes[] | select(.address == "coder_app.code") | .change.after | "\(.slug) \(.share) \(.subdomain)"')
[ "$app" = "code owner true" ] || fail "VS Code app: $app"
ok "VS Code: own address, owner only, a note for too long names"

export TF_VAR_public_ip=true # the machine is deleted with its address
build start Standard_E2as_v5
[ "$(power)" = running ] || fail "create: machine is $(power)"
id=$(machine .properties.vmId)
# 23 hours after this start, give or take the minute that the build takes
off_at=$(machine '.tags["off-at"]')
for ago in 60 61 62; do [ "$off_at" = "$(date -u -d "$ago minutes ago" +%H%M)" ] && off_at=right; done
[ "$off_at" = right ] || fail "off-at is $off_at at $(date -u +%H%M)"
ok "create: running, off-at set"

build stop Standard_E2as_v5
[ "$(power)" = deallocated ] || fail "stop: machine is $(power)"
[ "$(machine .properties.vmId)" = "$id" ] || fail "stop replaced the machine"
ok "stop: released, machine kept"

build start Standard_E4as_v5
[ "$(power)" = running ] || fail "start: machine is $(power)"
[ "$(machine .properties.hardwareProfile.vmSize)" = Standard_E4as_v5 ] || fail "size did not change"
[ "$(machine .properties.vmId)" = "$id" ] || fail "a change of size replaced the machine"
ok "start with another size: same machine"

# A newer template, and an installation that moved its settings: everything that would make Azure's provider replace
# the machine
sed -i 's/sku       = "server"/sku       = "minimal"/; s/disk_size_gb         = 128/disk_size_gb         = 256/; s/computer_name         = local.host_name/computer_name         = "other"/; s/admin_username = "azadmin"/admin_username = "other"/; s/username   = "azadmin"/username   = "other"/; s/name = "coder-\${/name = "new-${/' main.tf
[ "$(grep -cE '"minimal"|= 256|"other"|"new-\$' main.tf)" = 6 ] || fail "the changed template is not the one meant"
echo '# newer' >>first-boot.sh.tftpl
TF_VAR_location=northeurope TF_VAR_resource_group=elsewhere TF_VAR_subnet_id="${TF_VAR_subnet_id/\/net\//\/other-net\/}" CODER_WORKSPACE_TRANSITION=start \
  terraform plan -input=false -no-color -out="$work/newer.plan" >"$work/plan.log" 2>&1 || fail "newer template: $(cat "$work/plan.log")"
removed=$(terraform show -json "$work/newer.plan" |
  jq -r '[.resource_changes[] | select(.change.actions | index("delete")) | .address] | join(" ")')
[ -z "$removed" ] || fail "a newer template would delete: $removed"
ok "a newer template replaces nothing"
card=$(terraform show -json "$work/newer.plan" |
  jq -r '.resource_changes[] | select(.address == "azurerm_network_interface.machine") | .change.actions | join(" ")')
[ "$card" = no-op ] || fail "another subnet would change the network card: $card"
ok "another subnet leaves the network card alone"
cp "$repo/azure-linux/main.tf" "$repo/azure-linux/first-boot.sh.tftpl" .

delete
left=$(store | jq -r '.objects | keys | join(" ")')
[ -z "$left" ] || fail "delete left: $left"
ok "delete: nothing left"
