---
display_name: Azure Linux
description: A Linux machine at Azure that keeps its disk, with Docker, coding agents and VS Code in the browser
tags: [azure, vm, linux, agents]
---

# azure-linux

Ubuntu 24.04 machines at Azure, one or several per person, with administrator rights (`sudo` without a password),
Docker, three coding agents (Codex, Claude Code and Pi) and VS Code in the browser.

## What a machine does

- **Sizes:** small (2 processors, 16 GB), medium (4, 32 GB), large (8, 32 GB). Changeable later; the machine restarts.
- **Disk:** 128 GB (Standard SSD). A stop releases the machine (deallocate): computing is not billed, the disk (and a
  public IP, if the machine has one) is. Programs, Docker images and files are there again at the next start.
- **Newer template versions** never replace an existing machine: its system image, disk, name, user, subnet and
  first-boot script stay as created. Size and tags follow the template, and `start.sh` and `vscode.sh` run at every start,
  so new tools and settings reach old machines too, once they are updated to the new version (**Update** in Coder).
- **Name and number:** any name that Coder accepts, and as many machines per person as they create. Each has its own
  disk, size and idle time. The template sets no limit; the processor quota of your Azure subscription does, and every
  machine costs its disk even while it is stopped.
- **Host name:** `<user>-<machine>` in Coder's names at the creation, for example `alex-api`. It stays when one of them
  changes; a machine from an older version of this template keeps `linux`.
