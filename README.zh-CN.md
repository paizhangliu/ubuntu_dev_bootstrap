# Ubuntu 开发机初始化脚本

`ubuntu_dev_bootstrap.sh` 用于把一台 Ubuntu 机器初始化成通用开发机。它只支持 Ubuntu 22.04、24.04 和 26.04，其他版本会直接拒绝运行。它可以安装和配置常用 CLI 工具、编译器、Python/pipx、Node.js/nvm、Oh My Zsh、VS Code、GitHub CLI、Codex CLI、Claude Code、Docker、NVIDIA GPU/AI compute 支持、Tailscale、可选语言运行时、可选桌面/RDP、TeX Live 以及其他开发工具。脚本应以普通用户运行；需要系统权限的地方会自行调用 `sudo`。

## 快速开始

本机交互运行：

```bash
chmod +x ubuntu_dev_bootstrap.sh
bash ubuntu_dev_bootstrap.sh
```

已有 SSH 连接时远程运行：

```bash
scp ubuntu_dev_bootstrap.sh user@host:/tmp/
ssh -tt user@host 'bash /tmp/ubuntu_dev_bootstrap.sh'
```

本机侧 SSH remote-run helper：

```bash
bash ubuntu_dev_bootstrap.sh --ssh
```

只运行某一步：

```bash
bash ubuntu_dev_bootstrap.sh --step grd
bash ubuntu_dev_bootstrap.sh --step quality-cli
bash ubuntu_dev_bootstrap.sh --step nvidia-driver
bash ubuntu_dev_bootstrap.sh --step nvidia-container
bash ubuntu_dev_bootstrap.sh --step texlive
```

状态检查：

```bash
bash ubuntu_dev_bootstrap.sh --status
```

查看所有步骤：

```bash
bash ubuntu_dev_bootstrap.sh --list-steps
```

## 运行要求

目标系统必须是 Ubuntu 22.04、24.04 或 26.04。其他 Ubuntu 版本和 Ubuntu-like 发行版会被拒绝。脚本需要：

- `bash`
- `sudo`
- apt 包管理器
- 用于 apt 仓库和外部安装器的网络连接
- 完整安装和交互式步骤需要 TTY，用于 sudo、prompt、OAuth/device login、隐藏凭据输入等

不要使用 `sudo bash ubuntu_dev_bootstrap.sh`。脚本会根据当前登录用户确定目标用户，并把用户级配置写入该用户的 home 目录。

`--status` 可以在没有 TTY 的环境中运行；没有免密 sudo 时，apt metadata 刷新和涉及权限的检查会尽力而为。

## Prompt 规则

所有 Yes/No prompt 只接受英文字母 `y` / `n`。直接回车会选择 prompt 中显示的默认值：

- `[Y/n]` 表示默认 Yes。
- `[y/N]` 表示默认 No。

## 主要参数

可用顶层参数：

```text
--step STEP     只运行指定步骤后退出
--status        只运行状态检查后退出
--ssh           启动本机侧 SSH remote-run helper
--list-steps    打印支持的步骤名
--help          打印帮助
```

hostname、proxy、apt mirror、凭据和安装选择都在脚本内部交互完成。

## 环境变量

这些 AI/login 相关环境变量会被对应登录步骤识别：

```text
CODEX_ACCESS_TOKEN=TOKEN
OPENAI_API_KEY=KEY
CLAUDE_CODE_OAUTH_TOKEN=TOKEN
ANTHROPIC_API_KEY=KEY
ANTHROPIC_AUTH_TOKEN=TOKEN
```

## 预检查和状态

`preflight` 会检查根分区剩余空间、WSL-like 环境和基础 DNS。

`status` 可通过 `--status` 或 `--step status` 运行。它会在 sudo 可用时先刷新 apt metadata，但不会安装软件包或改动工作站配置。它会报告已检测到的组件和登录状态，例如 Tailscale、Oh My Zsh、nvm、Docker、NVIDIA GPU/toolkit 状态、GitHub CLI、Google Cloud CLI、VS Code、GRD、Codex CLI 和 Claude Code。它还会检查常见 apt 包候选、当前 apt cache 里的可升级包、apt 包组覆盖情况以及完整流程会跳过还是提示安装、Node/npm 状态、Docker Compose 和 docker 组、NVIDIA GPU/driver/container runtime、VS Code tunnel、GRD service/RDP/TCP/3389/UFW，以及认证工具的登录状态。

