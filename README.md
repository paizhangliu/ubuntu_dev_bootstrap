# Ubuntu Developer Bootstrap

`ubuntu_dev_bootstrap.sh` is an interactive Ubuntu workstation/bootstrap script for setting up a general-purpose development machine. It supports Ubuntu 22.04, 24.04, and 26.04 only, and refuses to run on other releases. It can prepare package sources and terminal proxy settings, install core developer tools, configure shell/editor defaults, set up language runtimes, configure Tailscale and hostname, install optional desktop/RDP support, install Docker/virtualization/cloud/AI coding tools, configure NVIDIA GPU/AI compute support, and rerun individual steps later for maintenance or gap-filling.

The script is intended to be run as a normal user. It asks for sudo only when needed and writes user-level configuration under the target user's home directory.

## Quick start

Local interactive run. The script is intentionally interactive and requires a TTY:

```bash
chmod +x ubuntu_dev_bootstrap.sh
bash ubuntu_dev_bootstrap.sh
```

Run one step only:

```bash
bash ubuntu_dev_bootstrap.sh --step grd
bash ubuntu_dev_bootstrap.sh --step quality-cli
bash ubuntu_dev_bootstrap.sh --step nvidia-driver
bash ubuntu_dev_bootstrap.sh --step nvidia-container
bash ubuntu_dev_bootstrap.sh --step texlive
```

Run status checks:

```bash
bash ubuntu_dev_bootstrap.sh --status
```

List available steps:

```bash
bash ubuntu_dev_bootstrap.sh --list-steps
```

Remote run helper from your local machine:

```bash
bash ubuntu_dev_bootstrap.sh --ssh
```

Manual SSH remote run:

```bash
scp ubuntu_dev_bootstrap.sh user@host:/tmp/
ssh -tt user@host 'bash /tmp/ubuntu_dev_bootstrap.sh'
```

## Requirements

The target system must be Ubuntu 22.04, 24.04, or 26.04 with `apt`. Other Ubuntu releases and Ubuntu-like distributions are rejected. Full install runs and interactive steps require a TTY for sudo, prompts, OAuth/device-code flows, Docker login, GRD credentials, and SSH remote runs. `--status` can run without a TTY; apt metadata refresh and privileged checks are best-effort when passwordless sudo is unavailable. For remote interactive use, prefer `ssh -tt`.

Do not run the script with `sudo bash`. Run it as the target user:

```bash
bash ubuntu_dev_bootstrap.sh
```

## Main command-line options

Available top-level options:

```text
--step STEP     Run one named step and exit
--status        Run status checks and exit
--ssh           Start SSH remote-run helper
--list-steps    Print supported step names
--help          Print help
```

Prompts inside the script handle hostname, proxy, apt mirror, credentials, and install choices.

## SSH remote-run helper

The local helper copies the current script to a remote host and starts it with a TTY.

```bash
bash ubuntu_dev_bootstrap.sh --ssh
```

It interactively asks for the remote user, host, port, remote script path, optional remote bootstrap arguments, and whether to install a local public key. If no local key exists, it can generate an ed25519 key after confirmation.

## Environment variables

AI/login-related variables are recognized by the relevant login steps:

```text
CODEX_ACCESS_TOKEN
OPENAI_API_KEY
CLAUDE_CODE_OAUTH_TOKEN
ANTHROPIC_API_KEY
ANTHROPIC_AUTH_TOKEN
CLAUDE_CODE_USE_BEDROCK
CLAUDE_CODE_USE_VERTEX
CLAUDE_CODE_USE_FOUNDRY
```

## Single-step mode

Single-step mode is useful after a partial run or when adding one component later. Use the step names printed by `--list-steps`.

```bash
bash ubuntu_dev_bootstrap.sh --step STEP
```

`bash ubuntu_dev_bootstrap.sh --list-steps` prints this exact list:

