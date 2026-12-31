---
display_name: Azure Linux
description: One Linux machine per person at Azure that keeps its disk, with Docker and coding agents
tags: [azure, vm, linux, agents]
---

# azure-linux

One Ubuntu 24.04 machine per person at Azure, with administrator rights (`sudo` without a password), Docker, and three
coding agents: Codex, Claude Code and Pi.

## What a machine does

- **Sizes:** small (2 processors, 16 GB), medium (4, 32 GB), large (8, 32 GB). Changeable later; the machine restarts.
- **Disk:** 128 GB (Standard SSD). A stop releases the machine (deallocate): computing is not billed, the disk and the
  public address are. Programs, Docker images and files are there again at the next start.
- **Newer template versions** never replace an existing machine: its system image, disk, name, user, subnet and
  first-boot script stay as created. Size and tags follow the template, and `start.sh` runs at every start, so new tools and
  settings reach old machines too.
- **Name:** a machine must be called `linux`, so each person has at most one.
- **Delete** removes the machine, its disk, network card and public address. Work that was not uploaded is gone.

## Long jobs: `atwork`

Coder stops an idle machine. It does not see a job that nobody is connected to, so start such a job with `atwork`:

```sh
atwork codex exec "..."   # or: atwork claude -p "...", atwork pi -p "...", or any other command
```

While the command runs, the machine reports "working" to Coder and is not stopped. The idle time starts again after
the last report. The command keeps its own output, signals and exit code.

## What your installation needs

**Coder** 2.40.4 or newer (the template needs Terraform 1.14 or newer, which Coder brings along).

- The Coder server has an Azure login in its environment: `ARM_CLIENT_ID`, `ARM_CLIENT_SECRET`, `ARM_TENANT_ID`,
  `ARM_SUBSCRIPTION_ID`.
- The Coder server can get the providers `coder/coder` and `hashicorp/azurerm` from registry.terraform.io or from a
  mirror of yours.
- The machines can reach Coder's access URL.

**Azure**

- A resource group for the machines. The login needs the role "Virtual Machine Contributor" on it, and the right to
  create and delete public IP addresses (`Microsoft.Network/publicIPAddresses/write` and `/delete`). It needs nothing
  outside the group.
- A subnet for the machines. Each machine gets its own Standard public address as its way to the internet. **Put a
  network security group on the subnet:** its rules are what keeps others out and what the machines can reach. The
  template creates none.

**A model gateway and a search server** for the agents:

- `gateway_url`: serves the OpenAI Responses API under `/v1` and the Anthropic Messages API, with these model names:
  `gpt-6.3-astra`, `claude-opus-5-6`, `claude-sonnet-5-6`, `claude-haiku-5-5` (for example a LiteLLM proxy). Other
  names: change them in `start.sh`.
- `bql_url`: an MCP server over streamable HTTP at `<bql_url>/mcp` that takes a bearer token. The agents use it for
  web search and reading pages.

**Each person** stores two [user secrets](https://coder.com/docs) in Coder (account settings, Secrets), with these
environment variable names: `LITELLM_API_KEY` (the person's gateway key) and `BQL_TOKEN` (the person's token of the
search server). They arrive on the person's own machine only, and no file there holds them. Without them the machine
starts, and the start log says what is missing.

## Variables

| Variable | Value |
|---|---|
| `resource_group` | resource group of the machines |
| `location` | its region |
| `subnet_id` | full id of the subnet |
| `gateway_url` | `https://llm.example.com`, without a slash at the end |
| `bql_url` | `https://search.example.com`, without a slash at the end |

## Push

From a copy of this repository:

```sh
coder templates push azure-linux -d azure-linux \
  --variable resource_group=... --variable location=... --variable subnet_id=... \
  --variable gateway_url=https://llm.example.com --variable bql_url=https://search.example.com
coder templates edit azure-linux --default-ttl 2h --activity-bump 2h
```

`--variables-file <file>` takes the same values from a file. The second command is the idle rule: a machine is stopped
2 hours after the last use. A person can change this for the own machine in Coder (only Coder's paid edition can
forbid that).

## Optional: a switch-off that Azure enforces

Each start writes the tag `off-at` on the machine: the time of day (UTC, `HHMM`) 23 hours later. Nothing in this
template acts on it. An Azure Policy of yours can turn it into a daily shutdown schedule
(`Microsoft.DevTestLab/schedules`, named `shutdown-computevm-<machine name>`), which also works when Coder is down.
Coder does not learn of such a switch-off; a normal "start" brings the machine back. The schedule is not part of the
template's state, so deleting a machine may leave it behind.

## Notes

- `unused.pub`: Azure insists on an SSH key for a new machine. The private half of this one was thrown away, and the
  first boot removes the key from the machine. You can put a key of your own there instead.
- Node.js and the agents are installed in fixed versions, listed at the top of `start.sh`. The first start of a new
  machine takes several minutes; commands from Coder's chat tools wait for it.
- The agents run without asking before they act. That is the purpose of an own machine; give it no more network access
  than you would give them.