apt 包安装和包候选检查会在每次脚本运行中主动刷新一次 apt metadata；修改 apt source 或 keyring 的步骤会在改动后再次刷新。

## 系统基础

`nopasswd-root` 会在确认后写入并校验 `/etc/sudoers.d/90-<user>-nopasswd`。`foundation` 安装基础包，例如 `ca-certificates`、`curl`、`wget`、`gnupg`、`software-properties-common`、`nano`、OpenSSH、Git、`openssl`、`bzip2`、`less`、`ncurses-term`、shell completion 和 command-not-found。`ubuntu-repos` 会先检查 Ubuntu source components 是否已包含 `universe` / `multiverse`；如果缺失，可通过 `add-apt-repository` 或 Deb822 component edits 启用，然后刷新 apt metadata。

## Home 目录名

`rename-home-dirs` 会检测中文等非 ASCII 的 XDG home 目录名，询问后把已知目录改成 `Desktop`、`Downloads`、`Documents` 等英文名，并更新 `~/.config/user-dirs.dirs`。如果源目录和目标目录都存在，脚本不会自动合并数据。

## 终端代理

proxy 步骤会在 apt mirror 和外部网络安装器之前运行。它会检测已有代理变量，并询问保留、清除或更改。

设置或更改代理时的默认地址：

```text
http://127.0.0.1:7897
```

脚本会把 managed proxy block 写入：

```text
~/.bashrc
~/.zshrc
```

也会把代理变量导出到当前运行环境。存在 active proxy 时，`sudo apt-get` 和需要 sudo 的下载也会带上代理环境。

## Apt mirror

apt mirror 步骤提供这些选项：

```text
0) Keep existing apt sources
1) Official Ubuntu archive
2) Tsinghua TUNA
3) OSUOSL
```

覆盖前会备份已有 Ubuntu 源文件。

## 单步模式

使用 `--step STEP` 可以只补跑某个任务。步骤名以 `--list-steps` 输出为准。

常用示例：

```bash
bash ubuntu_dev_bootstrap.sh --step proxy
bash ubuntu_dev_bootstrap.sh --step apt-mirror
bash ubuntu_dev_bootstrap.sh --step python
bash ubuntu_dev_bootstrap.sh --step quality-cli
bash ubuntu_dev_bootstrap.sh --step node
bash ubuntu_dev_bootstrap.sh --step docker
bash ubuntu_dev_bootstrap.sh --step nvidia-driver
bash ubuntu_dev_bootstrap.sh --step nvidia-container
bash ubuntu_dev_bootstrap.sh --step grd
bash ubuntu_dev_bootstrap.sh --step texlive
```

`bash ubuntu_dev_bootstrap.sh --list-steps` 会打印以下完整列表：