| Step | Short description | Details |
|---|---|---|
| `preflight` | Disk, WSL, and DNS checks | [Preflight and status](#preflight-and-status) |
| `status` | Installed component status and health checks | [Preflight and status](#preflight-and-status) |
| `proxy` | Interactive terminal proxy setup | [Terminal proxy](#terminal-proxy) |
| `apt-mirror` | Interactive Ubuntu mirror selection | [Ubuntu apt mirror](#ubuntu-apt-mirror) |
| `nopasswd-root` | Optional NOPASSWD sudoers entry | [System basics](#system-basics) |
| `grub` | Remove `quiet` and `splash` boot args | [Tool and package groups](#tool-and-package-groups) |
| `foundation` | Base packages and SSH server | [System basics](#system-basics) |
| `ubuntu-repos` | Enable universe/multiverse | [System basics](#system-basics) |
| `rename-home-dirs` | Rename localized XDG folders to English | [Home folder names](#home-folder-names) |
| `hostname` | Confirm or set hostname before Tailscale | [Hostname and Tailscale](#hostname-and-tailscale) |
| `tailscale` | Install and optionally run `tailscale up` | [Hostname and Tailscale](#hostname-and-tailscale) |
| `common-cli` | Common CLI/dev utilities | [Tool and package groups](#tool-and-package-groups) |
| `compiler-debug` | Compiler, debugger, and LSP tools | [Tool and package groups](#tool-and-package-groups) |
| `python` | Python, pipx, and Python CLI tools | [Python, pipx, and TLDR](#python-pipx-and-tldr) |
| `node` | nvm, Node.js LTS, pnpm, yarn | [Node.js and npm-based tools](#nodejs-and-npm-based-tools) |
| `oh-my-zsh` | Oh My Zsh and zsh plugins | [Shell and editor configs](#shell-and-editor-configs) |
| `shell-configs` | Managed bash, nano, and tmux blocks | [Shell and editor configs](#shell-and-editor-configs) |
| `quality-cli` | Extra CLI quality-of-life tools | [Quality-of-life CLI extras](#quality-of-life-cli-extras) |
| `tldr` | TLDR client via pipx | [Python, pipx, and TLDR](#python-pipx-and-tldr) |
| `vscode` | VS Code apt repository and package | [VS Code and tunnel service](#vs-code-and-tunnel-service) |
| `vscode-tunnel` | Per-user VS Code tunnel service | [VS Code and tunnel service](#vs-code-and-tunnel-service) |
| `github` | Git config and GitHub CLI auth | [Git and GitHub CLI](#git-and-github-cli) |
| `ai-clis` | Codex CLI and Claude Code flow | [AI coding CLIs](#ai-coding-clis) |
| `codex` | OpenAI Codex CLI only | [AI coding CLIs](#ai-coding-clis) |
| `claude-code` | Claude Code only | [AI coding CLIs](#ai-coding-clis) |
| `gcloud` | Google Cloud CLI | [Tool and package groups](#tool-and-package-groups) |
| `languages` | Optional Rust, Go, Java runtimes | [Tool and package groups](#tool-and-package-groups) |
| `database` | Database clients | [Tool and package groups](#tool-and-package-groups) |
| `docker` | Docker Engine and Compose | [Docker](#docker) |
| `docker-login` | Docker Hub login | [Docker](#docker) |
| `nvidia-driver` | NVIDIA driver via Ubuntu `ubuntu-drivers` | [NVIDIA GPU/AI compute](#nvidia-gpuai-compute) |
| `nvidia-container` | NVIDIA Container Toolkit for Docker | [NVIDIA GPU/AI compute](#nvidia-gpuai-compute) |
| `virtualization` | QEMU/libvirt host tools | [Tool and package groups](#tool-and-package-groups) |
| `autotools-packaging` | Autotools and Debian packaging tools | [Tool and package groups](#tool-and-package-groups) |
| `kernel-fs` | Kernel, filesystem, benchmark tools | [Tool and package groups](#tool-and-package-groups) |
| `admin-recovery` | Disk/admin/recovery tools | [Tool and package groups](#tool-and-package-groups) |
| `vm-guest-tools` | Guest tools for VMs | [Tool and package groups](#tool-and-package-groups) |
| `hardware` | Hardware and monitoring tools | [Tool and package groups](#tool-and-package-groups) |
| `server-security` | Server/security maintenance tools | [Tool and package groups](#tool-and-package-groups) |
| `document-media` | PDF/image/media and restricted media helper tools | [Tool and package groups](#tool-and-package-groups) |
| `texlive` | TeX Live / LaTeX stack | [TeX Live / LaTeX](#tex-live--latex) |
| `desktop` | Desktop utilities and fonts | [Tool and package groups](#tool-and-package-groups) |
| `grd` | GNOME Remote Desktop Remote Login | [GNOME Remote Desktop / GRD](#gnome-remote-desktop--grd) |
| `chrome` | Google Chrome | [Tool and package groups](#tool-and-package-groups) |

## Full run flow

A full run proceeds through these areas:

1. Preflight checks, terminal proxy, and Ubuntu apt mirror.
2. NOPASSWD root via sudo, GRUB quiet/splash removal, foundation packages, and Ubuntu `universe`/`multiverse` repositories.
3. Existing component status, optional English XDG home folder names, hostname, and Tailscale.
4. Common CLI tools, compiler/debug tools, Python/pipx, Node.js/nvm.
5. Oh My Zsh and managed shell/editor configs.
6. Quality-of-life CLI extras, VS Code/tunnel, GitHub auth, AI coding CLIs, and Google Cloud CLI.
7. Optional language runtimes, database clients, Docker, NVIDIA driver/container support, virtualization, packaging, kernel/filesystem, admin/recovery, VM guest tools, hardware monitoring, security, document/media, TeX Live, desktop, GRD, and Chrome.

## Prompt Behavior

All Yes/No prompts accept `y` or `n`. Pressing Enter chooses the default shown in the prompt.

Top-level prompt defaults:

| Prompt | Default |
|---|---:|
| Enable NOPASSWD root via sudo | Yes |
| Remove `quiet splash` from GRUB | Yes |
| Enable Ubuntu universe/multiverse repositories | Yes |
| Rename detected non-English XDG home folders | Yes |
| Install Tailscale if missing | Yes |
| Run `sudo tailscale up` now | Yes |
| Install common CLI/dev utilities | Yes |
| Install compiler/debug/LSP toolchain | Yes |
| Install Python dev stack and pipx tools | Yes |
| Install Node.js via nvm plus pnpm/yarn | Yes |
| Install Oh My Zsh and managed shell configs | Yes |
| Install quality-of-life CLI extras | No |
| Install VS Code | Yes |
| Install VS Code tunnel service | Yes |
| Initialize Git/GitHub auth | Yes |
| Set up missing AI coding CLIs | Yes |
| Install Google Cloud CLI | No |
| Install Rust/Go/Java runtimes | No |
| Install database clients | No |
| Install Docker + Compose | No |
| Log in to Docker Hub after Docker install | Yes |
| Install NVIDIA driver when NVIDIA GPU is present and `nvidia-smi` is unavailable | Yes |
| Install NVIDIA Container Toolkit when Docker is present and the toolkit is missing | Yes |
| Install QEMU/libvirt host virtualization tools | No |
| Install autotools/packaging extras | No |
| Install kernel/filesystem/benchmark extras | No |
| Install disk/admin/recovery tools | No |
| Install VM guest tools | No |
| Install hardware and monitoring tools | No |
| Install server/security maintenance tools | No |
| Enable UFW firewall in server/security step | Yes |
| Install document/media helper tools | No |
| Install TeX Live / LaTeX stack | No |
| Install desktop utilities and fonts | No |
| Install GNOME desktop environment when no desktop is present | No |
| Configure GNOME Remote Desktop / RDP | No |
| Allow GRD RDP TCP/3389 in UFW | Yes |
| Install Google Chrome when a desktop environment is detected | No |
| Delete this run's log file after success | No |

Nested prompts may appear only when a parent component is selected or already installed.

Most install steps are idempotent. In the full flow, package/tool steps check readiness before prompting: if a step is already satisfied, the script logs the reason and skips its install path; if installed apt packages have newer candidates, it offers an upgrade only. Configuration-choice steps such as terminal proxy and apt mirror stay interactive. Steps with missing prerequisites, such as TLDR without pipx, Codex without npm, NVIDIA driver without NVIDIA hardware, or NVIDIA Container Toolkit without Docker, skip with a reason.

## Preflight and status

`preflight` checks root filesystem free space, WSL-like environments, and basic DNS resolution for package hosts.

`status` is available as both `--status` and `--step status`. It refreshes apt metadata first when sudo is available, but does not install packages or change workstation configuration. It reports installed or authenticated components such as Tailscale, Oh My Zsh, nvm, Docker, NVIDIA GPU/toolkit state, GitHub CLI, Google Cloud CLI, VS Code, GRD, Codex CLI, and Claude Code. It also checks common apt package candidates, apt upgrade candidates from the current apt cache, apt package group coverage and whether the full flow would skip or prompt for each group, Node/npm readiness, Docker Compose and docker group state, NVIDIA GPU/driver/container-runtime state, VS Code tunnel detection, GRD service/RDP/TCP/3389/UFW state, and login status for auth tools.

Apt package installs and package-candidate checks refresh apt metadata once per script run. Steps that change apt sources or keyrings refresh metadata again after the source change.

## System basics

`nopasswd-root` can write a validated `/etc/sudoers.d/90-<user>-nopasswd` entry after confirmation. `foundation` installs base packages such as `ca-certificates`, `curl`, `wget`, `gnupg`, `software-properties-common`, `nano`, OpenSSH, Git, `openssl`, `bzip2`, `less`, `ncurses-term`, shell completion, and command-not-found support. `ubuntu-repos` checks whether Ubuntu source components already include `universe` and `multiverse`; if they are missing, it can enable them with `add-apt-repository` or Deb822 component edits, then refresh apt metadata.

## Home folder names

`rename-home-dirs` detects non-ASCII XDG home folders such as localized Desktop/Downloads/Documents names, offers to rename known folders to English names, and updates `~/.config/user-dirs.dirs`. It avoids merging when both source and destination folders already exist.

## Terminal proxy

The proxy step runs before apt mirror selection and network-heavy installers. It can keep, clear, or change existing proxy variables.

Managed proxy blocks are written to:

```text
~/.bashrc
~/.zshrc
```

The managed block exports:

```text
http_proxy
https_proxy
all_proxy
HTTP_PROXY
HTTPS_PROXY
ALL_PROXY
no_proxy
NO_PROXY
```

Default proxy when setting a new one:

```text
http://127.0.0.1:7897
```

## Ubuntu apt mirror

Mirror choices:

```text
keep
official
tuna
osuosl
custom URI
```

The script backs up existing Ubuntu source files before overwriting them. It writes modern Ubuntu source configuration to:

```text
/etc/apt/sources.list.d/ubuntu.sources
```

## Hostname and Tailscale

The hostname step runs before Tailscale registration. Hostnames are normalized to a short DNS-friendly form using lowercase letters, digits, and hyphens.

Tailscale behavior:

```text
Install Tailscale if missing: default Yes
Run sudo tailscale up now: default Yes
```

If Tailscale is already installed, the script checks service/auth state instead of reinstalling blindly.

## Python, pipx, and TLDR

The Python step installs Python development packages and `pipx`, then installs or upgrades common Python CLI tools such as `uv`, `ruff`, `black`, and `ipython`.

The quality-of-life CLI extras step includes the TLDR installer. The dedicated `tldr` step runs the same TLDR helper. TLDR is installed through:

```bash
pipx install tldr
```

If `pipx` is not available, TLDR is skipped automatically. To install later:

```bash
bash ubuntu_dev_bootstrap.sh --step python
bash ubuntu_dev_bootstrap.sh --step quality-cli
```

or:

```bash
pipx ensurepath
pipx install tldr
tldr --update
```

## Node.js and npm-based tools

Node.js is installed via nvm. The step also installs `pnpm` and `yarn` globally through npm.

Codex CLI depends on Node.js/npm. If npm is unavailable or the global prefix is not user-writable, the Codex install prompt is skipped.

## Shell and editor configs

The script writes managed blocks instead of overwriting whole config files. Managed blocks may be refreshed on rerun.

Files involved:

```text
~/.bashrc
~/.zshrc
~/.nanorc
~/.tmux.conf
```

Oh My Zsh plugins installed when selected:

```text
zsh-autosuggestions
zsh-syntax-highlighting
```

## Quality-of-life CLI extras

This optional group installs additional command-line tools such as shell formatters, `direnv`, `zoxide`, compression utilities, network utilities, `nmap`, `neovim`, `plocate`, and similar helpers. Ubuntu 24.04/26.04 also include `git-delta`; Ubuntu 22.04/24.04 include `neofetch`, while Ubuntu 26.04 includes `fastfetch`. Ubuntu 22.04 uses `exa` instead of `eza` in the common CLI group because `eza` is not in the standard 22.04 apt archive.

It also runs the TLDR pipx install helper. If TLDR cannot be installed, the rest of the extras are still processed.

## Tool and package groups

Several single steps install focused apt package groups:

| Step | Package group |
|---|---|
| `common-cli` | Build basics, Git, tmux/fzf, search, archive, process, network, and SSH tools |
| `compiler-debug` | C/C++ build systems, clang/LLVM, gdb/lldb, valgrind, clangd, formatting, tracing helpers, and common native library headers |
| `languages` | Optional Rust via rustup, Go from apt, and Java JDK/Maven/Gradle |
| `database` | SQLite, PostgreSQL client, MySQL client, and Redis tools |
| `gcloud` | Google Cloud CLI apt repository and `gcloud init --console-only` |
| `virtualization` | QEMU, libvirt, virt-manager, OVMF, SSHFS, NFS, and CIFS tools |
| `autotools-packaging` | Autoconf, automake, libtool, Debian packaging, lintian, equivs |
| `kernel-fs` | Kernel build deps, headers, tracing, BPF, benchmark, filesystem, and FUSE tools |
| `admin-recovery` | Partitioning, filesystem, LVM, RAID, crypto, EFI, hardware inventory, and cloud image tools |
| `vm-guest-tools` | QEMU guest agent, open-vm-tools, cloud guest utilities |
| `hardware` | Sensors, PCI/USB info, SMART/NVMe, GPU, power and IO monitoring tools |
| `server-security` | UFW, fail2ban, unattended upgrades, chrony, nftables/iptables, OpenVPN |
| `document-media` | PDF, image, media, WebP, terminal browser, terminal image preview helpers, plus `ubuntu-restricted-addons` and `ubuntu-restricted-extras` when universe/multiverse are enabled |
| `desktop` | GNOME desktop utilities, remote desktop package, clipboard tools, and fonts |
| `chrome` | Google Chrome stable `.deb` on amd64; full flow prompts only when a desktop environment is detected |
| `grub` | Removes only exact `quiet` and `splash` tokens from `GRUB_CMDLINE_LINUX_DEFAULT` and runs `update-grub` |

For `document-media`, the restricted media packages come from multiverse and may include third-party font/license prompts. If universe/multiverse are not enabled, those restricted packages are skipped; the regular document/media helper packages still use the same installed/candidate checks as the rest of the apt groups.

## VS Code and tunnel service

VS Code is installed from the Microsoft apt repository. If `code` is available, the script can install a per-user tunnel service:

```bash
code tunnel service install
```

The tunnel login may require a browser/device-code flow when run over SSH.

## Git and GitHub CLI

The Git/GitHub step installs `gh` if needed, checks existing authentication, and can run:

```bash
gh auth login
gh auth setup-git
```

It avoids forcing credential changes when a valid GitHub CLI session already exists.

## AI coding CLIs

The AI CLI step can install and log in to:

```text
OpenAI Codex CLI
Claude Code
```

Codex installation uses npm and is skipped when npm is not ready. Codex login can use browser login, device-code login, `CODEX_ACCESS_TOKEN`, or `OPENAI_API_KEY` when available.

Claude Code uses Anthropic's apt repository by default. Login can be interactive and is suitable for SSH when the CLI prints a URL/code for browser completion.

If a login fails or you skip it, the script continues and prints follow-up commands near the end.

## Docker

Docker + Compose is optional and defaults to No. If selected, the script can use the Docker official apt repository by default, or Ubuntu's `docker.io` path if selected.

After Docker installation, Docker Hub login defaults to Yes:

```bash
docker login -u <username> --password-stdin
```

The script adds the target user to the `docker` group. Log out and log back in for group membership to fully apply.

## NVIDIA GPU/AI compute

NVIDIA support is split into two steps:

- `nvidia-driver` runs only when NVIDIA PCI hardware is detected. If `nvidia-smi` already works, it logs that the driver is ready and skips installation. If `nvidia-smi` is unavailable, the install prompt defaults to Yes and uses Ubuntu's `ubuntu-drivers` path.
- `nvidia-container` runs only when Docker is detected. If the toolkit and Docker NVIDIA runtime are already ready, it skips setup. If the toolkit is installed but Docker does not report the NVIDIA runtime, it offers runtime configuration. If Docker is present and the toolkit is missing, the install/configure prompt defaults to Yes.

Useful checks:

```bash
nvidia-smi
sudo docker info --format '{{json .Runtimes}}'
sudo docker run --rm --runtime=nvidia --gpus all ubuntu nvidia-smi
```

## GNOME Remote Desktop / GRD

The GRD step configures GNOME Remote Desktop Remote Login in system mode. It handles:

```text
gnome-remote-desktop package
system TLS certificate/key
RDP authentication method
interactive system RDP gateway credential setup
GDM/display-manager service
gnome-remote-desktop service
post-start RDP enablement verification/retry
TCP/3389 listening check
UFW TCP/3389 rule
local and Tailscale IP address display
```

GRD Remote Login uses a gateway username/password first, then shows the GNOME login screen. The script uses `grdctl`'s interactive credential prompt so the password is not passed through process arguments.

System Remote Login requires `grdctl --system`, which is available on Ubuntu 24.04 and 26.04. On Ubuntu 22.04, the GRD configuration is skipped because the packaged `grdctl` only supports user-session desktop sharing; if no desktop environment is present, the full flow can still offer to install GNOME desktop with a default No prompt.

If any desktop environment is already detected, such as GNOME, KDE, LXDE/LXQt, Xfce, MATE, Budgie, or Unity, the full flow skips GNOME desktop and GRD prompts.

Correct status commands for system Remote Login:

```bash
sudo grdctl --system status
sudo grdctl --system status --show-credentials
sudo systemctl status gnome-remote-desktop.service --no-pager -l
sudo ss -ntlp | grep ':3389'
sudo ufw status
```

Do not use `sudo grdctl status` to check system Remote Login; that checks root's user-mode Desktop Sharing configuration.

After GRD setup, the script prints local IPv4/IPv6 addresses and Tailscale IPs as `address:3389` connection hints, and adds the same information to manual follow-up items.

For Microsoft Remote Desktop / mstsc, these flags are often useful:

```text
use redirection server name:i:1
enablecredsspsupport:i:0
authentication level:i:0
```

Use relaxed authentication settings only on trusted links such as Tailscale, VPN, or SSH tunnel.

## TeX Live / LaTeX

TeX Live is optional and defaults to No. It installs Ubuntu apt packages for LaTeX, XeLaTeX, LuaLaTeX, Chinese language support, bibliography tooling, and lint/build helpers.

Post-install checks include:

```bash
pdflatex
xelatex
lualatex
latexmk
biber
chktex
kpsewhich ctex.sty
```

Rerun later:

```bash
bash ubuntu_dev_bootstrap.sh --step texlive
```

## Files modified or created

Common user-level files:

```text
~/.bashrc
~/.zshrc
~/.nanorc
~/.tmux.conf
~/.config/user-dirs.dirs
~/.oh-my-zsh/
~/.nvm/
~/.local/bin/
```

Common system-level files:

```text
/etc/apt/sources.list.d/ubuntu.sources
/etc/apt/sources.list.d/vscode.sources
/etc/apt/sources.list.d/docker.sources
/etc/apt/sources.list.d/nvidia-container-toolkit.list
/etc/apt/sources.list.d/google-cloud-sdk.list
/etc/apt/sources.list.d/claude-code.list
/etc/apt/keyrings/
/usr/share/keyrings/nvidia-container-toolkit-keyring.gpg
/etc/sudoers.d/90-<user>-nopasswd
/etc/hostname
/etc/hosts
/etc/default/grub
```

The exact files depend on selected components.

## Logs and cleanup

Each run writes a log under the target user's home directory:

```text
~/ubuntu_dev_bootstrap_YYYYMMDD-HHMMSS.log
```

On successful completion, the script asks whether to delete the current run's log file. The default answer is No. If no TTY is available, the log is kept.

## Common follow-up commands

```bash
# Refresh shell/group state
exec $SHELL -l
newgrp docker

# Tailscale
sudo tailscale up
tailscale status

# Docker
docker run hello-world
docker compose version

# NVIDIA GPU / Docker runtime
nvidia-smi
sudo docker info --format '{{json .Runtimes}}'
sudo docker run --rm --runtime=nvidia --gpus all ubuntu nvidia-smi

# VS Code tunnel
code tunnel service install
systemctl --user status code-tunnel.service

# GitHub
gh auth status
gh auth login
gh auth setup-git

# Codex / Claude Code
codex login status
codex login --device-auth
claude auth login
claude doctor

# GRD
sudo grdctl --system status --show-credentials
sudo ss -ntlp | grep ':3389'
sudo ufw allow 3389/tcp
sudo ufw status
```