- **Public IP:** none by default; see [The way to the internet](#the-way-to-the-internet).
- **Delete** removes the machine, its disk, network card and public IP. Work that was not uploaded is gone.

## VS Code in the browser

The button **VS Code** on a machine's page opens the machine's home folder in a new tab, with its terminal and the
agents in it. The editor is [code-server](https://github.com/coder/code-server); extensions come from
[open-vsx.org](https://open-vsx.org), not from Microsoft's store.

Coder's own button "VS Code Desktop", which opens an editor installed on your computer, is off; to turn it on again, set
`vscode = true` in `display_apps` of `coder_agent` in `main.tf` and push the template.

- **Sign-in** is the Coder login; there is no second password.
- **Only the owner** of a machine gets in; other people and Coder's administrators do not. An administrator can still
  open the machine's terminal, unless the server forbids that (see
  [What your installation needs](#what-your-installation-needs)).
- **Previews:** a web page that runs on the machine opens from the tab "Ports", under VS Code's own address, for the
  same person.
- **Trust what runs on your machine:** VS Code and its previews are served under Coder's own address, not an address
  of their own. So a web page from the machine, for example a preview, runs with your Coder login: it can act in Coder
  as you, up to creating an API token for your whole account. A bad package or a misled agent that serves such a page
  could take over your login, and with an administrator's login the server. The same goes for your GitHub login, once
  you are signed in to GitHub in VS Code. The template adds no protection against this.
- **Telemetry is off** in the editor and its built-in extensions, and other extensions are told so
  (`telemetry.telemetryLevel`, set back to `off` at every start). That is not "no connection at all": the editor asks
  open-vsx.org when you look for extensions, and an extension that you install can ignore the setting.
- **GitHub and Copilot:** see the [next section](#github-and-copilot-in-vs-code).
- **An open tab counts as use:** the machine is not stopped while one is open, also a forgotten one. It is stopped
  2 hours after the last tab is closed. The machine's own page in Coder counts like that too, while it is open.
- **No update check.** The version is fixed in `vscode.sh`; a new one comes with a new version of the template.
- If a version cannot be loaded, the machine starts anyway and the start log says so; a version that is there goes on.
  The editor's own log is `~/.cache/coder-vscode.log`.

### GitHub and Copilot in VS Code

Press **Sign In** in the chat on the right (or the person at the bottom left), then **Continue with GitHub** and
**Copy & Continue to Browser**. Paste the code on GitHub's page. Chat, agent and suggestions of GitHub Copilot come with
VS Code; they need your own GitHub account with a Copilot plan. Other extensions, such as GitHub Pull Requests, use the
same sign-in; some ask once whether they may.

- **How long it lasts:** over a reload, a stop of the machine and a new template version, and for all your machines. It
  is kept in your browser, encrypted, and in no file on a machine. Another browser needs a sign-in of its own; so do all
  after you make a new SSH key in Coder, which the encryption depends on.
- **Commit and Push in VS Code:** Push uses your GitHub login, after you allow it once. With a
  [GitHub App](#github-under-a-name-of-its-own) on the machine, it uses the App's instead. The name on a commit is
  always the `user.name` of git: with the App its name, unless you set your own.
- **The terminal in VS Code does not get your GitHub login,** because agents run there without asking. The template sets
  this at every start (`git.terminalAuthentication`).
- **Telemetry** of Copilot is off with that of the editor. Your questions, and the code that Copilot needs for an
  answer, do go to GitHub.

## Long jobs: `atwork`

Coder stops an idle machine. It does not see a job that nobody is connected to, so start such a job with `atwork`:

```sh
atwork codex exec "..."   # or: atwork claude -p "...", atwork pi -p "...", or any other command
```

While the command runs, the machine reports "working" to Coder and is not stopped. The idle time starts again after
the last report. The command keeps its own output, signals and exit code.

## GitHub, under a name of its own

With a GitHub App, `git` and the GitHub command line `gh` on a machine reach the repositories that the App is installed
on, also private ones. So the agents clone, push branches and open pull requests there as `<name of the App>[bot]`, not
as you. What they may do is decided only at GitHub: by the App's permissions and the repositories you choose. Without
the two secrets below, the machine is as it was, without `gh`.

1. At GitHub, open Settings > Developer settings > GitHub Apps > **New GitHub App** (for an organization, its own
   settings). Name: this is the name on commits and pull requests. Homepage URL: any address. Webhook: take the tick at
   "Active" away. "Where can this GitHub App be installed?": **Only on this account** if all the repositories belong to
   the account that owns the App; **Any account** if it is also to work for an organization or another account.
2. Repository permissions: **Contents** and **Pull requests**, both "Read and write". As you need them: **Workflows**
   "Read and write" (without it GitHub refuses a push that changes a file in `.github/workflows`), **Issues** "Read and
   write", and **Actions**, **Checks** and **Commit statuses** "Read-only" (to see the results of checks).
3. Create the App, note the **App ID** on its page, and press **Generate a private key** there: a `.pem` file is
   downloaded.
4. On the same page, **Install App**: choose the account, then all or selected repositories. Do this for every
   account whose repositories it is to reach.
5. In Coder (account settings, Secrets) add two secrets with these environment variable names: `GITHUB_APP_ID` (the
   App ID) and `GITHUB_APP_PRIVATE_KEY` (the whole content of the `.pem` file). Restart the machine. The start log says
   `GitHub: git and gh work as ...`, or what is wrong; so do `git` and `gh`.

- **Long jobs:** a login of an App lasts one hour. Every call of `git` and `gh` gets a new one, so hours of work and a
  stop of the machine make no difference. Only a single command that runs longer than an hour (`gh ... --watch`) loses it.
- **Several accounts:** each call uses the installation on the account that owns the repository. `git` takes the
  account from the address; if the App is not installed there, it stops with a message that names the account. `gh`
  takes the account named with `-R`, else one named in the command, else in `GH_REPO`, else that of the current folder,
  else the one that owns the App. If the App is not installed on the account named, `gh` says so and goes on with the
  login of another installation (that of `GH_REPO`'s account, else the current folder's, else the App owner's, else the
  first active one): public repositories stay readable, and for a private one GitHub's error follows.
- **Several people:** each person brings the two secrets: of an App of their own, or of a shared one. GitHub allows
  several private keys for an App, so each person can have one that can be deleted alone.
- **Addresses:** it works for `https://github.com/...`. Addresses like `git@github.com:...` use the SSH key from your
  Coder account, as before.
- **Your own name:** `user.name` and `user.email` in your `~/.gitconfig` come before the App's name on commits.
- **Other programs** get a login from `github-app token`, for the account of the current folder, as above.
- **Telemetry of `gh`** is off (`GH_TELEMETRY=false`, unless you set it yourself).

## What your installation needs

**Coder** 2.40.4 or newer (the template needs Terraform 1.14 or newer, which Coder brings along).

- The Coder server has an Azure login in its environment: `ARM_CLIENT_ID`, `ARM_CLIENT_SECRET`, `ARM_TENANT_ID`,
  `ARM_SUBSCRIPTION_ID`.
- The Coder server can get the providers `coder/coder` and `hashicorp/azurerm` from registry.terraform.io or from a
  mirror of yours.
- The machines can reach Coder's access URL, through your network or over the internet.
- If nobody but the owner may reach a machine: `CODER_DISABLE_OWNER_WORKSPACE_ACCESS=true` on the Coder server.
  Without it, Coder's administrators can open every machine's terminal.
- For VS Code, path apps: `CODER_DISABLE_PATH_APPS` must not be `true` (Coder's default is `false`). With it, the
  machines work and the button does not. No wildcard access URL is needed. Allowing path apps has the risk described
  under [VS Code in the browser](#vs-code-in-the-browser), for every such app on the server.

**Azure**

- A resource group for the machines. The login needs the role "Virtual Machine Contributor" on it. That is enough for
  a subnet in the same group. For a subnet in another group, the login also needs the right
  `Microsoft.Network/virtualNetworks/subnets/join/action` on that subnet, for example from a custom role with only this
  right; no other right there is needed.
- A subnet for the machines, with a way to the internet (next section). **Put a network security group on it:** its
  rules are what keeps others out and what the machines can reach. The template creates none.

### The way to the internet

A machine installs Docker, Node.js, the agents and VS Code at its first start, from Ubuntu's package servers, nodejs.org,
npm and GitHub. So it needs a way out, from one of these:

- **Your network** (default, `public_ip = false`): for example a NAT gateway on the subnet, or a route through your
  firewall. A new subnet of Azure may have none
  ([default outbound access](https://learn.microsoft.com/azure/virtual-network/ip-services/default-outbound-access)).
- **A public IP per machine** (`public_ip = true`): each machine gets its own Standard public address, billed also
  while it is stopped. Only then the login also needs `Microsoft.Network/publicIPAddresses/write` and `/delete` on the
  group.

With `public_ip = false`, a subnet of yours has to offer, outgoing only (nothing inbound is needed):

- the necessary routes, on the subnet itself
- DNS
- HTTP and HTTPS to the Ubuntu package servers set up in the image (`apt`: at the first start and for later installs)
- HTTPS to `nodejs.org` and `registry.npmjs.org` (at the first start, and after a new template version with a newer
  Node.js or newer agents)
- HTTPS to `github.com` and `release-assets.githubusercontent.com` (VS Code: at the first start, and after a new
  template version with a newer one)
- HTTPS to `open-vsx.org` (VS Code extensions)
- for GitHub and Copilot in VS Code: HTTPS to `github.com`, `api.github.com` and `*.githubcopilot.com` at all times
- the way to Coder's access URL (always: the agent is downloaded from there and stays connected to it)
- the way to `gateway_url` and `bql_url` (for the agents)
- with a [GitHub App](#github-under-a-name-of-its-own): HTTPS to `api.github.com` too, to `github.com` at all times, and
  to `release-assets.githubusercontent.com` (`gh`: at the first start with the App, and after a new template version with
  a newer one)

Without a way to Ubuntu, nodejs.org and npm, the first start fails and the start log in Coder ends with `SETUP FAILED`
and the reason; restart the machine once the way is there. If the machine cannot reach Coder either, the agent never
connects and Coder shows no log; the workspace page says whether the machine has a public IP.

A change of `public_ip` reaches an existing machine when it is updated to the newly pushed version: it gets an address,
or gives its address back, and stays the same machine. To switch it off again, push with `public_ip=false`, and leave
the right to delete addresses until every machine has been updated or deleted.

**A model gateway and a search server** for the agents:

- `gateway_url`: serves the OpenAI Responses API under `/v1` and the Anthropic Messages API, with these model names:
  `gpt-6.3-astra`, `claude-opus-5-6`, `claude-sonnet-5-6`, `claude-haiku-5-5` (for example a LiteLLM proxy). Other
  names: change them in `start.sh`.
- `bql_url`: an MCP server over streamable HTTP at `<bql_url>/mcp` that takes a bearer token. The agents use it for
  web search and reading pages.

**Each person** stores two [user secrets](https://coder.com/docs) in Coder (account settings, Secrets), with these
environment variable names: `LITELLM_API_KEY` (the person's gateway key) and `BQL_TOKEN` (the person's token of the
search server). They arrive on the person's own machines only, the same on each, and no file there holds them. Without them
the machine starts, and the start log says what is missing. Two more are optional, for
[GitHub](#github-under-a-name-of-its-own).

## Variables

| Variable | Value |
|---|---|
| `resource_group` | resource group of the machines |
| `location` | region of the machines; it must be the region of the subnet |
| `subnet_id` | full id of the subnet |
| `public_ip` | optional, `true` or `false` (default): see [The way to the internet](#the-way-to-the-internet) |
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

Add `--variable public_ip=true` if the subnet has no way to the internet of its own.
`--variables-file <file>` takes the same values from a file. The second command is the idle rule: a machine is stopped
2 hours after the last use. A person can change this for the own machine in Coder (only Coder's paid edition can
forbid that).

## Optional: a switch-off that Azure enforces

Each start (and stop) writes the tag `off-at` on the machine: the time of day (UTC, `HHMM`) 23 hours later. Nothing in
this template acts on it. An Azure Policy of yours can turn it into a daily shutdown schedule
(`Microsoft.DevTestLab/schedules`, named `shutdown-computevm-<machine name>`), which also works when Coder is down.
Coder does not learn of such a switch-off and still shows the machine as running, so a start does nothing: use
**Restart** in Coder (`coder restart <machine>`). The schedule is not part of the template's state, so deleting a
machine may leave it behind.

## Notes

- `unused.pub`: Azure insists on an SSH key for a new machine. The private half of this one was thrown away, and the
  first boot removes the key from the machine. You can put a key of your own there instead.
- Node.js and the agents are installed in fixed versions, listed at the top of `start.sh`, VS Code in the one in
  `vscode.sh`, `gh` in the one in `github-app`. The first start of a new machine takes several minutes; commands from
  Coder's chat tools wait for it.
- The agents run without asking before they act. That is the purpose of an own machine; give it no more network access
  than you would give them.