| Step | 简短说明 | 详细说明 |
|---|---|---|
| `preflight` | 磁盘、WSL、DNS 预检查 | [预检查和状态](#预检查和状态) |
| `status` | 查看已安装组件并做健康检查 | [预检查和状态](#预检查和状态) |
| `proxy` | 交互式终端代理设置 | [终端代理](#终端代理) |
| `apt-mirror` | 交互式 Ubuntu apt 源选择 | [Apt mirror](#apt-mirror) |
| `nopasswd-root` | 可选 NOPASSWD sudoers 配置 | [系统基础](#系统基础) |
| `grub` | 删除精确的 `quiet`/`splash` 启动参数 | [可选大型或专用组件](#可选大型或专用组件) |
| `foundation` | 基础包和 SSH server | [系统基础](#系统基础) |
| `ubuntu-repos` | 启用 universe/multiverse | [系统基础](#系统基础) |
| `rename-home-dirs` | 把本地化 XDG 目录改为英文 | [Home 目录名](#home-目录名) |
| `hostname` | Tailscale 前确认或设置 hostname | [Tailscale 和 hostname](#tailscale-和-hostname) |
| `tailscale` | 安装并可运行 `tailscale up` | [Tailscale 和 hostname](#tailscale-和-hostname) |
| `common-cli` | 常用 CLI/dev 工具 | [核心包组](#核心包组) |
| `compiler-debug` | 编译、调试、LSP 工具链 | [核心包组](#核心包组) |
| `python` | Python、pipx 和 Python CLI | [Python 和 pipx](#python-和-pipx) |
| `node` | nvm、Node.js LTS、pnpm、yarn | [Node.js](#nodejs) |
| `oh-my-zsh` | Oh My Zsh 和 zsh 插件 | [Oh My Zsh 和 shell/editor 配置](#oh-my-zsh-和-shelleditor-配置) |
| `shell-configs` | managed bash/nano/tmux 配置块 | [Oh My Zsh 和 shell/editor 配置](#oh-my-zsh-和-shelleditor-配置) |
| `quality-cli` | 额外 CLI 体验工具 | [Quality-of-life CLI extras](#quality-of-life-cli-extras) |
| `tldr` | 通过 pipx 安装 TLDR | [Python 和 pipx](#python-和-pipx) |
| `vscode` | VS Code apt 源和安装 | [VS Code 和 tunnel service](#vs-code-和-tunnel-service) |
| `vscode-tunnel` | 当前用户的 VS Code tunnel service | [VS Code 和 tunnel service](#vs-code-和-tunnel-service) |
| `github` | Git 配置和 GitHub CLI 登录 | [GitHub CLI](#github-cli) |
| `ai-clis` | Codex CLI 和 Claude Code | [Codex CLI](#codex-cli) / [Claude Code](#claude-code) |
| `codex` | 只处理 Codex CLI | [Codex CLI](#codex-cli) |
| `claude-code` | 只处理 Claude Code | [Claude Code](#claude-code) |
| `gcloud` | Google Cloud CLI | [Google Cloud CLI](#google-cloud-cli) |
| `languages` | 可选 Rust、Go、Java | [可选大型或专用组件](#可选大型或专用组件) |
| `database` | 数据库客户端 | [核心包组](#核心包组) |
| `docker` | Docker Engine 和 Compose | [Docker](#docker) |
| `docker-login` | Docker Hub 登录 | [Docker](#docker) |
| `nvidia-driver` | 通过 Ubuntu `ubuntu-drivers` 安装 NVIDIA 驱动 | [NVIDIA GPU/AI compute](#nvidia-gpuai-compute) |
| `nvidia-container` | Docker 的 NVIDIA Container Toolkit | [NVIDIA GPU/AI compute](#nvidia-gpuai-compute) |
| `virtualization` | QEMU/libvirt 宿主机工具 | [可选大型或专用组件](#可选大型或专用组件) |
| `autotools-packaging` | autotools 和 Debian packaging | [核心包组](#核心包组) |
| `kernel-fs` | kernel/fs/benchmark 工具 | [核心包组](#核心包组) |
| `admin-recovery` | 磁盘/admin/recovery 工具 | [核心包组](#核心包组) |
| `vm-guest-tools` | 虚拟机 guest 工具 | [VM guest tools](#vm-guest-tools) |
| `hardware` | 硬件和监控工具 | [Hardware and monitoring tools](#hardware-and-monitoring-tools) |
| `server-security` | server/security 维护工具 | [Server/security tools](#serversecurity-tools) |
| `document-media` | 文档、图片、媒体和 restricted 媒体辅助工具 | [核心包组](#核心包组) |
| `texlive` | TeX Live / LaTeX | [TeX Live / LaTeX](#tex-live--latex) |
| `desktop` | 桌面工具和字体 | [可选大型或专用组件](#可选大型或专用组件) |
| `grd` | GNOME Remote Desktop Remote Login | [GNOME Remote Desktop / GRD](#gnome-remote-desktop--grd) |
| `chrome` | Google Chrome | [可选大型或专用组件](#可选大型或专用组件) |

## SSH remote-run helper

在本机运行：

```bash
bash ubuntu_dev_bootstrap.sh --ssh
```

它会询问：

```text
Remote SSH user
Remote SSH host/IP
Remote SSH port
Remote script path
Remote bootstrap arguments
是否先安装本机 SSH 公钥到远端
```

它会复制脚本到远端，并用 `ssh -tt` 启动远端 bootstrap。

## 顶层 prompt 默认值

| Prompt | 默认值 |
|---|---:|
| Enable NOPASSWD root via sudo | Yes |
| Remove `quiet splash` from GRUB | Yes |
| Enable Ubuntu universe/multiverse repositories | Yes |
| Keep/change hostname before Tailscale registration | Yes，保留或规范化 |
| Install Tailscale | Yes |
| Run `sudo tailscale up` | Yes |
| Install common CLI/dev utilities | Yes |
| Install compiler/debug/LSP toolchain | Yes |
| Install Python dev stack and pipx tools | Yes |
| Install Node.js via nvm plus pnpm/yarn | Yes |
| Install Oh My Zsh and managed shell/editor configs | Yes |
| Install quality-of-life CLI extras | No |
| Install VS Code | Yes |
| Install VS Code tunnel service | Yes |
| Initialize Git/GitHub auth | Yes |
| Set up missing AI coding CLIs | Yes |
| Install Google Cloud CLI | No |
| Install optional Rust/Go/Java runtimes | No |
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
| Install document/media helper tools | No |
| Install TeX Live / LaTeX stack | No |
| Install desktop utilities and fonts | No |
| Install GNOME desktop environment when no desktop is present | No |
| Configure GNOME Remote Desktop | No |
| Install Google Chrome when a desktop environment is detected | No |
| Delete this run's log on success | No |

大多数安装步骤都是幂等的。完整流程会在提示前先检查包组或工具是否已经就绪：已满足的步骤会打印原因并跳过安装路径；已安装但有更新 apt candidate 时，只提示是否升级，默认 No。terminal proxy、apt mirror 这类配置选择型步骤仍保持交互。缺少前置条件的步骤也会直接跳过并说明原因，例如没有 pipx 时跳过 TLDR、没有 npm 时跳过 Codex、没有 NVIDIA 硬件时跳过 `nvidia-driver`、没有 Docker 时跳过 `nvidia-container`。

## 核心包组

### Foundation

安装基础网络、apt 前置包和远程终端常用工具，例如 `curl`、`wget`、`gnupg`、`ca-certificates`、`software-properties-common`、`apt-transport-https`、`lsb-release`、`nano`、`openssh-server`、`openssl`、`bzip2`、`less` 和 `ncurses-term`。

### Common CLI/dev utilities

包括 `build-essential`、`git`、`git-lfs`、`vim`、`tmux`、`screen`、`htop`、`btop`、`tree`、`ncdu`、`zip`、`unzip`、`7zip`、`rsync`、`jq`、`ripgrep`、`fd-find`、`fzf`、`bat`、`lsof`、`strace`、`bind9-dnsutils`、`traceroute` 以及 SSH client/server 工具。Ubuntu 24.04/26.04 使用 `eza`；Ubuntu 22.04 使用标准仓库里的 `exa` fallback。

### Compiler/debug/LSP toolchain

包括 `cmake`、`ninja-build`、`meson`、`pkg-config`、`gdb`、`valgrind`、`clang`、`lldb`、`llvm`、`clang-format`、`clang-tidy`、`clangd`、`ltrace`、`bear`、`ccache`、`linux-tools-common`、`linux-tools-generic`，以及常见 native library headers，例如 `libssl-dev`、`zlib1g-dev`、`libffi-dev`、`libreadline-dev`、`libsqlite3-dev`、`liblzma-dev` 和 `libzstd-dev`。

### Python 和 pipx

安装 `python3`、`python3-pip`、`python3-venv`、`python3-dev`、`python3-full`、`python-is-python3`、`python3-setuptools`、`python3-wheel` 和 `pipx`。也会通过 pipx 安装常用 Python CLI 工具，例如 `uv`、`ruff`、`black` 和 `ipython`。

TLDR 等基于 pipx 的工具依赖 Python/pipx。缺少 pipx 时，TLDR 会自动跳过。

### Quality-of-life CLI extras

这个可选组会安装额外 CLI 工具，然后在 pipx 可用时通过 pipx 安装 TLDR。缺少 pipx 时，只跳过 TLDR，其余工具继续处理。

这个组包括 `man-db`、`manpages`、`shellcheck`、`shfmt`、`direnv`、`zoxide`、`moreutils`、`parallel`、`hyperfine`、压缩工具、`tcpdump`、`nmap`、`mtr-tiny`、`whois`、`iperf3`、`wireguard-tools`、`universal-ctags`、`cscope`、`neovim` 和 `plocate` 等。Ubuntu 24.04/26.04 还会包含 `git-delta`；Ubuntu 22.04/24.04 使用 `neofetch`，Ubuntu 26.04 使用 `fastfetch`。

TLDR 安装命令：

```bash
pipx install tldr
```

安装后会询问是否运行：

```bash
tldr --update
```

### Document/media helper tools

安装 PDF、图片、媒体、WebP、终端浏览器和终端图片预览相关工具。`ubuntu-restricted-addons` 和 `ubuntu-restricted-extras` come from multiverse and may include third-party font/license prompts。如果 universe/multiverse 未启用，会跳过这两个 restricted 包；其余 document/media 包仍按统一的已安装/候选检测处理。

### Node.js

安装 nvm、当前 LTS Node.js，以及全局 `pnpm` 和 `yarn`。Codex CLI 依赖 npm/Node.js。缺少 npm 或 npm global prefix 对当前用户不可写时，会跳过 Codex 安装提示。

### Oh My Zsh 和 shell/editor 配置

安装 zsh、Oh My Zsh、`zsh-autosuggestions`、`zsh-syntax-highlighting`，并写入 zsh、nano、tmux、bash alias、proxy、nvm 等 managed config blocks。

Managed blocks 格式类似：

```text
# >>> ubuntu-dev-bootstrap-... >>>
# <<< ubuntu-dev-bootstrap-... <<<
```

用户放在 block 外的内容会保留。

## 认证和账号工具

### GitHub CLI

选中后安装 `gh` 并可运行 `gh auth login`。如果环境变量里已有 `GH_TOKEN` 或 `GITHUB_TOKEN`，GitHub CLI 可以直接使用它。

### Docker

Docker 默认不安装。选择安装时，可以使用 Docker 官方 apt 源或 Ubuntu `docker.io` 包。脚本会把目标用户加入 `docker` 组，并可通过隐藏输入执行 Docker Hub 登录。

Docker 组权限生效后需要重新登录，或当前终端运行：

```bash
newgrp docker
```

### NVIDIA GPU/AI compute

NVIDIA 支持拆成两个 step：

- `nvidia-driver` 只在检测到 NVIDIA PCI 硬件时运行。如果 `nvidia-smi` 已经可用，会提示驱动已就绪并跳过安装；如果 `nvidia-smi` 不可用，安装 prompt 默认 Yes，并使用 Ubuntu `ubuntu-drivers` 路线。
- `nvidia-container` 只在检测到 Docker 时运行。如果 toolkit 和 Docker NVIDIA runtime 都已就绪，会跳过 setup；如果 toolkit 已安装但 Docker 未报告 NVIDIA runtime，会提示配置 runtime；如果 Docker 存在但 toolkit 缺失，安装/配置 prompt 默认 Yes。

常用检查命令：

```bash
nvidia-smi
sudo docker info --format '{{json .Runtimes}}'
sudo docker run --rm --runtime=nvidia --gpus all ubuntu nvidia-smi
```

### Codex CLI

Codex CLI 使用 npm 安装：

```bash
npm install -g @openai/codex@latest
```

登录方式包括浏览器登录、device-code 登录、`CODEX_ACCESS_TOKEN` 或 `OPENAI_API_KEY`。SSH/headless 主机通常使用：

```bash
codex login --device-auth
```

登录失败或跳过时，脚本会记录 manual follow-up item 并继续执行。

### Claude Code

Claude Code 默认使用 Anthropic apt 源。npm fallback 只在 npm/Node.js ready 时使用。SSH/headless 主机上，可以把登录 URL 复制到本地浏览器，再把返回的 code 粘贴回 SSH 终端。

手动登录命令：

```bash
claude auth login
```

登录失败或跳过时，脚本会记录 manual follow-up item 并继续执行。

### Google Cloud CLI

Google Cloud CLI 步骤安装 `google-cloud-cli`，并可运行：

```bash
gcloud init --console-only
```

## Tailscale 和 hostname

hostname 会在 Tailscale 注册前确认。hostname 会被规范为短名称，使用小写字母、数字和连字符。

Tailscale 安装使用官方安装脚本。已安装但未登录时，脚本可运行：

```bash
sudo tailscale up
```

## GNOME Remote Desktop / GRD

GRD 步骤配置系统级 GNOME Remote Desktop Remote Login，也就是用于 GDM 登录界面的 `grdctl --system` 模式。该模式只在 Ubuntu 24.04/26.04 可用；Ubuntu 22.04 仓库里的 `grdctl` 只支持用户会话 Desktop Sharing，因此脚本会跳过 GRD Remote Login 配置；如果没有桌面环境，完整流程仍可提示是否安装 GNOME desktop，默认 No。

如果已经检测到任何桌面环境，例如 GNOME、KDE、LXDE/LXQt、Xfce、MATE、Budgie 或 Unity，完整流程会跳过 GNOME desktop 和 GRD 提问。

启用 GRD 时，脚本会：

- 安装所需的 `gnome-remote-desktop` 和 `openssl`
- 准备 system GRD TLS 证书和私钥
- 配置 system RDP 认证方式
- 使用 `grdctl` 的交互式 prompt 设置系统级 RDP gateway 用户名和密码，避免把密码放进进程参数
- 启用 system RDP
- 启用/启动 GDM 和 `gnome-remote-desktop.service`
- 启动后检查 system RDP 是否显示 enabled；如果没有，会自动重试 enable 并重启服务一次
- 检查 TCP/3389 是否处于监听状态
- 按确认结果写入 UFW `3389/tcp` 放行规则
- 打印本机连接地址；可用时包括 Tailscale 地址
- 把同样的连接地址写入 manual follow-up items

正确检查命令：

```bash
sudo grdctl --system status
sudo systemctl status gnome-remote-desktop.service --no-pager -l
sudo ss -ntlp | grep ':3389'
sudo ufw status
```

不要用 `sudo grdctl status` 检查 Remote Login。那个命令检查的是 root 用户的 Desktop Sharing 模式，不是 system Remote Login。

### Microsoft Remote Desktop flags

Microsoft Remote Desktop / mstsc 连接 GRD 时常用这些 flag：

```text
use redirection server name:i:1
enablecredsspsupport:i:0
authentication level:i:0
```

`authentication level:i:0` 这类放宽项只应在 Tailscale、VPN、SSH tunnel 等可信链路中使用。

## 可选大型或专用组件

### TeX Live / LaTeX

TeX Live 默认不安装。它使用 Ubuntu apt 包，包含 `texlive-latex-recommended`、`texlive-latex-extra`、`texlive-fonts-recommended`、`texlive-xetex`、`texlive-luatex`、`texlive-lang-chinese`、`texlive-bibtex-extra`、`texlive-extra-utils`、`biber`、`latexmk` 和 `chktex`。

安装后检查：

```bash
pdflatex --version
xelatex --version
lualatex --version
latexmk -v
biber --version
chktex --version
kpsewhich ctex.sty
```

### VM guest tools

VM guest tools 和宿主机虚拟化工具分开。它只适合虚拟机内部，默认 No。

### Hardware and monitoring tools

安装 `lm-sensors`、`pciutils`、`usbutils`、`smartmontools`、`nvme-cli`、`hdparm`、`fio`、`iotop`、`iftop`、`powertop` 等工具。若 multiverse 已启用，也会安装 GPU 监控工具 `nvtop`。可运行：

```bash
sudo sensors-detect --auto
```

### Server/security tools

安装 `ufw`、`fail2ban`、`unattended-upgrades`、`needrestart`、`apt-listchanges`、`chrony`、`nftables`、`iptables` 和 `openvpn` 等工具。启用 UFW 前会先放行 SSH。

## 会修改或创建的文件

用户级文件：

```text
~/.bashrc
~/.zshrc
~/.nanorc
~/.tmux.conf
~/.config/user-dirs.dirs
~/.oh-my-zsh/
~/.nvm/
~/.local/bin/
~/ubuntu_dev_bootstrap_YYYYMMDD-HHMMSS.log
```

系统级文件和目录可能包括：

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
/etc/cloud/cloud.cfg.d/99-ubuntu-dev-bootstrap-preserve-hostname.cfg
/etc/default/grub
/var/lib/gnome-remote-desktop/.local/share/gnome-remote-desktop/certificates/
```

编辑很多已有文件前会创建备份，备份名通常包含时间戳或 `.bak` 后缀。

## 日志和结束行为

每次运行都会在目标用户 home 目录写入日志：

```text
~/ubuntu_dev_bootstrap_YYYYMMDD-HHMMSS.log
```

成功结束时，脚本会询问是否删除本次日志。默认 No。没有 TTY 时会保留日志。

失败退出时不会删除日志。

## 排查命令

```bash
bash -n ubuntu_dev_bootstrap.sh
bash ubuntu_dev_bootstrap.sh --help
bash ubuntu_dev_bootstrap.sh --list-steps
bash ubuntu_dev_bootstrap.sh --step grd
bash ubuntu_dev_bootstrap.sh --step quality-cli
bash ubuntu_dev_bootstrap.sh --step docker-login
bash ubuntu_dev_bootstrap.sh --step nvidia-driver
bash ubuntu_dev_bootstrap.sh --step nvidia-container
```

查看网络地址：

```bash
ip addr
hostname -I
tailscale ip -4
tailscale ip -6
```

检查 NVIDIA GPU / Docker runtime：

```bash
nvidia-smi
sudo docker info --format '{{json .Runtimes}}'
sudo docker run --rm --runtime=nvidia --gpus all ubuntu nvidia-smi
```

检查 apt 状态：

```bash
sudo apt update
sudo apt install -f
sudo dpkg --configure -a
```
