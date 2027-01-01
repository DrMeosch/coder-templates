# coder-templates

Workspace templates for [Coder](https://github.com/coder/coder): development machines whose disk, installed programs and Docker images survive a stop, a change of size and a new version of the template.

The templates contain no account, network or address. Everything that belongs to an installation is a variable.

| Template | Machine |
|---|---|
| [azure-linux](azure-linux/README.md) | Ubuntu at Azure with Docker, coding agents and VS Code in the browser, one or several per person |

## Checks

Every pull request runs them (`.github/workflows/checks.yml`). Locally, with Terraform 1.14 or newer, ShellCheck, Python 3, OpenSSL, curl and jq (`tests/test-atwork.sh` also needs `sudo` without a password, `tests/test-vscode.sh` needs Linux for `flock` and `choom`):

```sh
terraform fmt -check -recursive
shellcheck azure-linux/start.sh azure-linux/vscode.sh azure-linux/github-app azure-linux/atwork tests/*.sh
tests/test-atwork.sh azure-linux/atwork
tests/test-vscode.sh azure-linux/vscode.sh
tests/test-github-app.sh azure-linux/github-app
tests/lifecycle.sh   # create, stop, resize, newer template, delete against a fake Azure; touches no cloud
```

## Licence

MIT, see [LICENSE](LICENSE). Parts adapted from others are listed in [NOTICE](NOTICE).
