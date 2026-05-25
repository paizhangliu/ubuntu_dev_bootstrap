#!/usr/bin/env bash
# Ubuntu general-purpose developer bootstrap script.
# Run as a normal user, not with sudo:
#   bash ubuntu_dev_bootstrap.sh

# Normalize common broken SSH locale values such as LC_CTYPE=UTF-8 before
# child shells/tools start. Ubuntu provides C.UTF-8 by default.
if [[ "${LC_ALL:-}" == "UTF-8" ]]; then
  unset LC_ALL
fi
if [[ -z "${LANG:-}" || "${LANG:-}" == "UTF-8" ]]; then
  export LANG=C.UTF-8
fi
if [[ -z "${LC_CTYPE:-}" || "${LC_CTYPE:-}" == "UTF-8" ]]; then
  export LC_CTYPE=C.UTF-8
fi

set -Eeuo pipefail
IFS=$'\n\t'

SKIP_APT_UPDATE=0
ACTIVE_TERMINAL_PROXY=""
TERMINAL_PROXY_CLEARED=0
RUN_STEP=""
STATUS_MODE=0
LIST_STEPS=0
SSH_HELPER_MODE=0
SSH_HELPER_USER=""
SSH_HELPER_HOST=""
SSH_HELPER_PORT="22"
SSH_HELPER_PUBKEY=""
SSH_HELPER_REMOTE_PATH="/tmp/ubuntu_dev_bootstrap.sh"
SSH_HELPER_REMOTE_ARGS=""
SSH_HELPER_INSTALL_KEY=""
DOCUMENT_MEDIA_RESTRICTED_NOTICE_SHOWN=0
declare -a POST_INSTALL_NOTES=()
declare -a TMP_FILES=()

while [[ $# -gt 0 ]]; do
  arg="$1"
  case "$arg" in
    --step)
      shift
      if [[ $# -eq 0 ]]; then
        echo "--step requires a step name. Use --list-steps to see available steps." >&2
        exit 2
      fi
      RUN_STEP="$1"
      shift
      ;;
    --ssh)
      SSH_HELPER_MODE=1
      shift
      ;;
    --status)
      STATUS_MODE=1
      shift
      ;;
    --list-steps)
      LIST_STEPS=1
      shift
      ;;
    --help)
      cat <<'HELP'
Usage: bash ubuntu_dev_bootstrap.sh
       bash ubuntu_dev_bootstrap.sh --step STEP
       bash ubuntu_dev_bootstrap.sh --status
       bash ubuntu_dev_bootstrap.sh --ssh
       bash ubuntu_dev_bootstrap.sh --list-steps

Remote SSH examples:
  Interactive SSH remote-run mode from your local machine:
    bash ubuntu_dev_bootstrap.sh --ssh

  Manual copy + run with a TTY:
    scp ubuntu_dev_bootstrap.sh user@host:/tmp/
    ssh -tt user@host 'bash /tmp/ubuntu_dev_bootstrap.sh'

Options:
  --step STEP     run one named step, then exit
  --status        run status checks, refreshing apt metadata when possible, then exit
  --ssh           copy this script to a remote host and start it with ssh -tt
  --list-steps    print supported step names and exit
  --help          print this help and exit

Supported target releases:
  Ubuntu 22.04, 24.04, and 26.04 only. Other releases refuse to run.

Environment:
  CODEX_ACCESS_TOKEN or OPENAI_API_KEY can be used for Codex CLI auth prompts
  CLAUDE_CODE_OAUTH_TOKEN, ANTHROPIC_API_KEY, ANTHROPIC_AUTH_TOKEN, or cloud-provider
    Claude env vars can be used instead of interactive Claude Code login

Single-step examples:
  bash ubuntu_dev_bootstrap.sh --list-steps
  bash ubuntu_dev_bootstrap.sh --status
  bash ubuntu_dev_bootstrap.sh --step node
  bash ubuntu_dev_bootstrap.sh --step ai-clis
  bash ubuntu_dev_bootstrap.sh --step nvidia-driver
  bash ubuntu_dev_bootstrap.sh --step nvidia-container
  bash ubuntu_dev_bootstrap.sh --step texlive

Dependency note:
  TLDR is installed by the quality-of-life CLI extras step via pipx. If pipx is missing,
  TLDR is skipped without prompting. Install the Python/pipx stack first.
  Codex CLI is installed with npm. If npm/Node.js is not available with a user-writable
  global prefix, the Codex install prompt is skipped. Install Node.js via nvm first.
  Claude Code uses the Anthropic apt repository by default; npm is only needed for
  its npm fallback path.
  TeX Live is optional and defaults to No; it is a large download.
  On successful completion, the script asks whether to delete this run's log file; default is No.
HELP
      exit 0
      ;;
    *)
      echo "Unknown argument: $arg" >&2
      exit 2
      ;;
  esac
done

if [[ "$STATUS_MODE" -eq 1 && -n "$RUN_STEP" ]]; then
  echo "--status cannot be combined with --step." >&2
  exit 2
fi
if [[ "$STATUS_MODE" -eq 1 && "$SSH_HELPER_MODE" -eq 1 ]]; then
  echo "--status cannot be combined with --ssh." >&2
  exit 2
fi

if [[ "$LIST_STEPS" -eq 1 ]]; then
  cat <<'STEPS'
Available steps for --step STEP:
  preflight
  status
  proxy
  apt-mirror
  nopasswd-root
  grub
  foundation
  ubuntu-repos
  rename-home-dirs
  hostname
  tailscale
  common-cli
  compiler-debug
  python
  node
  oh-my-zsh
  shell-configs
  quality-cli
  tldr
  vscode
  vscode-tunnel
  github
  ai-clis
  codex
  claude-code
  gcloud
  languages
  database
  docker
  docker-login
  nvidia-driver
  nvidia-container
  virtualization
  autotools-packaging
  kernel-fs
  admin-recovery
  vm-guest-tools
  hardware
  server-security
  document-media
  texlive
  desktop
  grd
  chrome
STEPS
  exit 0
fi

log()  { printf '\033[1;32m[+]\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[!]\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31m[x]\033[0m %s\n' "$*" >&2; exit 1; }

ubuntu_os_release_value() {
  local key="$1"
  local value=""
  if [[ -r /etc/os-release ]]; then
    value="$(awk -F= -v key="$key" '$1 == key { gsub(/^"|"$/, "", $2); print $2; exit }' /etc/os-release)"
  fi
  printf '%s' "$value"
}

ubuntu_version_id() {
  ubuntu_os_release_value VERSION_ID
}

ubuntu_pretty_name() {
  local pretty=""
  pretty="$(ubuntu_os_release_value PRETTY_NAME)"
  printf '%s' "${pretty:-unknown}"
}

ubuntu_release_is() {
  [[ "$(ubuntu_version_id)" == "$1" ]]
}

ubuntu_release_at_least() {
  local version=""
  version="$(ubuntu_version_id)"
  [[ -n "$version" ]] || return 1
  dpkg --compare-versions "$version" ge "$1"
}

assert_supported_ubuntu_release() {
  local id version pretty
  id="$(ubuntu_os_release_value ID)"
  version="$(ubuntu_version_id)"
  pretty="$(ubuntu_pretty_name)"

  if [[ "$id" != "ubuntu" ]]; then
    die "Unsupported OS: ${pretty}. This script only supports Ubuntu 22.04, 24.04, and 26.04."
  fi

  case "$version" in
    22.04|24.04|26.04)
      log "Supported Ubuntu release detected: ${pretty}."
      ;;
    *)
      die "Unsupported Ubuntu release: ${pretty} (VERSION_ID=${version:-unknown}). Supported releases: Ubuntu 22.04, 24.04, and 26.04."
      ;;
  esac
}
SECTION_PREFACE_LABEL=""
section() {
  local label="$*"
  if [[ -n "${SECTION_PREFACE_LABEL:-}" ]]; then
    if [[ "$SECTION_PREFACE_LABEL" == "$label" ]]; then
      SECTION_PREFACE_LABEL=""
      return 0
    fi
    SECTION_PREFACE_LABEL=""
  fi
  printf '\n\033[1;36m==> %s\033[0m\n' "$label"
}

join_words() {
  local IFS=' '
  printf '%s' "$*"
}

add_note() {
  POST_INSTALL_NOTES+=("$*")
}

print_post_install_notes() {
  if [[ ${#POST_INSTALL_NOTES[@]} -eq 0 ]]; then
    return
  fi
  section "manual follow-up items"
  local note
  for note in "${POST_INSTALL_NOTES[@]}"; do
    printf '  - %s\n' "$note"
  done
}

prompt_delete_log_on_success() {
  [[ -n "${LOG_FILE:-}" && -f "$LOG_FILE" ]] || return 0

  if [[ "${HAVE_TTY:-0}" -ne 1 ]]; then
    log "Kept log file: $LOG_FILE (no TTY available to ask about deletion)."
    return 0
  fi

  # Default is No so completed runs keep the log for audit/debugging.
  if ask_yn "Run completed successfully. Delete this run's log file now? (${LOG_FILE})" "N"; then
    rm -f -- "$LOG_FILE" || warn "Could not delete log file: $LOG_FILE"
    printf '\033[1;32m[+]\033[0m Deleted log file: %s\n' "$LOG_FILE" >&4
  else
    log "Kept log file: $LOG_FILE"
  fi
}

finish_success() {
  local print_done_section="${1:-Y}"
  if [[ "$print_done_section" == "Y" ]]; then
    section "done"
  fi
  print_post_install_notes
  prompt_delete_log_on_success
}

SUDO_KEEPALIVE_PID=""
register_tmp_file() {
  TMP_FILES+=("$1")
}

cleanup() {
  if [[ -n "${SUDO_KEEPALIVE_PID:-}" ]]; then
    kill "$SUDO_KEEPALIVE_PID" >/dev/null 2>&1 || true
  fi
  local tmp
  for tmp in "${TMP_FILES[@]:-}"; do
    [[ -n "$tmp" ]] || continue
    rm -f -- "$tmp" >/dev/null 2>&1 || true
  done
}
trap cleanup EXIT
trap 'die "Failed at line $LINENO: $BASH_COMMAND"' ERR

helper_open_tty() {
  if { exec 5</dev/tty; } 2>/dev/null && { exec 6>/dev/tty; } 2>/dev/null; then
    return 0
  fi
  exec 5<&0
  exec 6>&1
}

helper_prompt_read() {
  local __var="$1"
  local prompt="$2"
  local default="${3:-}"
  local answer=""

  if [[ ! -t 5 && -z "$default" ]]; then
    die "Missing required SSH remote-run mode input: $prompt"
  fi

  printf '%s' "$prompt" >&6
  IFS= read -r -u 5 answer || answer=""
  printf -v "$__var" '%s' "${answer:-$default}"
}

helper_ask_yn() {
  local prompt="$1"
  local default="${2:-N}"
  local suffix answer

  case "$default" in
    [Yy]) suffix="[Y/n]" ;;
    *)    suffix="[y/N]" ;;
  esac

  while true; do
    printf '%s %s ' "$prompt" "$suffix" >&6
    if ! IFS= read -r -u 5 answer; then
      die "No input received for prompt: $prompt"
    fi
    answer="${answer:-$default}"
    case "$answer" in
      [Yy]) return 0 ;;
      [Nn]) return 1 ;;
      *) echo "Please answer y or n." >&6 ;;
    esac
  done
}

helper_run_tty() {
  if [[ -r /dev/tty ]]; then
    "$@" </dev/tty
  else
    "$@"
  fi
}

helper_shell_quote() {
  local s="$1"
  printf "'%s'" "${s//\'/\'\\\'\'}"
}

helper_default_pubkey() {
  local key
  for key in \
    "$HOME/.ssh/id_ed25519.pub" \
    "$HOME/.ssh/id_ecdsa.pub" \
    "$HOME/.ssh/id_rsa.pub"; do
    if [[ -f "$key" ]]; then
      printf '%s' "$key"
      return 0
    fi
  done
  return 1
}

helper_generate_ssh_key_if_requested() {
  local key_path="$HOME/.ssh/id_ed25519"
  if [[ -f "${key_path}.pub" ]]; then
    SSH_HELPER_PUBKEY="${key_path}.pub"
    return 0
  fi

  warn "No local SSH public key was found under ~/.ssh/."
  if helper_ask_yn "Generate a new local ed25519 SSH key now?" "N"; then
    mkdir -p "$HOME/.ssh"
    chmod 700 "$HOME/.ssh" || true
    local comment
    comment="${USER:-user}@$(hostname 2>/dev/null || echo local)-ubuntu-dev-bootstrap"
    helper_run_tty ssh-keygen -t ed25519 -f "$key_path" -C "$comment"
    SSH_HELPER_PUBKEY="${key_path}.pub"
    log "Generated local public key: $SSH_HELPER_PUBKEY"
    return 0
  fi

  return 1
}

helper_install_pubkey() {
  local remote="$1"
  local port="$2"
  local pubkey="$3"

  [[ -f "$pubkey" ]] || die "Public key file not found: $pubkey"
  command -v ssh >/dev/null 2>&1 || die "ssh is required for the SSH remote-run mode."

  section "install local SSH public key"
  log "Installing public key to ${remote}: ~/.ssh/authorized_keys"
  log "Public key: $pubkey"

  if command -v ssh-copy-id >/dev/null 2>&1; then
    if helper_run_tty ssh-copy-id -i "$pubkey" -p "$port" "$remote"; then
      log "ssh-copy-id completed."
      log "Public key installation step finished."
      return 0
    fi
    warn "ssh-copy-id failed; falling back to an authorized_keys append over ssh."
  else
    warn "ssh-copy-id is not installed; falling back to an authorized_keys append over ssh."
  fi

  ssh -p "$port" "$remote" 'umask 077; mkdir -p ~/.ssh; touch ~/.ssh/authorized_keys; chmod 700 ~/.ssh; chmod 600 ~/.ssh/authorized_keys; tmp=$(mktemp); cat > "$tmp"; if ! grep -qxF -f "$tmp" ~/.ssh/authorized_keys; then cat "$tmp" >> ~/.ssh/authorized_keys; printf "\n" >> ~/.ssh/authorized_keys; fi; rm -f "$tmp"' < "$pubkey"

  log "Public key installation step finished."
}

run_ssh_remote_helper() {
  helper_open_tty
  section "SSH remote run"

  command -v ssh >/dev/null 2>&1 || die "ssh is required on the local machine."
  command -v scp >/dev/null 2>&1 || die "scp is required on the local machine."

  local script_path="${BASH_SOURCE[0]}"
  if [[ ! -f "$script_path" ]]; then
    die "SSH remote-run mode needs a real script file path. Save ubuntu_dev_bootstrap.sh locally, then run: bash ubuntu_dev_bootstrap.sh --ssh"
  fi
  script_path="$(cd "$(dirname "$script_path")" && pwd)/$(basename "$script_path")"

  local default_user="${USER:-}"
  if [[ -z "$default_user" ]]; then
    default_user="$(id -un 2>/dev/null || true)"
  fi

  if [[ -n "$SSH_HELPER_HOST" && "$SSH_HELPER_HOST" == *@* && -z "$SSH_HELPER_USER" ]]; then
    SSH_HELPER_USER="${SSH_HELPER_HOST%@*}"
    SSH_HELPER_HOST="${SSH_HELPER_HOST#*@}"
  fi

  helper_prompt_read SSH_HELPER_USER "Remote SSH user [${SSH_HELPER_USER:-$default_user}]: " "${SSH_HELPER_USER:-$default_user}"
  helper_prompt_read SSH_HELPER_HOST "Remote SSH host/IP: " "$SSH_HELPER_HOST"
  helper_prompt_read SSH_HELPER_PORT "Remote SSH port [${SSH_HELPER_PORT:-22}]: " "${SSH_HELPER_PORT:-22}"
  helper_prompt_read SSH_HELPER_REMOTE_PATH "Remote script path [${SSH_HELPER_REMOTE_PATH:-/tmp/ubuntu_dev_bootstrap.sh}]: " "${SSH_HELPER_REMOTE_PATH:-/tmp/ubuntu_dev_bootstrap.sh}"
  helper_prompt_read SSH_HELPER_REMOTE_ARGS "Remote bootstrap arguments, e.g. --step node [empty]: " "$SSH_HELPER_REMOTE_ARGS"

  [[ -n "$SSH_HELPER_USER" ]] || die "Remote SSH user is required."
  [[ -n "$SSH_HELPER_HOST" ]] || die "Remote SSH host/IP is required."
  [[ "$SSH_HELPER_PORT" =~ ^[0-9]+$ ]] || die "Remote SSH port must be numeric."

  local remote="${SSH_HELPER_USER}@${SSH_HELPER_HOST}"

  cat >&6 <<EOF_HELPER

This helper will:
  1. optionally install your local SSH public key on ${remote},
  2. copy ${script_path} to ${remote}:${SSH_HELPER_REMOTE_PATH},
  3. run it with: ssh -tt -p ${SSH_HELPER_PORT} ${remote} 'bash ${SSH_HELPER_REMOTE_PATH} ${SSH_HELPER_REMOTE_ARGS}'

EOF_HELPER

  local do_install_key=""
  case "${SSH_HELPER_INSTALL_KEY:-}" in
    [Yy]|yes|YES|true|TRUE|1) do_install_key=1 ;;
    [Nn]|no|NO|false|FALSE|0) do_install_key=0 ;;
  esac
  if [[ -z "$do_install_key" ]]; then
    if helper_ask_yn "Install this machine's SSH public key on the remote host first?" "Y"; then
      do_install_key=1
    else
      do_install_key=0
    fi
  elif [[ "$do_install_key" -eq 1 ]]; then
    log "SSH remote-run mode public-key install: enabled by environment setting."
  else
    log "SSH remote-run mode public-key install: disabled by environment setting."
  fi

  if [[ "$do_install_key" -eq 1 ]]; then
    if [[ -z "$SSH_HELPER_PUBKEY" ]]; then
      SSH_HELPER_PUBKEY="$(helper_default_pubkey || true)"
    fi
    if [[ -z "$SSH_HELPER_PUBKEY" ]]; then
      helper_generate_ssh_key_if_requested || die "No public key selected; cannot install a key. Choose not to install a key, or create ~/.ssh/id_ed25519.pub before rerunning --ssh."
    else
      helper_prompt_read SSH_HELPER_PUBKEY "Local public key to install [${SSH_HELPER_PUBKEY}]: " "$SSH_HELPER_PUBKEY"
    fi
    helper_install_pubkey "$remote" "$SSH_HELPER_PORT" "$SSH_HELPER_PUBKEY"
  fi

  if ssh -p "$SSH_HELPER_PORT" -o BatchMode=yes -o ConnectTimeout=8 "$remote" true >/dev/null 2>&1; then
    log "Passwordless SSH test succeeded for ${remote}."
  else
    warn "Passwordless SSH test did not succeed. scp/ssh may still ask for a password or key passphrase."
  fi

  section "copy bootstrap script"
  local remote_dir quoted_remote_dir
  remote_dir="$(dirname "$SSH_HELPER_REMOTE_PATH")"
  if [[ -n "$remote_dir" && "$remote_dir" != "." ]]; then
    quoted_remote_dir="$(helper_shell_quote "$remote_dir")"
    log "Ensuring remote directory exists: ${remote}:${remote_dir}"
    helper_run_tty ssh -p "$SSH_HELPER_PORT" "$remote" "mkdir -p ${quoted_remote_dir}"
  fi
  log "Copying script to ${remote}:${SSH_HELPER_REMOTE_PATH}"
  helper_run_tty scp -P "$SSH_HELPER_PORT" "$script_path" "${remote}:${SSH_HELPER_REMOTE_PATH}"

  section "run remote bootstrap"
  local quoted_path remote_cmd
  quoted_path="$(helper_shell_quote "$SSH_HELPER_REMOTE_PATH")"
  remote_cmd="chmod +x ${quoted_path} && bash ${quoted_path}"
  if [[ -n "$SSH_HELPER_REMOTE_ARGS" ]]; then
    remote_cmd+=" ${SSH_HELPER_REMOTE_ARGS}"
  fi

  log "Starting remote bootstrap. Use Ctrl-C to interrupt the SSH session if needed."
  log "Remote command: $remote_cmd"
  helper_run_tty ssh -tt -p "$SSH_HELPER_PORT" "$remote" "$remote_cmd"
}

if [[ "$SSH_HELPER_MODE" -eq 1 ]]; then
  run_ssh_remote_helper
  exit 0
fi

assert_supported_ubuntu_release

if [[ "${EUID}" -eq 0 ]]; then
  die "Do not run this script with sudo/root. Run it as your normal user; it will call sudo when needed."
fi

if ! command -v sudo >/dev/null 2>&1 && [[ "$STATUS_MODE" -ne 1 ]]; then
  die "sudo is required. Install/configure sudo first, then rerun this script."
fi

TARGET_USER="$(id -un)"
TARGET_HOME="$(getent passwd "$TARGET_USER" 2>/dev/null | awk -F: '{print $6; exit}' || true)"
TARGET_HOME="${TARGET_HOME:-$HOME}"
ORIGINAL_HOME="${HOME:-}"
if [[ -n "$ORIGINAL_HOME" && "$ORIGINAL_HOME" != "$TARGET_HOME" ]]; then
  warn "HOME is '$ORIGINAL_HOME' but the target user's home is '$TARGET_HOME'; exporting HOME=$TARGET_HOME so git/pipx/npm/nvm credentials and config go to the intended account."
  export HOME="$TARGET_HOME"
fi
APT_UPDATED=0
APT_UPDATE_ATTEMPTED=0
APT_UPDATE_FAILURE_WARNED=0
APT_UNAVAILABLE_RECHECK_DONE=0
HAVE_TTY=0

# Use /dev/tty for prompts and interactive commands when available. This keeps
# prompts separate from stdin and works both when the script is copied to the host
# and when it is streamed over SSH with a TTY.
if { exec 3</dev/tty; } 2>/dev/null && { exec 4>/dev/tty; } 2>/dev/null; then
  HAVE_TTY=1
else
  exec 3</dev/null
  exec 4>&1
fi

if [[ "$HAVE_TTY" -eq 0 && "$STATUS_MODE" -ne 1 ]]; then
  die "This script is interactive and requires a TTY. Use ssh -tt for remote runs."
fi

LOG_FILE="${LOG_FILE:-$TARGET_HOME/ubuntu_dev_bootstrap_$(date +%Y%m%d-%H%M%S).log}"
mkdir -p "$(dirname "$LOG_FILE")" || true
exec > >(tee -a "$LOG_FILE") 2>&1
log "Logging to $LOG_FILE"

prompt_read() {
  local __var="$1"
  local prompt="$2"
  local default="${3:-}"
  local answer=""
  printf '%s' "$prompt" >&4
  IFS= read -r -u 3 answer || answer=""
  printf -v "$__var" '%s' "${answer:-$default}"
}

prompt_secret() {
  local __var="$1"
  local prompt="$2"
  local answer=""
  printf '%s' "$prompt" >&4
  if [[ -t 3 ]]; then
    stty -echo <&3 || true
  fi
  IFS= read -r -u 3 answer || answer=""
  if [[ -t 3 ]]; then
    stty echo <&3 || true
  fi
  printf '\n' >&4
  printf -v "$__var" '%s' "$answer"
}

run_with_tty() {
  if [[ "$HAVE_TTY" -eq 1 ]]; then
    "$@" </dev/tty
  else
    "$@"
  fi
}

prepare_prompt_line() {
  [[ "${HAVE_TTY:-0}" -eq 1 ]] || return 0
  # Browser terminals and tmux can leave the cursor mid-line after apt hooks.
  # Give tee a tiny chance to flush, then restart the prompt on a clean line.
  sleep 0.02
  printf '\r\033[K' >&4
}

start_sudo_keepalive() {
  # Keep sudo credentials fresh during long installs without prompting again.
  while true; do
    sudo -n true >/dev/null 2>&1 || true
    sleep 60
  done &
  SUDO_KEEPALIVE_PID=$!
}

try_timeout() {
  local seconds="$1"
  shift
  if command -v timeout >/dev/null 2>&1; then
    timeout --foreground "${seconds}s" "$@"
  else
    "$@"
  fi
}

ensure_sudo() {
  section "sudo authentication"

  if sudo -n true >/dev/null 2>&1; then
    log "sudo credentials are already valid or NOPASSWD sudo is enabled."
    return 0
  fi


  if [[ "$HAVE_TTY" -ne 1 ]]; then
    die "sudo needs a password but no TTY is available. Re-run with a TTY, e.g. ssh -tt."
  fi

  log "sudo password may be requested now."
  run_with_tty sudo -v
  log "sudo authentication succeeded."
}

ask_yn() {
  local prompt="$1"
  local default="${2:-N}"
  local suffix answer

  case "$default" in
    [Yy]) suffix="[Y/n]" ;;
    *)    suffix="[y/N]" ;;
  esac

  while true; do
    prepare_prompt_line
    printf '%s %s ' "$prompt" "$suffix" >&4
    if ! IFS= read -r -u 3 answer; then
      die "No input received for prompt: $prompt"
    fi
    answer="${answer:-$default}"
    case "$answer" in
      [Yy]) return 0 ;;
      [Nn]) return 1 ;;
      *) echo "Please answer y or n." >&4 ;;
    esac
  done
}

ask_step_yn() {
  local label="$1"
  local prompt="$2"
  local default="${3:-N}"

  SECTION_PREFACE_LABEL=""
  section "$label"
  if ask_yn "$prompt" "$default"; then
    SECTION_PREFACE_LABEL="$label"
    return 0
  fi
  return 1
}

has_systemd() {
  [[ -d /run/systemd/system ]] && command -v systemctl >/dev/null 2>&1
}

cmd_exists() {
  command -v "$1" >/dev/null 2>&1
}

pkg_installed() {
  dpkg-query -W -f='${db:Status-Abbrev}\n' "$1" 2>/dev/null | grep -q '^ii '
}

user_in_group() {
  local group="$1"
  id -nG "$TARGET_USER" 2>/dev/null | tr ' ' '\n' | grep -qx "$group"
}

running_over_ssh() {
  [[ -n "${SSH_CONNECTION:-}" || -n "${SSH_TTY:-}" ]]
}


current_hostname() {
  local h=""
  if cmd_exists hostnamectl; then
    h="$(try_timeout 5 hostnamectl --static 2>/dev/null || true)"
  fi
  if [[ -z "$h" ]]; then
    h="$(hostname 2>/dev/null || true)"
  fi
  printf '%s' "$h"
}

normalize_hostname_input() {
  # Keep this conservative: lowercase and trim only. Invalid characters are
  # rejected rather than silently rewritten, so the Tailscale device name is
  # intentional and predictable.
  printf '%s' "$1" | tr '[:upper:]' '[:lower:]' | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//'
}

valid_short_hostname() {
  local h="$1"
  [[ ${#h} -ge 1 && ${#h} -le 63 ]] || return 1
  [[ "$h" =~ ^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$ ]]
}


maybe_preserve_hostname_for_cloud_init() {
  # Many cloud images let cloud-init manage the hostname. When we intentionally
  # set a hostname before Tailscale enrollment, preserve it across reboots.
  if [[ ! -d /etc/cloud && ! -f /etc/cloud/cloud.cfg ]]; then
    return
  fi

  if grep -RqsE '^[[:space:]]*preserve_hostname:[[:space:]]*true[[:space:]]*$' /etc/cloud/cloud.cfg /etc/cloud/cloud.cfg.d 2>/dev/null; then
    log "cloud-init already appears configured to preserve hostname."
    return
  fi

  if ask_yn "cloud-init detected. Preserve this hostname across reboots?" "Y"; then
    sudo mkdir -p /etc/cloud/cloud.cfg.d
    printf 'preserve_hostname: true\n' | sudo tee /etc/cloud/cloud.cfg.d/99-ubuntu-dev-bootstrap-preserve-hostname.cfg >/dev/null
    log "Wrote /etc/cloud/cloud.cfg.d/99-ubuntu-dev-bootstrap-preserve-hostname.cfg."
  else
    warn "cloud-init may reset the hostname on a future boot depending on the image/provider."
  fi
}

update_hosts_hostname() {
  local desired="$1"
  local hosts_file="/etc/hosts"
  local bak
  bak="/etc/hosts.ubuntu-dev-bootstrap.$(date +%Y%m%d-%H%M%S).bak"

  if [[ ! -e "$hosts_file" ]]; then
    warn "$hosts_file does not exist; skipping hosts update."
    return
  fi

  sudo cp -a "$hosts_file" "$bak"
  if sudo grep -qE '^127[.]0[.]1[.]1[[:space:]]+' "$hosts_file"; then
    sudo sed -i -E "s/^127[.]0[.]1[.]1[[:space:]].*/127.0.1.1\t${desired}/" "$hosts_file"
  else
    printf '127.0.1.1\t%s\n' "$desired" | sudo tee -a "$hosts_file" >/dev/null
  fi
  log "Updated $hosts_file for hostname resolution (backup: $bak)."
}

set_system_hostname() {
  local desired="$1"
  local current="${2:-}"

  if [[ "$current" == "$desired" ]]; then
    log "Hostname is already '$desired'; no change needed."
    return
  fi

  log "Setting system hostname to '$desired'."
  if cmd_exists hostnamectl && sudo hostnamectl set-hostname "$desired"; then
    :
  else
    warn "hostnamectl failed or is unavailable; falling back to /etc/hostname + hostname."
    printf '%s\n' "$desired" | sudo tee /etc/hostname >/dev/null
    sudo hostname "$desired" || true
  fi

  update_hosts_hostname "$desired"
  maybe_preserve_hostname_for_cloud_init

  local after=""
  after="$(current_hostname)"
  if [[ "$after" == "$desired" ]]; then
    log "Hostname is now '$desired'."
  else
    warn "Hostname command reports '$after' after the change; expected '$desired'. A reboot or environment-specific hostname manager may be involved."
  fi
}

configure_hostname_before_tailscale() {
  section "hostname before Tailscale registration"

  local current desired raw
  current="$(current_hostname)"
  log "Current hostname: ${current:-unknown}"

  if tailscale_logged_in; then
    warn "Tailscale already appears authenticated/running. Changing the OS hostname now may not rename the already-registered Tailscale device automatically."
  fi

  if [[ -n "$current" ]]; then
    local normalized_current
    normalized_current="$(normalize_hostname_input "$current")"
    if valid_short_hostname "$current"; then
      if ask_yn "Keep current hostname '$current' for Tailscale registration?" "Y"; then
        log "Keeping hostname '$current'."
        return
      fi
    elif [[ -n "$normalized_current" && "$normalized_current" != "$current" ]] && valid_short_hostname "$normalized_current"; then
      warn "Current hostname '$current' is not in the recommended short lowercase form."
      if ask_yn "Change hostname to normalized form '$normalized_current' before Tailscale registration?" "Y"; then
        set_system_hostname "$normalized_current" "$current"
        return
      fi
    else
      warn "Current hostname '$current' is not Tailscale/MagicDNS-friendly; please choose a short hostname."
    fi
  fi

  while true; do
    prompt_read raw "Enter desired short hostname for this machine: " ""
    desired="$(normalize_hostname_input "$raw")"
    if [[ -z "$desired" ]]; then
      warn "Empty hostname; leaving current hostname unchanged."
      return
    fi
    if valid_short_hostname "$desired"; then
      set_system_hostname "$desired" "$current"
      return
    fi
    echo "Invalid hostname. Use lowercase letters, digits, and hyphen only; 1-63 chars; no leading/trailing hyphen." >&4
  done
}

user_systemd_unit_exists() {
  local pattern="$1"
  command -v systemctl >/dev/null 2>&1 && try_timeout 5 systemctl --user list-unit-files 2>/dev/null | grep -Eq "$pattern"
}

sudoers_has_nopasswd() {
  # This is a best-effort check. It may miss very unusual sudoers layouts.
  try_timeout 5 sudo -l -U "$TARGET_USER" 2>/dev/null | grep -Eq 'NOPASSWD: ?ALL|\(ALL(:ALL)?\) NOPASSWD'
}

tailscale_installed() {
  cmd_exists tailscale || pkg_installed tailscale
}

tailscale_logged_in() {
  cmd_exists tailscale || return 1
  local json status
  json="$(try_timeout 5 tailscale status --json 2>/dev/null || true)"
  if grep -q '"BackendState"[[:space:]]*:[[:space:]]*"Running"' <<<"$json"; then
    return 0
  fi
  status="$(try_timeout 5 tailscale status 2>&1 || true)"
  [[ -n "$status" ]] && ! grep -qiE 'logged out|not logged in|needs login|stopped|no state|timeout' <<<"$status"
}

omz_installed() {
  [[ -s "$TARGET_HOME/.oh-my-zsh/oh-my-zsh.sh" ]]
}

nvm_installed() {
  [[ -s "$TARGET_HOME/.nvm/nvm.sh" ]]
}

gh_authenticated() {
  cmd_exists gh && try_timeout 8 gh auth status --hostname github.com >/dev/null 2>&1
}

docker_stack_ready() {
  cmd_exists docker && try_timeout 5 docker --version >/dev/null 2>&1 && try_timeout 8 docker compose version >/dev/null 2>&1
}

docker_credentials_detected() {
  local config="$TARGET_HOME/.docker/config.json"
  [[ -r "$config" ]] && grep -Eq 'index\.docker\.io|registry-1\.docker\.io|docker\.io|"credsStore"|"credHelpers"' "$config"
}

nvidia_pci_devices() {
  local vendor device class slot any=0
  if [[ -d /sys/bus/pci/devices ]]; then
    for vendor in /sys/bus/pci/devices/*/vendor; do
      [[ -r "$vendor" ]] || continue
      if ! grep -qi '^0x10de$' "$vendor"; then
        continue
      fi

      device="${vendor%/vendor}"
      class=""
      [[ -r "$device/class" ]] && class="$(<"$device/class")"
      case "$class" in
        0x03*|0x120000) ;;
        *) continue ;;
      esac

      slot="$(basename "$device")"
      if cmd_exists lspci; then
        lspci -s "$slot" 2>/dev/null || printf '%s class=%s\n' "$slot" "$class"
      else
        printf '%s class=%s\n' "$slot" "$class"
      fi
      any=1
    done
    [[ "$any" -eq 1 ]] && return 0
  fi

  if cmd_exists lspci; then
    lspci -nn 2>/dev/null | grep -Ei '^[0-9a-f:.]+[[:space:]]+(VGA compatible controller|3D controller|Display controller|Processing accelerators?):.*NVIDIA' || true
  fi
}

nvidia_gpu_detected() {
  [[ -n "$(nvidia_pci_devices)" ]]
}

nvidia_smi_ready() {
  cmd_exists nvidia-smi && try_timeout 8 nvidia-smi -L >/dev/null 2>&1
}

nvidia_smi_summary() {
  cmd_exists nvidia-smi || return 1
  try_timeout 8 nvidia-smi -L 2>/dev/null | head -n 4
}

nvidia_driver_loaded() {
  [[ -r /proc/driver/nvidia/version ]]
}

nvidia_driver_version_summary() {
  if nvidia_driver_loaded; then
    head -n 1 /proc/driver/nvidia/version
  elif cmd_exists modinfo; then
    modinfo -F version nvidia 2>/dev/null | head -n 1
  fi
}

nvidia_installed_package_summary() {
  dpkg-query -W -f='${db:Status-Abbrev} ${binary:Package} ${Version}\n' \
    'nvidia-driver-*' \
    'nvidia-utils-*' \
    'linux-modules-nvidia-*' \
    'nvidia-container-toolkit' \
    'nvidia-container-toolkit-base' \
    'libnvidia-container-tools' \
    'libnvidia-container1' 2>/dev/null | \
    awk '$1 ~ /^ii/ {print $2 "=" $3}' | sort -u
}

nvidia_installed_package_names() {
  dpkg-query -W -f='${db:Status-Abbrev} ${binary:Package}\n' \
    'nvidia-driver-*' \
    'nvidia-utils-*' \
    'linux-modules-nvidia-*' \
    'nvidia-container-toolkit' \
    'nvidia-container-toolkit-base' \
    'libnvidia-container-tools' \
    'libnvidia-container1' 2>/dev/null | \
    awk '$1 ~ /^ii/ {print $2}' | sort -u
}

nvidia_installed_driver_package_names() {
  dpkg-query -W -f='${db:Status-Abbrev} ${binary:Package}\n' \
    'nvidia-driver-*' \
    'nvidia-utils-*' \
    'linux-modules-nvidia-*' 2>/dev/null | \
    awk '$1 ~ /^ii/ {print $2}' | sort -u
}

nvidia_installed_driver_package() {
  dpkg-query -W -f='${db:Status-Abbrev} ${binary:Package}\n' 'nvidia-driver-*' 2>/dev/null | \
    awk '$1 ~ /^ii/ {print $2}' | sort -V | tail -n 1
}

nvidia_container_toolkit_installed() {
  cmd_exists nvidia-ctk || pkg_installed nvidia-container-toolkit
}

docker_nvidia_runtime_available() {
  cmd_exists docker || return 1
  local runtimes=""
  runtimes="$(try_timeout 10 docker info --format '{{json .Runtimes}}' 2>/dev/null || true)"
  if [[ -z "$runtimes" ]]; then
    runtimes="$(try_timeout 10 sudo -n docker info --format '{{json .Runtimes}}' 2>/dev/null || true)"
  fi
  grep -q '"nvidia"' <<<"$runtimes"
}

gcloud_authenticated() {
  cmd_exists gcloud && try_timeout 10 gcloud auth list --filter=status:ACTIVE --format='value(account)' 2>/dev/null | grep -q .
}

vscode_tunnel_service_detected() {
  [[ -f "$TARGET_HOME/.config/systemd/user/code-tunnel.service" ]] && return 0
  user_systemd_unit_exists 'code.*tunnel.*\.service|code-tunnel.*\.service'
}


gnome_desktop_present() {
  pkg_installed ubuntu-desktop || \
  pkg_installed ubuntu-desktop-minimal || \
  pkg_installed gnome-shell || \
  cmd_exists gnome-shell
}

desktop_environment_present() {
  gnome_desktop_present || \
  pkg_installed kde-plasma-desktop || \
  pkg_installed plasma-desktop || \
  pkg_installed kubuntu-desktop || \
  pkg_installed xubuntu-desktop || \
  pkg_installed lubuntu-desktop || \
  pkg_installed lxde || \
  pkg_installed lxde-core || \
  pkg_installed ubuntu-mate-desktop || \
  pkg_installed ubuntu-budgie-desktop || \
  pkg_installed ubuntu-unity-desktop || \
  pkg_installed budgie-desktop || \
  cmd_exists plasmashell || \
  cmd_exists startplasma-x11 || \
  cmd_exists startplasma-wayland || \
  cmd_exists xfce4-session || \
  cmd_exists startlxde || \
  cmd_exists lxsession || \
  cmd_exists lxqt-session || \
  cmd_exists mate-session || \
  cmd_exists cinnamon-session || \
  cmd_exists budgie-desktop || \
  cmd_exists unity-session
}

grd_installed() {
  cmd_exists grdctl || pkg_installed gnome-remote-desktop
}

grd_system_mode_supported() {
  cmd_exists grdctl || return 1
  try_timeout 5 grdctl --help 2>&1 | grep -q -- '--system'
}

grd_system_status() {
  cmd_exists grdctl || return 1
  grd_system_mode_supported || return 1
  try_timeout 6 sudo -n grdctl --system status 2>/dev/null || true
}

grd_service_active() {
  has_systemd && try_timeout 5 sudo -n systemctl is-active --quiet gnome-remote-desktop.service 2>/dev/null
}

grd_rdp_port_listening() {
  cmd_exists ss || return 1
  local listeners=""
  listeners="$(try_timeout 5 ss -H -ltn 2>/dev/null | awk '{print $4}' | grep -E '(^|[:.])3389$|[]]:3389$' || true)"
  [[ -n "$listeners" ]]
}

ufw_active() {
  cmd_exists ufw || return 1
  sudo -n ufw status 2>/dev/null | grep -qi '^Status:[[:space:]]*active'
}

ufw_allows_tcp_3389() {
  cmd_exists ufw || return 1
  sudo -n ufw status 2>/dev/null | grep -Eiq '3389(/tcp)?[[:space:]]+ALLOW'
}

codex_installed() {
  load_nvm_for_current_shell >/dev/null 2>&1 || true
  cmd_exists codex
}

codex_authenticated() {
  load_nvm_for_current_shell >/dev/null 2>&1 || true
  cmd_exists codex && try_timeout 8 codex login status >/dev/null 2>&1
}

claude_code_installed() {
  cmd_exists claude || pkg_installed claude-code
}

claude_code_authenticated() {
  [[ -n "${ANTHROPIC_API_KEY:-}" ]] && return 0
  [[ -n "${ANTHROPIC_AUTH_TOKEN:-}" ]] && return 0
  [[ -n "${CLAUDE_CODE_OAUTH_TOKEN:-}" ]] && return 0
  [[ -n "${CLAUDE_CODE_USE_BEDROCK:-}" || -n "${CLAUDE_CODE_USE_VERTEX:-}" || -n "${CLAUDE_CODE_USE_FOUNDRY:-}" ]] && return 0
  cmd_exists claude || return 1
  try_timeout 8 claude auth status >/dev/null 2>&1 && return 0
  [[ -s "${CLAUDE_CONFIG_DIR:-$TARGET_HOME/.claude}/.credentials.json" ]]
}

node_stack_ready() {
  nvm_installed || return 1
  npm_ready_for_global_tools || return 1
  cmd_exists pnpm || return 1
  cmd_exists yarn || return 1
}

python_pipx_tools_ready() {
  cmd_exists pipx || return 1
  local tool
  for tool in uv ruff black ipython; do
    if ! pipx list 2>/dev/null | grep -q "package ${tool} "; then
      return 1
    fi
  done
}

quality_cli_extras_ready() {
  cmd_exists tldr || [[ -x "$TARGET_HOME/.local/bin/tldr" ]]
}

omz_shell_ready() {
  omz_installed || return 1
  [[ -d "$TARGET_HOME/.oh-my-zsh/custom/plugins/zsh-autosuggestions" ]] || return 1
  [[ -d "$TARGET_HOME/.oh-my-zsh/custom/plugins/zsh-syntax-highlighting" ]] || return 1
  [[ -f "$TARGET_HOME/.zshrc" && -f "$TARGET_HOME/.nanorc" && -f "$TARGET_HOME/.tmux.conf" ]]
}

github_setup_ready() {
  cmd_exists git || return 1
  [[ -n "$(git config --global --get user.name 2>/dev/null || true)" ]] || return 1
  [[ -n "$(git config --global --get user.email 2>/dev/null || true)" ]] || return 1
  gh_authenticated
}

ai_coding_clis_ready() {
  codex_installed && codex_authenticated && claude_code_installed && claude_code_authenticated
}

ai_coding_clis_installed() {
  codex_installed && claude_code_installed
}

docker_step_ready() {
  docker_stack_ready && user_in_group docker
}

grd_ready() {
  gnome_desktop_present && grd_installed && grd_system_mode_supported && grd_service_active && grd_rdp_enabled && grd_rdp_port_listening
}


shell_quote_single() {
  local s="$1"
  s=${s//\'/\'\\\'\'}
  printf "'%s'" "$s"
}

normalize_proxy_uri() {
  local uri="$1"
  uri="$(printf '%s' "$uri" | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//')"
  [[ -z "$uri" ]] && return 1
  case "$uri" in
    http://*|https://*|socks4://*|socks5://*|socks5h://*) ;;
    *) uri="http://${uri}" ;;
  esac
  printf '%s' "$uri"
}

current_proxy_value() {
  local var
  for var in https_proxy http_proxy all_proxy HTTPS_PROXY HTTP_PROXY ALL_PROXY; do
    if [[ -n "${!var:-}" ]]; then
      printf '%s' "${!var}"
      return 0
    fi
  done
  return 1
}

print_current_proxy_env() {
  local var any=0
  for var in http_proxy https_proxy all_proxy ftp_proxy no_proxy HTTP_PROXY HTTPS_PROXY ALL_PROXY FTP_PROXY NO_PROXY; do
    if [[ -n "${!var:-}" ]]; then
      printf '  %s=%s\n' "$var" "${!var}"
      any=1
    fi
  done
  [[ "$any" -eq 1 ]]
}

apply_terminal_proxy_current() {
  local uri="$1"
  local no_proxy_value="${no_proxy:-${NO_PROXY:-localhost,127.0.0.1,::1}}"
  export http_proxy="$uri"
  export https_proxy="$uri"
  export all_proxy="$uri"
  export HTTP_PROXY="$uri"
  export HTTPS_PROXY="$uri"
  export ALL_PROXY="$uri"
  export no_proxy="$no_proxy_value"
  export NO_PROXY="$no_proxy_value"
  ACTIVE_TERMINAL_PROXY="$uri"
  TERMINAL_PROXY_CLEARED=0
}

clear_terminal_proxy_current() {
  unset http_proxy https_proxy all_proxy ftp_proxy no_proxy HTTP_PROXY HTTPS_PROXY ALL_PROXY FTP_PROXY NO_PROXY
  ACTIVE_TERMINAL_PROXY=""
  TERMINAL_PROXY_CLEARED=1
}

write_terminal_proxy_shell_config() {
  local uri="$1"
  local no_proxy_value="${no_proxy:-${NO_PROXY:-localhost,127.0.0.1,::1}}"
  local q_uri q_no_proxy rc
  q_uri="$(shell_quote_single "$uri")"
  q_no_proxy="$(shell_quote_single "$no_proxy_value")"
  for rc in "$TARGET_HOME/.bashrc" "$TARGET_HOME/.zshrc"; do
    replace_managed_block "$rc" "ubuntu-dev-bootstrap-proxy" <<EOF_PROXY_BLOCK
# Terminal proxy managed by ubuntu-dev-bootstrap
export http_proxy=$q_uri
export https_proxy=$q_uri
export all_proxy=$q_uri
export HTTP_PROXY=$q_uri
export HTTPS_PROXY=$q_uri
export ALL_PROXY=$q_uri
export no_proxy=$q_no_proxy
export NO_PROXY=$q_no_proxy
EOF_PROXY_BLOCK
  done
  log "Wrote managed terminal proxy block to ~/.bashrc and ~/.zshrc."
}

clear_terminal_proxy_shell_config() {
  remove_managed_block "$TARGET_HOME/.bashrc" "ubuntu-dev-bootstrap-proxy"
  remove_managed_block "$TARGET_HOME/.zshrc" "ubuntu-dev-bootstrap-proxy"
  log "Removed managed terminal proxy blocks from ~/.bashrc and ~/.zshrc if present."
}

set_terminal_proxy_flow() {
  local input uri
  prompt_read input "Proxy URL [http://127.0.0.1:7897]: " "http://127.0.0.1:7897"
  uri="$(normalize_proxy_uri "$input")" || die "Invalid proxy URL: $input"
  apply_terminal_proxy_current "$uri"
  write_terminal_proxy_shell_config "$uri"
  log "Terminal proxy enabled for this run: $uri"
}

configure_terminal_proxy() {
  section "terminal proxy"

  local current choice

  current="$(current_proxy_value || true)"
  if [[ -n "$current" ]]; then
    log "Existing proxy-related environment variables detected:"
    print_current_proxy_env || true

    cat >&4 <<'EOF_PROXY_MENU'
Choose terminal proxy action:
  1) Keep current proxy
  2) Clear proxy for this run and managed shell config
  3) Change proxy
EOF_PROXY_MENU
    prompt_read choice "Choose [1]: " "1"
    case "$choice" in
      1)
        ACTIVE_TERMINAL_PROXY="$current"
        log "Keeping existing terminal proxy."
        ;;
      2)
        clear_terminal_proxy_current
        clear_terminal_proxy_shell_config
        warn "Proxy variables in the parent shell cannot be changed by this child process; open a new shell if needed."
        ;;
      3)
        set_terminal_proxy_flow
        ;;
      *)
        warn "Invalid choice; keeping existing terminal proxy."
        ACTIVE_TERMINAL_PROXY="$current"
        ;;
    esac
  else
    if ask_yn "Set a terminal proxy for this run and future shells?" "N"; then
      set_terminal_proxy_flow
    else
      log "No terminal proxy configured."
    fi
  fi
}

sudo_with_proxy() {
  local -a env_args=()
  local var value
  for var in http_proxy https_proxy all_proxy ftp_proxy no_proxy HTTP_PROXY HTTPS_PROXY ALL_PROXY FTP_PROXY NO_PROXY; do
    value="${!var:-}"
    if [[ -n "$value" ]]; then
      env_args+=("$var=$value")
    fi
  done
  sudo env "${env_args[@]}" "$@"
}

curl_with_proxy() {
  local -a env_args=()
  local var value
  for var in http_proxy https_proxy all_proxy ftp_proxy no_proxy HTTP_PROXY HTTPS_PROXY ALL_PROXY FTP_PROXY NO_PROXY; do
    value="${!var:-}"
    if [[ -n "$value" ]]; then
      env_args+=("$var=$value")
    fi
  done
  env "${env_args[@]}" curl "$@"
}


ubuntu_codename() {
  local codename=""
  if [[ -r /etc/os-release ]]; then
    # shellcheck disable=SC1091
    . /etc/os-release
    codename="${UBUNTU_CODENAME:-${VERSION_CODENAME:-}}"
  fi
  printf '%s' "$codename"
}

ubuntu_apt_archive_name() {
  local arch=""
  arch="$(dpkg --print-architecture 2>/dev/null || true)"
  case "$arch" in
    amd64|i386) printf 'ubuntu' ;;
    *)          printf 'ubuntu-ports' ;;
  esac
}

normalize_ubuntu_mirror_uri() {
  local uri="$1"
  uri="$(printf '%s' "$uri" | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//')"
  [[ -z "$uri" ]] && return 1
  [[ "$uri" =~ /$ ]] || uri="${uri}/"
  printf '%s' "$uri"
}

ubuntu_official_archive_uri() {
  case "$(ubuntu_apt_archive_name)" in
    ubuntu)       printf 'http://archive.ubuntu.com/ubuntu/' ;;
    ubuntu-ports) printf 'http://ports.ubuntu.com/ubuntu-ports/' ;;
  esac
}

ubuntu_official_security_uri() {
  case "$(ubuntu_apt_archive_name)" in
    ubuntu)       printf 'http://security.ubuntu.com/ubuntu/' ;;
    ubuntu-ports) printf 'http://ports.ubuntu.com/ubuntu-ports/' ;;
  esac
}

ubuntu_tuna_mirror_uri() {
  printf 'https://mirrors.tuna.tsinghua.edu.cn/%s/' "$(ubuntu_apt_archive_name)"
}

ubuntu_osuosl_mirror_uri() {
  local archive_name
  archive_name="$(ubuntu_apt_archive_name)"
  if [[ "$archive_name" != "ubuntu" ]]; then
    warn "OSUOSL option is only configured for the standard Ubuntu archive in this script; using official Ubuntu Ports instead."
    ubuntu_official_archive_uri
    return
  fi
  printf 'https://ubuntu.osuosl.org/ubuntu/'
}

# Echoes: mode|archive_uri|security_uri|label
# mode=official writes separate archive/security Deb822 stanzas.
# mode=single writes one Deb822 stanza containing release, updates, backports, and security.
resolve_ubuntu_mirror_choice() {
  local value="$1"
  local normalized
  normalized="$(printf '%s' "$value" | tr '[:upper:]' '[:lower:]' | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//')"

  case "$normalized" in
    official|ubuntu|archive|default|1)
      printf 'official|%s|%s|Official Ubuntu archive' "$(ubuntu_official_archive_uri)" "$(ubuntu_official_security_uri)"
      ;;
    tuna|tsinghua|qinghua|2)
      printf 'single|%s||Tsinghua TUNA' "$(ubuntu_tuna_mirror_uri)"
      ;;
    osuosl|osl|oregon|oregonstate|3)
      printf 'single|%s||OSUOSL' "$(ubuntu_osuosl_mirror_uri)"
      ;;
    keep|none|skip|0|"")
      printf 'keep|||Keep existing apt sources'
      ;;
    *)
      local uri
      uri="$(normalize_ubuntu_mirror_uri "$value")" || return 1
      printf 'single|%s||Custom mirror' "$uri"
      ;;
  esac
}

select_ubuntu_mirror_profile() {
  local archive_name choice
  archive_name="$(ubuntu_apt_archive_name)"

  cat >&4 <<EOF_MIRRORS
Ubuntu apt source options:
  0) Keep existing apt sources
  1) Official Ubuntu archive  $(ubuntu_official_archive_uri)
     Security updates:        $(ubuntu_official_security_uri)
  2) Tsinghua TUNA            https://mirrors.tuna.tsinghua.edu.cn/${archive_name}/
  3) OSUOSL                   https://ubuntu.osuosl.org/ubuntu/
EOF_MIRRORS

  prompt_read choice "Choose apt source [0]: " "0"
  case "$choice" in
    0|"") resolve_ubuntu_mirror_choice keep ;;
    1)    resolve_ubuntu_mirror_choice official ;;
    2)    resolve_ubuntu_mirror_choice tuna ;;
    3)    resolve_ubuntu_mirror_choice osuosl ;;
    *)
      warn "Invalid apt source choice; keeping existing apt sources."
      resolve_ubuntu_mirror_choice keep
      ;;
  esac
}

backup_and_disable_existing_ubuntu_sources() {
  local ts="$1"
  local extra_source_file

  sudo install -d -m 0755 /etc/apt/sources.list.d

  if [[ -e /etc/apt/sources.list ]]; then
    sudo cp -a /etc/apt/sources.list "/etc/apt/sources.list.bak.ubuntu-dev-bootstrap.${ts}"
    comment_standard_ubuntu_lines_in_sources_list /etc/apt/sources.list
    log "Backed up /etc/apt/sources.list and disabled standard Ubuntu archive lines."
  fi

  if [[ -e /etc/apt/sources.list.d/ubuntu.sources ]]; then
    sudo cp -a /etc/apt/sources.list.d/ubuntu.sources "/etc/apt/sources.list.d/ubuntu.sources.bak.ubuntu-dev-bootstrap.${ts}"
  fi

  for extra_source_file in /etc/apt/sources.list.d/*.list; do
    [[ -e "$extra_source_file" ]] || continue
    if sudo grep -Eq 'archive[.]ubuntu[.]com|security[.]ubuntu[.]com|ports[.]ubuntu[.]com|cn[.]archive[.]ubuntu[.]com|ubuntu[.]osuosl[.]org|mirrors[.][^[:space:]]+[/]ubuntu|mirrors[.][^[:space:]]+[/]ubuntu-ports' "$extra_source_file"; then
      sudo cp -a "$extra_source_file" "${extra_source_file}.bak.ubuntu-dev-bootstrap.${ts}"
      comment_standard_ubuntu_lines_in_sources_list "$extra_source_file"
      log "Backed up and disabled standard Ubuntu archive lines in $extra_source_file."
    fi
  done
}

write_ubuntu_deb822_sources() {
  local mode="$1"
  local archive_uri="$2"
  local security_uri="$3"
  local codename="$4"
  local signed_by_line=""

  if [[ -r /usr/share/keyrings/ubuntu-archive-keyring.gpg ]]; then
    signed_by_line="Signed-By: /usr/share/keyrings/ubuntu-archive-keyring.gpg"
  fi

  if [[ "$mode" == "official" ]]; then
    {
      printf 'Types: deb\n'
      printf 'URIs: %s\n' "$archive_uri"
      printf 'Suites: %s %s-updates %s-backports\n' "$codename" "$codename" "$codename"
      printf 'Components: main restricted universe multiverse\n'
      [[ -n "$signed_by_line" ]] && printf '%s\n' "$signed_by_line"
      printf '\n'
      printf 'Types: deb\n'
      printf 'URIs: %s\n' "$security_uri"
      printf 'Suites: %s-security\n' "$codename"
      printf 'Components: main restricted universe multiverse\n'
      [[ -n "$signed_by_line" ]] && printf '%s\n' "$signed_by_line"
    } | sudo tee /etc/apt/sources.list.d/ubuntu.sources >/dev/null
  else
    {
      printf 'Types: deb\n'
      printf 'URIs: %s\n' "$archive_uri"
      printf 'Suites: %s %s-updates %s-backports %s-security\n' "$codename" "$codename" "$codename" "$codename"
      printf 'Components: main restricted universe multiverse\n'
      [[ -n "$signed_by_line" ]] && printf '%s\n' "$signed_by_line"
    } | sudo tee /etc/apt/sources.list.d/ubuntu.sources >/dev/null
  fi
}

comment_standard_ubuntu_lines_in_sources_list() {
  local file="${1:-/etc/apt/sources.list}"
  local tmp
  [[ -f "$file" ]] || return 0

  tmp="$(mktemp)"
  register_tmp_file "$tmp"
  sudo cat "$file" | awk '
    /^[[:space:]]*deb(-src)?[[:space:]]/ && $0 ~ /(archive\.ubuntu\.com|security\.ubuntu\.com|ports\.ubuntu\.com|cn\.archive\.ubuntu\.com|mirrors\..*\/ubuntu|mirrors\..*\/ubuntu-ports|ubuntu\.osuosl\.org)/ {
      print "# disabled by ubuntu-dev-bootstrap: " $0;
      next;
    }
    { print }
  ' > "$tmp"
  sudo install -m 0644 "$tmp" "$file"
  rm -f "$tmp"
}

configure_ubuntu_apt_mirror() {
  section "Ubuntu apt mirror"

  local codename ts profile mode archive_uri security_uri label overwrite_default="N"

  profile="$(select_ubuntu_mirror_profile)" || return

  IFS='|' read -r mode archive_uri security_uri label <<< "$profile"
  if [[ "$mode" == "keep" ]]; then
    log "Keeping existing Ubuntu apt sources."
    return
  fi

  if ! [[ "$archive_uri" =~ ^https?:// ]]; then
    die "Invalid Ubuntu apt mirror URI: $archive_uri"
  fi
  if [[ "$mode" == "official" && ! "$security_uri" =~ ^https?:// ]]; then
    die "Invalid Ubuntu security mirror URI: $security_uri"
  fi

  codename="$(ubuntu_codename)"
  if [[ -z "$codename" ]]; then
    warn "Could not determine Ubuntu codename; skipping mirror configuration."
    return
  fi

  cat >&4 <<EOF_SELECTED_MIRROR
Selected Ubuntu apt mirror:
  Label:    $label
  Archive:  $archive_uri
  Security: ${security_uri:-same as archive}
EOF_SELECTED_MIRROR

  if ! ask_yn "Overwrite current Ubuntu apt source entries with ${label}? Existing Ubuntu source files will be backed up." "$overwrite_default"; then
    warn "Mirror configuration skipped."
    return
  fi

  ts="$(date +%Y%m%d-%H%M%S)"
  backup_and_disable_existing_ubuntu_sources "$ts"
  write_ubuntu_deb822_sources "$mode" "$archive_uri" "$security_uri" "$codename"

  if [[ "$mode" == "official" ]]; then
    log "Wrote /etc/apt/sources.list.d/ubuntu.sources using ${archive_uri} and ${security_uri}."
  else
    log "Wrote /etc/apt/sources.list.d/ubuntu.sources using ${archive_uri}."
  fi
  apt_update_force
}

folder_name_has_non_ascii() {
  local name="$1"
  LC_ALL=C grep -q '[^ -~]' <<<"$name"
}

xdg_expected_dir_name() {
  case "$1" in
    DESKTOP) printf 'Desktop' ;;
    DOWNLOAD) printf 'Downloads' ;;
    TEMPLATES) printf 'Templates' ;;
    PUBLICSHARE) printf 'Public' ;;
    DOCUMENTS) printf 'Documents' ;;
    MUSIC) printf 'Music' ;;
    PICTURES) printf 'Pictures' ;;
    VIDEOS) printf 'Videos' ;;
    *) return 1 ;;
  esac
}

xdg_config_dir_for_key() {
  local key="$1" file="$TARGET_HOME/.config/user-dirs.dirs" dir=""
  [[ -r "$file" ]] || return 1
  dir="$(grep -E "^XDG_${key}_DIR=" "$file" 2>/dev/null | tail -n1 | sed -E 's/^XDG_[A-Z_]+_DIR="?//; s/"?$//')"
  [[ -n "$dir" ]] || return 1
  dir="${dir//\$HOME/$TARGET_HOME}"
  dir="${dir/#\~/$TARGET_HOME}"
  printf '%s' "$dir"
}

non_english_xdg_home_dirs_detected() {
  # Detect actual non-ASCII folder/config names, not locale. This avoids
  # prompting merely because the system language differs from folder names or
  # because the user intentionally uses custom ASCII XDG folder names.
  local key expected dir base file
  file="$TARGET_HOME/.config/user-dirs.dirs"

  for key in DESKTOP DOWNLOAD TEMPLATES PUBLICSHARE DOCUMENTS MUSIC PICTURES VIDEOS; do
    expected="$(xdg_expected_dir_name "$key")" || continue
    if dir="$(xdg_config_dir_for_key "$key")" && [[ -n "$dir" && -e "$dir" ]]; then
      base="$(basename "$dir")"
      if [[ "$base" != "$expected" ]] && folder_name_has_non_ascii "$base"; then
        return 0
      fi
    fi
  done

  local cn
  for cn in 桌面 下载 模板 公共 文档 音乐 图片 视频; do
    [[ -e "$TARGET_HOME/$cn" ]] && return 0
  done

  return 1
}

rename_non_english_xdg_home_dirs() {
  if ! non_english_xdg_home_dirs_detected; then
    log "No non-English XDG home folder names detected; skipping rename-home-dirs."
    return
  fi

  section "non-English XDG home folder names"

  if ! ask_yn "Non-English home folder names detected. Rename known XDG folders such as 桌面/下载/文档 to English names?" "Y"; then
    return
  fi

  local item cn en src dst renamed_any=0
  local -a mappings=(
    "桌面:Desktop"
    "下载:Downloads"
    "模板:Templates"
    "公共:Public"
    "文档:Documents"
    "音乐:Music"
    "图片:Pictures"
    "视频:Videos"
  )

  for item in "${mappings[@]}"; do
    cn="${item%%:*}"
    en="${item#*:}"
    src="$TARGET_HOME/$cn"
    dst="$TARGET_HOME/$en"
    if [[ -e "$src" ]]; then
      if [[ -e "$dst" ]]; then
        warn "Both $src and $dst exist; leaving $src unchanged to avoid merging data unexpectedly."
      else
        mv "$src" "$dst"
        log "Renamed $src -> $dst"
        renamed_any=1
      fi
    fi
    mkdir -p "$dst"
  done

  # Also handle non-ASCII XDG directories referenced only from user-dirs.dirs,
  # including localized names outside the common zh-CN mapping above.
  local key expected configured base generic_dst
  for key in DESKTOP DOWNLOAD TEMPLATES PUBLICSHARE DOCUMENTS MUSIC PICTURES VIDEOS; do
    expected="$(xdg_expected_dir_name "$key")" || continue
    configured="$(xdg_config_dir_for_key "$key" || true)"
    [[ -n "$configured" && -e "$configured" ]] || continue
    base="$(basename "$configured")"
    generic_dst="$TARGET_HOME/$expected"
    if [[ "$base" != "$expected" ]] && folder_name_has_non_ascii "$base"; then
      if [[ -e "$generic_dst" ]]; then
        warn "Both $configured and $generic_dst exist; leaving $configured unchanged to avoid merging data unexpectedly."
      else
        mv "$configured" "$generic_dst"
        log "Renamed $configured -> $generic_dst"
        renamed_any=1
      fi
    fi
    mkdir -p "$generic_dst"
  done

  mkdir -p "$TARGET_HOME/.config"
  backup_file "$TARGET_HOME/.config/user-dirs.dirs"
  cat > "$TARGET_HOME/.config/user-dirs.dirs" <<'EOF_USER_DIRS'
XDG_DESKTOP_DIR="$HOME/Desktop"
XDG_DOWNLOAD_DIR="$HOME/Downloads"
XDG_TEMPLATES_DIR="$HOME/Templates"
XDG_PUBLICSHARE_DIR="$HOME/Public"
XDG_DOCUMENTS_DIR="$HOME/Documents"
XDG_MUSIC_DIR="$HOME/Music"
XDG_PICTURES_DIR="$HOME/Pictures"
XDG_VIDEOS_DIR="$HOME/Videos"
EOF_USER_DIRS

  if cmd_exists xdg-user-dirs-update; then
    HOME="$TARGET_HOME" xdg-user-dirs-update --set DESKTOP "$TARGET_HOME/Desktop" || true
    HOME="$TARGET_HOME" xdg-user-dirs-update --set DOWNLOAD "$TARGET_HOME/Downloads" || true
    HOME="$TARGET_HOME" xdg-user-dirs-update --set TEMPLATES "$TARGET_HOME/Templates" || true
    HOME="$TARGET_HOME" xdg-user-dirs-update --set PUBLICSHARE "$TARGET_HOME/Public" || true
    HOME="$TARGET_HOME" xdg-user-dirs-update --set DOCUMENTS "$TARGET_HOME/Documents" || true
    HOME="$TARGET_HOME" xdg-user-dirs-update --set MUSIC "$TARGET_HOME/Music" || true
    HOME="$TARGET_HOME" xdg-user-dirs-update --set PICTURES "$TARGET_HOME/Pictures" || true
    HOME="$TARGET_HOME" xdg-user-dirs-update --set VIDEOS "$TARGET_HOME/Videos" || true
  fi

  if [[ "$renamed_any" -eq 0 ]]; then
    warn "No non-ASCII XDG folders were renamed, but user-dirs.dirs was set to English XDG names."
  fi
  log "Updated $TARGET_HOME/.config/user-dirs.dirs to English XDG folder names."
}

preflight_checks() {
  section "preflight checks"

  local root_free_kb=0
  root_free_kb="$(df -Pk / 2>/dev/null | awk 'NR==2 {print $4}')" || root_free_kb=0
  if [[ "$root_free_kb" =~ ^[0-9]+$ ]] && (( root_free_kb < 5 * 1024 * 1024 )); then
    warn "Root filesystem has less than 5 GiB free. Large components such as Docker, VS Code, Chrome, and QEMU may fail."
  fi

  if grep -qi microsoft /proc/version 2>/dev/null; then
    warn "WSL-like environment detected. Hardware sensors, systemd services, Docker daemon, and virtualization steps may need special handling."
  fi

  if ! try_timeout 5 getent hosts archive.ubuntu.com >/dev/null 2>&1 && ! try_timeout 5 getent hosts packages.microsoft.com >/dev/null 2>&1; then
    warn "Basic DNS/network check did not resolve common package hosts. Package installation may fail until networking/DNS is fixed."
  fi
}

report_status_overview() {
  section "detected existing components"

  log "Current hostname: $(current_hostname)"

  if tailscale_installed; then
    log "Tailscale detected$(cmd_exists tailscale && printf ': %s' "$(try_timeout 5 tailscale version 2>/dev/null | head -n1)" || true)."
    if tailscale_logged_in; then
      log "Tailscale appears authenticated/running."
    else
      warn "Tailscale is installed but does not appear authenticated/running."
    fi
  fi

  if omz_installed; then
    log "Oh My Zsh detected at $TARGET_HOME/.oh-my-zsh."
  fi

  if nvm_installed; then
    log "nvm detected at $TARGET_HOME/.nvm."
  fi

  if docker_stack_ready; then
    log "Docker + Compose detected: $(try_timeout 5 docker --version 2>/dev/null | head -n1); $(try_timeout 8 docker compose version 2>/dev/null | head -n1)."
  elif cmd_exists docker; then
    warn "docker command detected, but 'docker compose version' did not succeed."
  fi

  if docker_credentials_detected; then
    log "Docker credential config detected at $TARGET_HOME/.docker/config.json."
  fi

  local nvidia_devices=""
  nvidia_devices="$(nvidia_pci_devices || true)"
  if [[ -n "$nvidia_devices" ]]; then
    log "NVIDIA GPU hardware detected:"
    printf '%s\n' "$nvidia_devices" | sed 's/^/  /'
    if nvidia_smi_ready; then
      log "nvidia-smi can query the GPU:"
      nvidia_smi_summary | sed 's/^/  /' || true
    elif cmd_exists nvidia-smi; then
      warn "nvidia-smi is installed but could not query NVIDIA GPUs."
    else
      warn "nvidia-smi is not installed or not in PATH."
    fi
    if nvidia_container_toolkit_installed; then
      log "NVIDIA Container Toolkit detected."
    fi
    if docker_nvidia_runtime_available; then
      log "Docker reports an NVIDIA runtime."
    fi
  elif nvidia_smi_ready; then
    log "nvidia-smi can query NVIDIA GPUs, though no NVIDIA PCI device was detected:"
    nvidia_smi_summary | sed 's/^/  /' || true
    if nvidia_container_toolkit_installed; then
      log "NVIDIA Container Toolkit detected."
    fi
    if docker_nvidia_runtime_available; then
      log "Docker reports an NVIDIA runtime."
    fi
  fi

  if gh_authenticated; then
    log "GitHub CLI authentication detected for github.com."
  elif cmd_exists gh; then
    warn "gh is installed but not authenticated for github.com."
  fi

  if gcloud_authenticated; then
    log "Google Cloud CLI active account detected: $(try_timeout 10 gcloud auth list --filter=status:ACTIVE --format='value(account)' 2>/dev/null | head -n1)."
  elif cmd_exists gcloud; then
    warn "gcloud is installed but no active authenticated account was detected."
  fi

  if cmd_exists code; then
    log "VS Code detected: $(try_timeout 5 code --version 2>/dev/null | head -n1)."
  fi


  if desktop_environment_present; then
    log "Desktop environment packages/commands detected."
  else
    warn "Desktop environment not detected."
  fi

  if gnome_desktop_present; then
    log "GNOME desktop environment detected."
  else
    warn "GNOME desktop environment not detected."
  fi

  if grd_installed; then
    log "GNOME Remote Desktop / grdctl detected."
    if grd_service_active; then
      log "gnome-remote-desktop system service appears active."
    fi
    local grd_status_summary=""
    grd_status_summary="$(grd_system_status | tr '\n' '; ' | sed -E 's/[[:space:]]+/ /g' | cut -c1-220)"
    if [[ -n "$grd_status_summary" ]]; then
      log "GRD system status: $grd_status_summary"
    fi
  fi

  if codex_installed; then
    log "Codex CLI detected: $(try_timeout 5 codex --version 2>/dev/null | head -n1 || true)."
    if codex_authenticated; then
      log "Codex CLI authentication detected."
    else
      warn "Codex CLI is installed but no saved login was detected."
    fi
  fi

  if claude_code_installed; then
    log "Claude Code detected: $(try_timeout 5 claude --version 2>/dev/null | head -n1 || true)."
    if claude_code_authenticated; then
      log "Claude Code authentication or Claude auth environment variable detected."
    else
      warn "Claude Code is installed but no saved login was detected."
    fi
  fi
}

status_check_apt_candidates() {
  section "status: apt"
  local missing=()
  local pkg
  for pkg in zsh fzf tmux curl git python3; do
    if ! pkg_installed "$pkg" && ! is_pkg_available "$pkg"; then
      missing+=("$pkg")
    fi
  done

  if ((${#missing[@]})); then
    warn "Apt has no install candidate for common packages: $(join_words "${missing[@]}")"
    warn "Run the apt mirror or ubuntu-repos step, then retry: bash ubuntu_dev_bootstrap.sh --step apt-mirror"
  else
    log "Apt candidates for common packages look available."
  fi
}

status_check_upgrade_candidates() {
  section "status: apt upgrade candidates"
  if ! cmd_exists apt; then
    log "apt command is not available; skipping upgrade candidate checks."
    return
  fi

  local upgrades=()
  mapfile -t upgrades < <(apt list --upgradable 2>/dev/null | awk 'NR > 1 && NF {print}')

  if ((${#upgrades[@]} == 0)); then
    log "No upgradeable apt packages were reported by the current apt cache."
    return
  fi

  warn "Current apt cache reports ${#upgrades[@]} upgradeable installed package(s)."
  printf '%s\n' "${upgrades[@]}" | awk 'NR <= 20 {print "  " $0}'
  if ((${#upgrades[@]} > 20)); then
    warn "Plus $((${#upgrades[@]} - 20)) more upgradeable package(s)."
  fi
  log "Status mode does not upgrade packages. Rerun the relevant step or use apt upgrade when ready."
}

limited_words() {
  local max="$1"
  shift
  local total="$#"
  local items=()
  local item
  for item in "$@"; do
    if ((${#items[@]} < max)); then
      items+=("$item")
    fi
  done

  if ((${#items[@]})); then
    printf '%s' "$(join_words "${items[@]}")"
  fi
  if ((total > max)); then
    printf ' (+%d more)' "$((total - max))"
  fi
}

status_report_apt_group() {
  local label="$1"
  shift
  local installed_pkgs=()
  local missing=()
  local unavailable=()
  local upgrades=()
  local pkg installed_version candidate_version

  for pkg in "$@"; do
    if pkg_installed "$pkg"; then
      installed_pkgs+=("$pkg")
      if pkg_upgrade_available "$pkg"; then
        installed_version="$(apt_installed_version "$pkg")"
        candidate_version="$(apt_candidate_version "$pkg")"
        upgrades+=("${pkg}:${installed_version}->${candidate_version}")
      fi
    elif is_pkg_available "$pkg"; then
      missing+=("$pkg")
    else
      unavailable+=("$pkg")
    fi
  done

  log "${label}: installed ${#installed_pkgs[@]}/$# checked package(s)."
  if ((${#missing[@]} == 0 && ${#unavailable[@]} == 0 && ${#upgrades[@]} == 0)); then
    log "${label}: ready; full install flow would skip this package step."
  elif ((${#missing[@]} == 0 && ${#unavailable[@]} == 0)); then
    warn "${label}: installed, but upgrade candidates exist; full install flow would offer upgrade only."
  elif ((${#missing[@]} == 0)); then
    log "${label}: installable package set is ready; full install flow would skip and report unavailable packages."
  else
    warn "${label}: missing installable packages; full install flow would prompt before installing this step."
  fi
  if ((${#missing[@]})); then
    log "${label}: not installed but available: $(limited_words 10 "${missing[@]}")"
  fi
  if ((${#unavailable[@]})); then
    log "${label}: no apt candidate in current sources: $(limited_words 10 "${unavailable[@]}")"
  fi
  if ((${#upgrades[@]})); then
    warn "${label}: newer apt candidates exist: $(limited_words 8 "${upgrades[@]}")"
  fi
}

status_check_apt_package_groups() {
  section "status: apt package groups"
  if ! cmd_exists dpkg-query || ! cmd_exists apt-cache; then
    log "dpkg-query or apt-cache is unavailable; skipping package group checks."
    return
  fi
  local foundation_packages=()
  local common_cli_packages=()
  local compiler_debug_packages=()
  local quality_cli_packages=()
  local kernel_fs_packages=()
  local document_media_packages=()
  local hardware_packages=()
  mapfile -t foundation_packages < <(foundation_apt_packages)
  mapfile -t common_cli_packages < <(common_cli_apt_packages)
  mapfile -t compiler_debug_packages < <(compiler_debug_apt_packages)
  mapfile -t quality_cli_packages < <(quality_cli_apt_packages)
  mapfile -t kernel_fs_packages < <(kernel_fs_apt_packages)
  mapfile -t document_media_packages < <(document_media_base_apt_packages)
  if ubuntu_universe_multiverse_enabled; then
    local document_media_restricted_packages=()
    mapfile -t document_media_restricted_packages < <(document_media_restricted_apt_packages)
    document_media_packages+=("${document_media_restricted_packages[@]}")
  else
    log "document-media: restricted media packages skipped because universe/multiverse are not enabled."
  fi
  mapfile -t hardware_packages < <(hardware_base_apt_packages)
  if ubuntu_multiverse_enabled; then
    local hardware_multiverse_packages=()
    mapfile -t hardware_multiverse_packages < <(hardware_multiverse_apt_packages)
    hardware_packages+=("${hardware_multiverse_packages[@]}")
  else
    log "hardware: nvtop skipped because multiverse is not enabled."
  fi

  status_report_apt_group "foundation" \
    "${foundation_packages[@]}"

  status_report_apt_group "common-cli" \
    "${common_cli_packages[@]}"

  status_report_apt_group "compiler-debug" \
    "${compiler_debug_packages[@]}"

  status_report_apt_group "python" \
    python3 python3-full python3-pip python3-venv python3-dev \
    python3-setuptools python3-wheel python-is-python3 pipx

  status_report_apt_group "quality-cli" \
    "${quality_cli_packages[@]}"

  status_report_apt_group "database" \
    sqlite3 libsqlite3-dev postgresql-client mysql-client redis-tools

  status_report_apt_group "virtualization" \
    qemu-system-x86 qemu-utils virt-manager libvirt-daemon-system \
    libvirt-clients bridge-utils ovmf cloud-image-utils sshfs nfs-common \
    cifs-utils

  status_report_apt_group "autotools-packaging" \
    autoconf automake libtool gettext m4 patch patchutils \
    dpkg-dev debhelper devscripts fakeroot lintian equivs

  status_report_apt_group "kernel-fs" \
    "${kernel_fs_packages[@]}"

  status_report_apt_group "admin-recovery" \
    parted gdisk fdisk dosfstools ntfs-3g exfatprogs lvm2 mdadm \
    cryptsetup-bin efibootmgr dmidecode lshw ethtool psmisc cloud-image-utils

  status_report_apt_group "vm-guest-tools" \
    qemu-guest-agent open-vm-tools cloud-guest-utils

  status_report_apt_group "hardware" \
    "${hardware_packages[@]}"

  status_report_apt_group "server-security" \
    ufw fail2ban unattended-upgrades needrestart apt-listchanges chrony \
    nftables iptables openvpn

  status_report_apt_group "document-media" \
    "${document_media_packages[@]}"

  status_report_apt_group "texlive" \
    texlive-latex-recommended texlive-latex-extra texlive-fonts-recommended \
    texlive-xetex texlive-luatex texlive-lang-chinese texlive-bibtex-extra \
    texlive-extra-utils fonts-noto-cjk biber latexmk chktex

	  status_report_apt_group "desktop-grd" \
	    gnome-tweaks gnome-shell-extensions gnome-remote-desktop dconf-editor \
	    flameshot xclip xsel wl-clipboard xauth fonts-firacode fonts-noto-core \
	    fonts-noto-cjk fonts-noto-color-emoji
}

status_check_step_readiness() {
  section "status: step readiness"

  if sudoers_has_nopasswd; then
    log "nopasswd-root: ready; full install flow would skip sudoers changes."
  else
    warn "nopasswd-root: not detected; full install flow would prompt before configuring it."
  fi

  if non_english_xdg_home_dirs_detected; then
    warn "rename-home-dirs: non-English XDG folders detected; full install flow would prompt before renaming."
  else
    log "rename-home-dirs: ready; no non-English XDG home folders detected."
  fi

  if tailscale_installed && tailscale_logged_in; then
    log "tailscale: ready; installed and authenticated/running."
  elif tailscale_installed; then
    warn "tailscale: installed but not authenticated/running; full install flow would offer service/auth check."
  else
    warn "tailscale: missing; full install flow would prompt before installing."
  fi

  if node_stack_ready; then
    log "node: ready; nvm, npm, pnpm, and yarn are available."
  else
    warn "node: incomplete; full install flow would prompt before installing/repairing Node.js via nvm."
  fi

  if cmd_exists code; then
    log "vscode: ready; VS Code command is installed."
    if vscode_tunnel_service_detected; then
      log "vscode-tunnel: ready; tunnel user service appears installed."
    else
      warn "vscode-tunnel: VS Code is installed but tunnel service was not detected; full install flow would offer tunnel setup."
    fi
  else
    warn "vscode: missing; full install flow would prompt before installing VS Code."
  fi

  if python_pipx_tools_ready; then
    log "python: pipx CLI tools are ready."
  else
    warn "python: pipx CLI tools are incomplete; rerun the python step if you want uv/ruff/black/ipython."
  fi

  if omz_shell_ready; then
    log "oh-my-zsh: ready; Oh My Zsh, expected plugins, and managed shell/editor files are present."
  else
    warn "oh-my-zsh: incomplete; full install flow would prompt before installing or refreshing shell configs."
  fi

  if quality_cli_extras_ready; then
    log "quality-cli/tldr: ready; TLDR is available."
  else
    warn "quality-cli/tldr: TLDR was not detected; rerun quality-cli or tldr if desired."
  fi

  if github_setup_ready; then
    log "github: ready; git identity and GitHub CLI auth are detected."
  else
    warn "github: incomplete; full install flow would prompt before Git/GitHub setup."
  fi

  if ai_coding_clis_ready; then
    log "ai-clis: ready; Codex and Claude Code are installed and authenticated."
  elif ai_coding_clis_installed; then
    warn "ai-clis: Codex and Claude Code are installed, but one or more logins were not detected; full install flow would only check login/upgrade state."
  else
    warn "ai-clis: incomplete; full install flow would prompt before installing missing AI CLIs."
  fi

  if docker_step_ready; then
    log "docker: ready; Docker, Compose, and docker group membership are detected."
  else
    warn "docker: incomplete; full install flow would prompt before Docker setup."
  fi

  if docker_credentials_detected; then
    log "docker-login: ready; Docker credential config is present."
  elif cmd_exists docker; then
    warn "docker-login: Docker is present but credentials were not detected; full install flow would offer login."
  else
    log "docker-login: Docker is missing; login step is not applicable yet."
  fi

  if ! nvidia_gpu_detected; then
    log "nvidia-driver: no NVIDIA GPU detected; full install flow would skip driver setup."
  elif nvidia_smi_ready; then
    log "nvidia-driver: ready; nvidia-smi can query GPUs."
  else
    warn "nvidia-driver: NVIDIA GPU detected but nvidia-smi is not ready; full install flow would prompt before driver setup."
  fi

  if ! cmd_exists docker; then
    log "nvidia-container: Docker is missing; full install flow would skip container toolkit setup."
  elif nvidia_container_toolkit_installed && docker_nvidia_runtime_available; then
    log "nvidia-container: ready; toolkit and Docker NVIDIA runtime are detected."
  elif nvidia_container_toolkit_installed; then
    warn "nvidia-container: toolkit is installed but Docker NVIDIA runtime was not detected."
  else
    warn "nvidia-container: Docker is present but NVIDIA Container Toolkit is missing; full install flow would prompt before setup."
  fi

  if cmd_exists gcloud && gcloud_authenticated; then
    log "gcloud: ready; Google Cloud CLI has an active account."
  elif cmd_exists gcloud; then
    warn "gcloud: installed but no active account was detected."
  else
    log "gcloud: not installed; optional full install flow prompt defaults to No."
  fi

  if cmd_exists rustup && cmd_exists go && cmd_exists javac; then
    log "languages: ready; Rust, Go, and Java toolchains are detected."
  else
    log "languages: one or more optional language runtimes are missing; full install flow prompt defaults to No."
  fi

  if cmd_exists google-chrome || pkg_installed google-chrome-stable; then
    log "chrome: ready; Google Chrome is installed."
  elif ! desktop_environment_present; then
    log "chrome: no desktop environment detected; full install flow would skip the Chrome prompt."
  else
    log "chrome: not installed; optional full install flow prompt defaults to No."
  fi

  if grd_ready; then
    log "grd: ready; GNOME Remote Desktop RDP is enabled and listening."
  elif desktop_environment_present; then
    log "grd: desktop environment detected; full install flow would skip GNOME desktop/GRD prompts."
  elif ! ubuntu_release_at_least 24.04; then
    log "grd: Ubuntu 22.04 does not support scripted system GRD Remote Login; full install flow may only offer GNOME desktop installation if no desktop is present."
  else
    warn "grd: not fully ready; full install flow would offer GRD configuration when prerequisites are present."
  fi
}

status_check_docker() {
  section "status: Docker"
  if ! cmd_exists docker; then
    log "Docker command is not installed; skipping Docker checks."
    return
  fi

  if docker_stack_ready; then
    log "Docker and Docker Compose commands are available."
  else
    warn "Docker is installed, but Docker Compose is not ready or docker command checks failed."
  fi

  if user_in_group docker; then
    log "${TARGET_USER} is in the docker group."
  else
    warn "${TARGET_USER} is not in the docker group. Run the docker step or log out/in after group changes."
  fi

  if docker_credentials_detected; then
    log "Docker credential config detected."
  else
    warn "Docker credential config was not detected; Docker Hub pulls may be rate-limited."
  fi
}

status_check_nvidia() {
  section "status: NVIDIA GPU/AI"
  local devices=""
  devices="$(nvidia_pci_devices || true)"
  if [[ -z "$devices" ]]; then
    if nvidia_smi_ready; then
      log "nvidia-smi can query NVIDIA GPUs, though no NVIDIA PCI device was detected."
    else
      log "No NVIDIA GPU hardware was detected; skipping NVIDIA checks."
      return
    fi
  else
    log "NVIDIA GPU hardware detected:"
    printf '%s\n' "$devices" | sed 's/^/  /'
  fi

  if nvidia_driver_loaded; then
    local driver_summary=""
    driver_summary="$(nvidia_driver_version_summary || true)"
    log "NVIDIA kernel driver appears loaded${driver_summary:+: ${driver_summary}}"
  elif [[ -z "$devices" ]] && nvidia_smi_ready; then
    log "No local NVIDIA kernel driver file was found; GPU access appears externally provided."
  else
    warn "NVIDIA kernel driver does not appear loaded."
  fi

  if nvidia_smi_ready; then
    log "nvidia-smi can query NVIDIA GPUs:"
    nvidia_smi_summary | sed 's/^/  /' || true
  elif cmd_exists nvidia-smi; then
    warn "nvidia-smi is installed but cannot query NVIDIA GPUs."
  else
    warn "nvidia-smi is not installed or not in PATH."
  fi

  local nvidia_pkgs=""
  nvidia_pkgs="$(nvidia_installed_package_summary || true)"
  if [[ -n "$nvidia_pkgs" ]]; then
    log "Installed NVIDIA-related packages:"
    printf '%s\n' "$nvidia_pkgs" | awk 'NR <= 12 {print "  " $0}'
  else
    warn "No installed NVIDIA driver/toolkit packages were found in dpkg."
  fi

  if ! cmd_exists docker; then
    log "Docker is not installed; skipping Docker GPU runtime checks."
    return
  fi

  if nvidia_container_toolkit_installed; then
    log "NVIDIA Container Toolkit is installed."
  else
    warn "NVIDIA Container Toolkit is not installed; Docker cannot use GPUs with --gpus all yet."
  fi

  if docker_nvidia_runtime_available; then
    log "Docker reports an NVIDIA runtime."
  else
    warn "Docker does not report an NVIDIA runtime. Run the nvidia-container step after Docker is ready."
  fi
}

status_check_node_npm() {
  section "status: Node.js/npm"
  if nvm_installed; then
    log "nvm detected at $TARGET_HOME/.nvm."
  else
    warn "nvm is not installed; npm-based tools such as Codex may be unavailable."
    return
  fi

  if npm_ready_for_global_tools; then
    log "Node.js/npm are ready for user-local global tools."
  else
    explain_npm_dependency_missing "status check"
  fi
}

status_check_vscode() {
  section "status: VS Code"
  if ! cmd_exists code; then
    log "VS Code command is not installed; skipping VS Code checks."
    return
  fi

  log "VS Code detected: $(try_timeout 5 code --version 2>/dev/null | head -n1 || true)."
  if vscode_tunnel_service_detected; then
    log "VS Code tunnel user service appears installed."
  else
    warn "VS Code tunnel user service was not detected."
  fi
}

verify_grd_rdp_port_listening() {
  if grd_rdp_port_listening; then
    log "GRD RDP appears to be listening on TCP/3389."
    return 0
  fi

  warn "TCP/3389 is not listening. Check GRD, GDM, and service logs."
  add_note "GRD RDP is not listening on TCP/3389. Check: sudo grdctl --system status; systemctl status gnome-remote-desktop.service; journalctl -u gnome-remote-desktop.service -b; sudo ss -ntlp | grep ':3389'"
  return 1
}

status_check_grd() {
  section "status: GNOME Remote Desktop"
  if ! ubuntu_release_at_least 24.04; then
    log "System GNOME Remote Desktop Remote Login requires grdctl --system, which is not available on Ubuntu 22.04; skipping system GRD checks."
    return
  fi

  if ! grd_installed; then
    log "GNOME Remote Desktop / grdctl is not installed; skipping GRD checks."
    return
  fi

  log "GNOME Remote Desktop / grdctl detected."
  if ! grd_system_mode_supported; then
    warn "Installed grdctl does not support --system; skipping system GRD Remote Login checks."
    return
  fi

  if gnome_desktop_present; then
    log "GNOME desktop environment detected."
  else
    warn "GNOME desktop environment not detected; GRD Remote Login depends on GNOME/GDM."
  fi

  if grd_service_active; then
    log "gnome-remote-desktop.service is active."
  else
    warn "gnome-remote-desktop.service is not active."
  fi

  if grd_rdp_enabled; then
    log "GRD system RDP backend reports enabled."
  else
    warn "GRD system RDP backend does not report enabled."
  fi

  verify_grd_rdp_port_listening || true

  if cmd_exists ufw; then
    if ufw_active; then
      if ufw_allows_tcp_3389; then
        log "UFW is active and appears to allow TCP/3389."
      else
        warn "UFW is active but no TCP/3389 allow rule was detected."
      fi
    else
      log "UFW is installed but inactive."
    fi
  else
    log "UFW is not installed; skipping local firewall check."
  fi
}

status_check_auth_tools() {
  section "status: auth tools"
  if cmd_exists gh; then
    if gh_authenticated; then
      log "GitHub CLI is authenticated for github.com."
    else
      warn "GitHub CLI is installed but not authenticated."
    fi
  else
    log "GitHub CLI is not installed."
  fi

  if cmd_exists gcloud; then
    if gcloud_authenticated; then
      log "Google Cloud CLI has an active account."
    else
      warn "Google Cloud CLI is installed but has no active account."
    fi
  else
    log "Google Cloud CLI is not installed."
  fi

  if codex_installed; then
    if codex_authenticated; then
      log "Codex CLI authentication detected."
    else
      warn "Codex CLI is installed but not logged in."
    fi
  else
    log "Codex CLI is not installed."
  fi

  if claude_code_installed; then
    if claude_code_authenticated; then
      log "Claude Code authentication or auth environment variable detected."
    else
      warn "Claude Code is installed but not logged in."
    fi
  else
    log "Claude Code is not installed."
  fi
}

run_status() {
  section "status"
  log "Status checks do not install packages or change workstation configuration. Apt metadata is refreshed first when sudo is available."
  status_update_apt_cache
  preflight_checks
  report_status_overview
  status_check_apt_candidates
  status_check_upgrade_candidates
  status_check_apt_package_groups
  status_check_step_readiness
  status_check_node_npm
  status_check_docker
  status_check_nvidia
  status_check_vscode
  status_check_grd
  status_check_auth_tools
}

apt_get() {
  local attempt=1
  local max_attempts=3
  while true; do
    if sudo_with_proxy \
      DEBIAN_FRONTEND=noninteractive \
      APT_LISTCHANGES_FRONTEND=none \
      NEEDRESTART_SUSPEND=1 \
      TERM=dumb \
      COLUMNS=120 \
      apt-get \
        -o Dpkg::Lock::Timeout=300 \
        -o Dpkg::Use-Pty=0 \
        -o APT::Color=0 \
        "$@"; then
      return 0
    fi
    if (( attempt >= max_attempts )); then
      return 1
    fi
    warn "apt-get $* failed; retrying ($attempt/$max_attempts)..."
    sleep $((attempt * 5))
    attempt=$((attempt + 1))
  done
}

apt_update_once() {
  if [[ "$SKIP_APT_UPDATE" -eq 1 ]]; then
    return
  fi
  if [[ "$APT_UPDATED" -eq 1 ]]; then
    return 0
  fi
  if [[ "$APT_UPDATE_ATTEMPTED" -eq 1 ]]; then
    return 1
  fi

  APT_UPDATE_ATTEMPTED=1
  section "apt update"
  if apt_get update; then
    APT_UPDATED=1
    return 0
  fi
  return 1
}

apt_update_force() {
  if [[ "$SKIP_APT_UPDATE" -eq 1 ]]; then
    return
  fi
  APT_UPDATE_ATTEMPTED=1
  if apt_get update; then
    APT_UPDATED=1
    return 0
  fi
  return 1
}

ensure_apt_metadata_for_query() {
  # Status mode owns its apt refresh at the start of run_status; if sudo is not
  # available, candidate checks should use the existing cache instead of trying
  # to authenticate repeatedly.
  if [[ "$STATUS_MODE" -eq 1 ]]; then
    return 0
  fi

  if ! apt_update_once && [[ "$APT_UPDATE_FAILURE_WARNED" -eq 0 ]]; then
    warn "Apt update failed; using the existing apt cache for package metadata checks."
    APT_UPDATE_FAILURE_WARNED=1
  fi
}

status_update_apt_cache() {
  section "status: apt update"

  if [[ "$SKIP_APT_UPDATE" -eq 1 ]]; then
    log "Apt update is disabled for this run; using the existing apt cache."
    return
  fi

  if ! cmd_exists apt-get; then
    log "apt-get is not available; using existing package state only."
    return
  fi

  if ! cmd_exists sudo; then
    warn "sudo is not available; skipping apt update and using the existing apt cache."
    return
  fi

  if sudo -n true >/dev/null 2>&1; then
    if apt_update_once; then
      log "Apt cache refreshed for status checks."
    else
      warn "Apt update failed; continuing status checks with the existing apt cache."
    fi
    return
  fi

  if [[ "$HAVE_TTY" -eq 1 ]]; then
    log "sudo password may be requested for apt update."
    if run_with_tty sudo -v && apt_update_once; then
      log "Apt cache refreshed for status checks."
    else
      warn "Apt update failed or sudo authentication was not completed; continuing status checks with the existing apt cache."
    fi
    return
  fi

  warn "Skipping apt update because sudo needs a password and no TTY is available; using the existing apt cache."
}

is_pkg_available() {
  local pkg="$1"
  local candidate=""
  ensure_apt_metadata_for_query
  candidate="$(LC_ALL=C apt-cache policy "$pkg" 2>/dev/null | awk '/Candidate:/ {candidate=$2} END {print candidate}')"
  [[ -n "$candidate" && "$candidate" != "(none)" ]]
}

apt_installed_version() {
  dpkg-query -W -f='${Version}\n' "$1" 2>/dev/null | head -n1
}

apt_candidate_version() {
  ensure_apt_metadata_for_query
  LC_ALL=C apt-cache policy "$1" 2>/dev/null | awk '/Candidate:/ {candidate=$2} END {print candidate}'
}

pkg_upgrade_available() {
  local pkg="$1" installed="" candidate=""
  pkg_installed "$pkg" || return 1
  installed="$(apt_installed_version "$pkg")"
  candidate="$(apt_candidate_version "$pkg")"
  [[ -n "$installed" && -n "$candidate" && "$candidate" != "(none)" ]] || return 1
  dpkg --compare-versions "$candidate" gt "$installed"
}

maybe_prompt_apt_upgrade() {
  local label="$1"
  shift
  local upgrade_pkgs=()
  local summaries=()
  local pkg installed candidate

  apt_update_once

  for pkg in "$@"; do
    if pkg_upgrade_available "$pkg"; then
      installed="$(apt_installed_version "$pkg")"
      candidate="$(apt_candidate_version "$pkg")"
      upgrade_pkgs+=("$pkg")
      summaries+=("${pkg}: ${installed} -> ${candidate}")
    fi
  done

  if ((${#upgrade_pkgs[@]} == 0)); then
    return 0
  fi

  warn "${label}: installed packages have newer apt candidates:"
  printf '%s\n' "${summaries[@]}" | awk 'NR <= 12 {print "  " $0}'
  if ((${#summaries[@]} > 12)); then
    warn "${label}: plus $((${#summaries[@]} - 12)) more upgradeable packages in this step."
  fi

  if ask_yn "Upgrade installed packages for ${label} now?" "N"; then
    apt_get install -y "${upgrade_pkgs[@]}" || warn "${label}: apt upgrade/install failed for: $(join_words "${upgrade_pkgs[@]}")"
  else
    log "${label}: leaving installed packages at current versions."
  fi
}

classify_apt_install_need() {
  local missing_ref="$1"
  local unavailable_ref="$2"
  shift 2
  local -n _missing="$missing_ref"
  local -n _unavailable="$unavailable_ref"
  local pkg

  _missing=()
  _unavailable=()
  for pkg in "$@"; do
    if pkg_installed "$pkg"; then
      continue
    fi
    if is_pkg_available "$pkg"; then
      _missing+=("$pkg")
    else
      _unavailable+=("$pkg")
    fi
  done
}

refresh_apt_cache_once_for_missing_candidates() {
  local label="$1"

  if [[ "$SKIP_APT_UPDATE" -eq 1 || "$APT_UNAVAILABLE_RECHECK_DONE" -eq 1 ]]; then
    return 1
  fi

  APT_UNAVAILABLE_RECHECK_DONE=1
  warn "${label}: some package candidates are missing; refreshing apt cache once before deciding."
  if apt_update_force; then
    return 0
  fi

  warn "${label}: apt cache refresh failed; continuing with the existing apt cache."
  return 1
}

apt_step_no_install_needed() {
  local label="$1"
  shift
  local missing=()
  local unavailable=()

  apt_update_once

  classify_apt_install_need missing unavailable "$@"
  if ((${#unavailable[@]})) && refresh_apt_cache_once_for_missing_candidates "$label"; then
    classify_apt_install_need missing unavailable "$@"
  fi

  if ((${#missing[@]} == 0)); then
    if ((${#unavailable[@]})); then
      warn "${label}: missing packages have no apt candidate in current sources: $(limited_words 10 "${unavailable[@]}")"
      log "${label}: skipping install path because apt cannot currently resolve those package names."
    else
      log "${label}: already satisfied; all checked packages are installed. Skipping install path."
    fi
    maybe_prompt_apt_upgrade "$label" "$@"
    return 0
  fi

  log "${label}: missing installable packages: $(limited_words 10 "${missing[@]}")"
  if ((${#unavailable[@]})); then
    warn "${label}: these packages have no apt candidate in current sources and will be skipped if optional: $(limited_words 10 "${unavailable[@]}")"
  fi
  return 1
}

run_required_apt_step_if_needed() {
  local label="$1"
  local step_fn="$2"
  shift 2

  SECTION_PREFACE_LABEL=""
  section "$label"
  if apt_step_no_install_needed "$label" "$@"; then
    return 0
  fi

  SECTION_PREFACE_LABEL="$label"
  "$step_fn"
}

run_apt_step_if_needed() {
  local label="$1"
  local prompt="$2"
  local default="$3"
  local step_fn="$4"
  shift 4

  SECTION_PREFACE_LABEL=""
  section "$label"
  if apt_step_no_install_needed "$label" "$@"; then
    return 0
  fi

  if ask_yn "$prompt" "$default"; then
    SECTION_PREFACE_LABEL="$label"
    "$step_fn"
  fi
}

run_hardware_step_if_needed() {
  local label="hardware/monitoring tools"
  local packages=()
  mapfile -t packages < <(hardware_base_apt_packages)

  SECTION_PREFACE_LABEL=""
  section "$label"
  if ubuntu_multiverse_enabled; then
    local multiverse_packages=()
    mapfile -t multiverse_packages < <(hardware_multiverse_apt_packages)
    packages+=("${multiverse_packages[@]}")
  else
    log "Skipping nvtop because Ubuntu multiverse is not enabled."
  fi

  if apt_step_no_install_needed "$label" "${packages[@]}"; then
    return 0
  fi

  if ask_yn "Install hardware and monitoring tools?" "N"; then
    SECTION_PREFACE_LABEL="$label"
    install_hardware_tools
  fi
}

run_document_media_step_if_needed() {
  local label="document/media helper tools"
  local packages=()
  local restricted_enabled=0
  mapfile -t packages < <(document_media_base_apt_packages)

  SECTION_PREFACE_LABEL=""
  section "$label"
  if ubuntu_universe_multiverse_enabled; then
    restricted_enabled=1
    local restricted_packages=()
    mapfile -t restricted_packages < <(document_media_restricted_apt_packages)
    packages+=("${restricted_packages[@]}")
  else
    log "Skipping Ubuntu restricted media packages because universe/multiverse are not enabled."
  fi

  if apt_step_no_install_needed "$label" "${packages[@]}"; then
    return 0
  fi

  if [[ "$restricted_enabled" -eq 1 ]]; then
    warn_document_media_restricted_packages
  fi

  if ask_yn "Install document/media helper tools?" "N"; then
    SECTION_PREFACE_LABEL="$label"
    install_document_media_tools
  fi
}

print_apt_install_failure_hint() {
  local pkgs=("$@")
  warn "Required apt package installation failed: $(join_words "${pkgs[@]}")"
  warn "Check package candidates with: apt-cache policy $(join_words "${pkgs[@]}")"
  warn "If candidates are '(none)', run: sudo apt update"
  warn "On minimal images, enable Ubuntu components with: sudo add-apt-repository -y universe && sudo add-apt-repository -y multiverse && sudo apt update"
  warn "If network access to the default Ubuntu archive is poor, rerun this script and select a faster Ubuntu mirror."
}

retry_apt_install_one_by_one() {
  local failed_ref="$1"
  shift
  local -n _failed="$failed_ref"
  local pkg
  _failed=()

  for pkg in "$@"; do
    if pkg_installed "$pkg"; then
      continue
    fi
    if apt_get install -y "$pkg"; then
      continue
    fi
    _failed+=("$pkg")
  done
}

retry_optional_apt_install_one_by_one() {
  local failed_ref="$1"
  shift
  local unavailable_ref="$1"
  shift
  # shellcheck disable=SC2178
  local -n _failed="$failed_ref"
  # shellcheck disable=SC2178
  local -n _unavailable="$unavailable_ref"
  local pkg
  _failed=()
  _unavailable=()

  for pkg in "$@"; do
    if pkg_installed "$pkg"; then
      continue
    fi
    if ! is_pkg_available "$pkg"; then
      _unavailable+=("$pkg")
      continue
    fi
    if apt_get install -y "$pkg"; then
      continue
    fi
    _failed+=("$pkg")
  done
}

apt_install_required() {
  local to_install=()
  local already=()
  local upgrade_pkgs=()
  local upgrade_summaries=()
  local failed=()
  local unavailable=()
  local pkg installed candidate

  apt_update_once

  for pkg in "$@"; do
    if pkg_installed "$pkg"; then
      already+=("$pkg")
      if pkg_upgrade_available "$pkg"; then
        installed="$(apt_installed_version "$pkg")"
        candidate="$(apt_candidate_version "$pkg")"
        upgrade_pkgs+=("$pkg")
        upgrade_summaries+=("${pkg}: ${installed} -> ${candidate}")
      fi
    elif ! is_pkg_available "$pkg"; then
      unavailable+=("$pkg")
    else
      to_install+=("$pkg")
    fi
  done

  if ((${#already[@]})); then
    log "Already installed, skipping apt install: $(join_words "${already[@]}")"
  fi

  if ((${#upgrade_pkgs[@]})); then
    warn "Required package group has newer apt candidates:"
    printf '%s\n' "${upgrade_summaries[@]}" | awk 'NR <= 12 {print "  " $0}'
    if ((${#upgrade_summaries[@]} > 12)); then
      warn "Required package group has $((${#upgrade_summaries[@]} - 12)) more upgradeable installed packages."
    fi
    if ask_yn "Upgrade installed packages in this required group now?" "N"; then
      if ! apt_get install -y "${upgrade_pkgs[@]}"; then
        warn "Upgrade failed for installed required packages: $(join_words "${upgrade_pkgs[@]}")"
      fi
    else
      log "Leaving installed required packages at current versions."
    fi
  fi

  if ((${#unavailable[@]})); then
    print_apt_install_failure_hint "${unavailable[@]}"
    die "Required apt packages have no apt candidate: $(join_words "${unavailable[@]}")"
  fi

  if ((${#to_install[@]})); then
    if apt_get install -y "${to_install[@]}"; then
      return
    fi

    warn "Bulk install failed for required package group; retrying one by one: $(join_words "${to_install[@]}")"
    retry_apt_install_one_by_one failed "${to_install[@]}"
    if ((${#failed[@]})); then
      print_apt_install_failure_hint "${failed[@]}"
      die "Failed to install required apt packages: $(join_words "${failed[@]}")"
    fi
  else
    log "No missing required apt packages to install in this group."
  fi
}

apt_install() {
  local to_install=()
  local already=()
  local upgrade_pkgs=()
  local upgrade_summaries=()
  local failed=()
  local unavailable=()
  local pkg installed candidate

  apt_update_once

  for pkg in "$@"; do
    if pkg_installed "$pkg"; then
      already+=("$pkg")
      if pkg_upgrade_available "$pkg"; then
        installed="$(apt_installed_version "$pkg")"
        candidate="$(apt_candidate_version "$pkg")"
        upgrade_pkgs+=("$pkg")
        upgrade_summaries+=("${pkg}: ${installed} -> ${candidate}")
      fi
    else
      to_install+=("$pkg")
    fi
  done

  if ((${#already[@]})); then
    log "Already installed, skipping apt install: $(join_words "${already[@]}")"
  fi

  if ((${#upgrade_pkgs[@]})); then
    warn "Optional package group has newer apt candidates:"
    printf '%s\n' "${upgrade_summaries[@]}" | awk 'NR <= 12 {print "  " $0}'
    if ((${#upgrade_summaries[@]} > 12)); then
      warn "Optional package group has $((${#upgrade_summaries[@]} - 12)) more upgradeable installed packages."
    fi
    if ask_yn "Upgrade installed packages in this optional group now?" "N"; then
      if ! apt_get install -y "${upgrade_pkgs[@]}"; then
        warn "Upgrade failed for installed optional packages: $(join_words "${upgrade_pkgs[@]}")"
      fi
    else
      log "Leaving installed optional packages at current versions."
    fi
  fi

  if ((${#unavailable[@]})); then
    warn "Skipped optional apt packages with no install candidate: $(join_words "${unavailable[@]}")"
  fi

  if ((${#to_install[@]})); then
    if apt_get install -y "${to_install[@]}"; then
      return
    fi

    warn "Bulk apt install failed; retrying optional packages one by one: $(join_words "${to_install[@]}")"
    retry_optional_apt_install_one_by_one failed unavailable "${to_install[@]}"
    if ((${#unavailable[@]})); then
      warn "Skipped optional apt packages with no install candidate: $(join_words "${unavailable[@]}")"
    fi
    if ((${#failed[@]})); then
      warn "Skipped optional apt packages that still failed to install: $(join_words "${failed[@]}")"
    fi
  else
    log "No missing apt packages to install in this group."
  fi
}

resolve_edit_file() {
  local file="$1"
  local target=""

  if [[ -L "$file" ]]; then
    target="$(readlink -f -- "$file" 2>/dev/null || true)"
    if [[ -z "$target" ]]; then
      die "Cannot resolve symlinked config file: $file"
    fi
    printf '%s' "$target"
  else
    printf '%s' "$file"
  fi
}

backup_file() {
  local file="$1"
  file="$(resolve_edit_file "$file")"
  if [[ -e "$file" && ! -L "$file" ]]; then
    cp -a "$file" "${file}.bak.$(date +%Y%m%d-%H%M%S)"
  fi
}

replace_managed_block() {
  local file="$1"
  local name="$2"
  local tmp

  file="$(resolve_edit_file "$file")"
  mkdir -p "$(dirname "$file")"
  touch "$file"
  tmp="$(mktemp)"
  register_tmp_file "$tmp"

  awk -v start="# >>> ${name} >>>" -v end="# <<< ${name} <<<" '
    $0 == start {skip=1; next}
    $0 == end {skip=0; next}
    !skip {print}
  ' "$file" > "$tmp"

  {
    printf '\n# >>> %s >>>\n' "$name"
    cat
    printf '# <<< %s <<<\n' "$name"
  } >> "$tmp"

  mv "$tmp" "$file"
}

remove_managed_block() {
  local file="$1"
  local name="$2"
  local tmp

  file="$(resolve_edit_file "$file")"
  [[ -e "$file" ]] || return 0
  tmp="$(mktemp)"
  register_tmp_file "$tmp"
  awk -v start="# >>> ${name} >>>" -v end="# <<< ${name} <<<" '
    $0 == start {skip=1; next}
    $0 == end {skip=0; next}
    !skip {print}
  ' "$file" > "$tmp"
  mv "$tmp" "$file"
}


append_shell_basics() {
  replace_managed_block "$TARGET_HOME/.bashrc" "ubuntu-dev-bootstrap" <<'EOF_BASHRC'
# Basic aliases and dev env managed by ubuntu-dev-bootstrap
# Repair common broken SSH locale forwarded from macOS, e.g. LC_CTYPE=UTF-8.
if [ "${LC_CTYPE:-}" = "UTF-8" ]; then
  export LC_CTYPE=C.UTF-8
fi
if [ -z "${LANG:-}" ] || [ "${LANG:-}" = "UTF-8" ]; then
  export LANG=C.UTF-8
fi

if command -v fdfind >/dev/null 2>&1 && ! command -v fd >/dev/null 2>&1; then
  alias fd=fdfind
fi
if command -v batcat >/dev/null 2>&1 && ! command -v bat >/dev/null 2>&1; then
  alias bat=batcat
fi

export EDITOR="nano"
export VISUAL="nano"
export PATH="$HOME/.local/bin:$PATH"

export NVM_DIR="$HOME/.nvm"
[ -s "$NVM_DIR/nvm.sh" ] && . "$NVM_DIR/nvm.sh"
[ -s "$NVM_DIR/bash_completion" ] && . "$NVM_DIR/bash_completion"
EOF_BASHRC
}

append_cargo_path() {
  replace_managed_block "$TARGET_HOME/.bashrc" "ubuntu-dev-bootstrap-cargo" <<'EOF_BASH_CARGO'
export PATH="$HOME/.cargo/bin:$PATH"
EOF_BASH_CARGO
  replace_managed_block "$TARGET_HOME/.zshrc" "ubuntu-dev-bootstrap-cargo" <<'EOF_ZSH_CARGO'
export PATH="$HOME/.cargo/bin:$PATH"
EOF_ZSH_CARGO
}

configure_nopasswd_root() {
  section "NOPASSWD root via sudo for ${TARGET_USER}"
  local sudoers_file="/etc/sudoers.d/90-${TARGET_USER}-nopasswd"

  if sudoers_has_nopasswd; then
    log "${TARGET_USER} already appears to have NOPASSWD sudo; skipping sudoers change."
    return
  fi

  printf '%s ALL=(ALL) NOPASSWD:ALL\n' "$TARGET_USER" | sudo tee "$sudoers_file" >/dev/null
  sudo chmod 0440 "$sudoers_file"

  if sudo visudo -cf "$sudoers_file" >/dev/null && sudo visudo -c >/dev/null; then
    log "Enabled NOPASSWD sudo for ${TARGET_USER}."
  else
    sudo rm -f "$sudoers_file"
    die "sudoers validation failed; removed ${sudoers_file}."
  fi
}

install_foundation() {
  section "foundation packages"
  local packages=()
  mapfile -t packages < <(foundation_apt_packages)

  apt_install_required "${packages[@]}"

  if has_systemd; then
    sudo systemctl enable --now ssh >/dev/null 2>&1 || true
  fi

  append_shell_basics
}

ubuntu_source_file_looks_like_ubuntu_archive() {
  local file="$1"
  local base
  base="$(basename "$file")"

  # The official Ubuntu 24.04+ Deb822 file is normally named ubuntu.sources.
  [[ "$base" == "ubuntu.sources" ]] && return 0

  # For non-standard filenames, only touch obvious Ubuntu archive mirror files.
  awk '
    BEGIN { found=0 }
    /^[[:space:]]*URIs:[[:space:]]/ {
      if ($0 ~ /(archive[.]ubuntu[.]com|security[.]ubuntu[.]com|ports[.]ubuntu[.]com|cn[.]archive[.]ubuntu[.]com|mirrors[.][^[:space:]]+[/]ubuntu|mirrors[.][^[:space:]]+[/]ubuntu-ports)/) found=1
    }
    END { exit(found ? 0 : 1) }
  ' "$file" >/dev/null 2>&1
}

ubuntu_enabled_components() {
  local file

  for file in /etc/apt/sources.list.d/*.sources; do
    [[ -e "$file" ]] || continue
    awk '
      function finish_stanza() {
        if (enabled && ubuntu_uri) {
          if (components ~ /(^|[[:space:]])universe([[:space:]]|$)/) print "universe"
          if (components ~ /(^|[[:space:]])multiverse([[:space:]]|$)/) print "multiverse"
        }
        enabled=1
        ubuntu_uri=0
        components=""
      }
      BEGIN {
        enabled=1
        ubuntu_uri=0
        components=""
        uri_re="(archive[.]ubuntu[.]com|security[.]ubuntu[.]com|ports[.]ubuntu[.]com|cn[.]archive[.]ubuntu[.]com|mirrors[.][^[:space:]]+[/]ubuntu|mirrors[.][^[:space:]]+[/]ubuntu-ports|ubuntu[.]osuosl[.]org)"
      }
      /^[[:space:]]*$/ { finish_stanza(); next }
      /^[[:space:]]*Enabled:[[:space:]]*[Nn][Oo][[:space:]]*$/ { enabled=0; next }
      /^[[:space:]]*URIs:[[:space:]]/ {
        if ($0 ~ uri_re) ubuntu_uri=1
        next
      }
      /^[[:space:]]*Components:[[:space:]]/ {
        line=$0
        sub(/^[[:space:]]*Components:[[:space:]]*/, "", line)
        components=components " " line
        next
      }
      END { finish_stanza() }
    ' "$file" 2>/dev/null || true
  done

  for file in /etc/apt/sources.list /etc/apt/sources.list.d/*.list; do
    [[ -e "$file" ]] || continue
    awk '
      BEGIN {
        uri_re="(archive[.]ubuntu[.]com|security[.]ubuntu[.]com|ports[.]ubuntu[.]com|cn[.]archive[.]ubuntu[.]com|mirrors[.][^[:space:]]+[/]ubuntu|mirrors[.][^[:space:]]+[/]ubuntu-ports|ubuntu[.]osuosl[.]org)"
      }
      /^[[:space:]]*#/ { next }
      /^[[:space:]]*deb(-src)?[[:space:]]/ && $0 ~ uri_re {
        if ($0 ~ /(^|[[:space:]])universe([[:space:]]|$)/) print "universe"
        if ($0 ~ /(^|[[:space:]])multiverse([[:space:]]|$)/) print "multiverse"
      }
    ' "$file" 2>/dev/null || true
  done
}

ubuntu_universe_multiverse_enabled() {
  ubuntu_source_components_include universe multiverse
}

ubuntu_multiverse_enabled() {
  ubuntu_source_components_include multiverse
}

ubuntu_source_components_include() {
  local components=""
  local component
  components="$(ubuntu_enabled_components | sort -u | tr '\n' ' ')"
  for component in "$@"; do
    [[ " $components " == *" $component "* ]] || return 1
  done
}

foundation_apt_packages() {
  printf '%s\n' ca-certificates curl wget gnupg gpg lsb-release apt-transport-https \
    software-properties-common nano openssh-client openssh-server git \
    bash-completion command-not-found openssl bzip2 less ncurses-term
}

common_cli_apt_packages() {
  local packages=(
    build-essential git git-lfs vim tmux screen htop btop tree ncdu
    unzip zip 7zip unrar xz-utils rsync jq ripgrep fd-find fzf bat
    lsof strace file dos2unix psmisc time net-tools iproute2
    bind9-dnsutils traceroute iputils-tracepath openssh-server
  )

  if ubuntu_release_is 22.04; then
    packages+=(exa)
  else
    packages+=(eza)
  fi

  printf '%s\n' "${packages[@]}"
}

compiler_debug_apt_packages() {
  printf '%s\n' cmake ninja-build meson pkg-config gdb valgrind clang lldb llvm \
    clangd clang-format clang-tidy ltrace bear ccache linux-tools-common \
    linux-tools-generic "linux-tools-$(uname -r)" libssl-dev zlib1g-dev \
    libbz2-dev libreadline-dev libsqlite3-dev liblzma-dev libffi-dev \
    libncurses-dev libyaml-dev libpcre2-dev libgdbm-dev uuid-dev libzstd-dev
}

quality_cli_apt_packages() {
  local packages=(
    man-db manpages manpages-dev shellcheck shfmt direnv zoxide moreutils
    parallel hyperfine zstd lz4 pigz pbzip2 rename netcat-openbsd socat
    tcpdump nmap mtr-tiny whois iperf3 wireguard-tools universal-ctags
    cscope neovim plocate
  )

  if ! ubuntu_release_is 22.04; then
    packages+=(git-delta)
  fi
  if ubuntu_release_is 26.04; then
    packages+=(fastfetch)
  else
    packages+=(neofetch)
  fi

  printf '%s\n' "${packages[@]}"
}

kernel_fs_apt_packages() {
  printf '%s\n' flex bison libssl-dev libelf-dev libncurses-dev dwarves pahole \
    bc cpio kmod initramfs-tools "linux-headers-$(uname -r)" fio sysstat \
    perf-tools-unstable blktrace trace-cmd bpftrace bpfcc-tools stress-ng \
    numactl xfsprogs btrfs-progs zfsutils-linux fuse3 libfuse3-dev
}

hardware_base_apt_packages() {
  printf '%s\n' lm-sensors pciutils usbutils lshw dmidecode ethtool smartmontools \
    nvme-cli hdparm fio iotop iftop powertop
}

hardware_multiverse_apt_packages() {
  printf '%s\n' nvtop
}

document_media_base_apt_packages() {
  printf '%s\n' poppler-utils imagemagick ffmpeg webp w3m chafa
}

document_media_restricted_apt_packages() {
  printf '%s\n' ubuntu-restricted-addons ubuntu-restricted-extras
}

warn_document_media_restricted_packages() {
  if [[ "$DOCUMENT_MEDIA_RESTRICTED_NOTICE_SHOWN" -eq 1 ]]; then
    return
  fi
  warn "Ubuntu restricted media packages come from multiverse and may include third-party font/license prompts."
  DOCUMENT_MEDIA_RESTRICTED_NOTICE_SHOWN=1
}

ensure_deb822_ubuntu_components() {
  local file ts changed=0
  ts="$(date +%Y%m%d-%H%M%S)"

  for file in /etc/apt/sources.list.d/*.sources; do
    [[ -e "$file" ]] || continue
    ubuntu_source_file_looks_like_ubuntu_archive "$file" || continue
    sudo grep -qE '^[[:space:]]*Components:[[:space:]]' "$file" || continue

    if sudo grep -qE '^[[:space:]]*Components:.*\buniverse\b' "$file" && \
       sudo grep -qE '^[[:space:]]*Components:.*\bmultiverse\b' "$file"; then
      continue
    fi

    sudo cp -a "$file" "${file}.bak.ubuntu-dev-bootstrap-components.${ts}"
    sudo sed -i -E 's/^[[:space:]]*Components:.*/Components: main restricted universe multiverse/' "$file"
    log "Ensured Ubuntu components in $file: main restricted universe multiverse"
    changed=1
  done

  if [[ "$changed" -eq 1 ]]; then
    return 0
  fi
  return 0
}

enable_ubuntu_repos() {
  section "enable Ubuntu universe/multiverse repositories"

  if ubuntu_universe_multiverse_enabled; then
    log "Ubuntu source components already include universe and multiverse; skipping repository changes."
    return 0
  fi

  local used_add_repo=0
  if command -v add-apt-repository >/dev/null 2>&1; then
    if sudo add-apt-repository -y universe; then
      used_add_repo=1
    else
      warn "add-apt-repository universe failed; trying direct Deb822 source-file component update."
    fi
    if sudo add-apt-repository -y multiverse; then
      used_add_repo=1
    else
      warn "add-apt-repository multiverse failed; trying direct Deb822 source-file component update."
    fi
  else
    warn "add-apt-repository is unavailable; trying direct Deb822 source-file component update."
  fi

  # Ubuntu 24.04 commonly uses Deb822 /etc/apt/sources.list.d/ubuntu.sources.
  # If add-apt-repository is unavailable or ineffective, make sure Ubuntu archive
  # sources include universe and multiverse. This intentionally avoids third-party
  # sources such as Docker, Microsoft, GitHub, and Google.
  ensure_deb822_ubuntu_components || true

  apt_update_force

  local still_missing=()
  local pkg
  for pkg in zsh fzf tmux; do
    if ! pkg_installed "$pkg" && ! is_pkg_available "$pkg"; then
      still_missing+=("$pkg")
    fi
  done

  if ((${#still_missing[@]})); then
    warn "After enabling universe/multiverse, these common packages are still unavailable: $(join_words "${still_missing[@]}")"
    warn "The apt sources or selected mirror may still be incomplete. The script will stop before any dependent installer runs."
  elif [[ "$used_add_repo" -eq 1 ]]; then
    log "Ubuntu universe/multiverse repositories appear enabled."
  fi
}

maybe_enable_ubuntu_repos() {
  section "enable Ubuntu universe/multiverse repositories"

  if ubuntu_universe_multiverse_enabled; then
    log "Ubuntu source components already include universe and multiverse; skipping ubuntu-repos step."
    return 0
  fi

  if ask_yn "Enable Ubuntu universe/multiverse repositories? Needed by many developer packages." "Y"; then
    SECTION_PREFACE_LABEL="enable Ubuntu universe/multiverse repositories"
    enable_ubuntu_repos
  else
    warn "Skipping Ubuntu universe/multiverse repository enablement."
  fi
}

install_tailscale() {
  section "Tailscale"

  if tailscale_installed; then
    log "Tailscale is already installed; skipping installer."
    maybe_prompt_apt_upgrade "Tailscale" tailscale
  else
    curl -fsSL https://tailscale.com/install.sh | sh
  fi

  if has_systemd; then
    sudo systemctl enable --now tailscaled >/dev/null 2>&1 || true
  fi

  if cmd_exists tailscale; then
    if tailscale_logged_in; then
      log "Tailscale already appears authenticated/running; skipping 'tailscale up'."
    elif ask_yn "Run 'sudo tailscale up' now?" "Y"; then
      log "Running Tailscale registration with current OS hostname: $(current_hostname)"
      if ! run_with_tty sudo tailscale up; then
        warn "tailscale up did not complete. You can run later: sudo tailscale up"
        add_note "Tailscale is installed but not connected. Later run: sudo tailscale up"
      fi
    else
      warn "Tailscale installed but not connected. You can run later: sudo tailscale up"
    fi
  fi
}

clone_or_update() {
  local url="$1"
  local dest="$2"
  if [[ -d "$dest/.git" ]]; then
    git -C "$dest" pull --ff-only || warn "Could not update $dest; leaving it as-is."
  else
    git clone --depth=1 "$url" "$dest"
  fi
}

generated_nano_block() {
  echo 'set linenumbers'
  echo 'set softwrap'
  echo 'set tabsize 2'
  echo 'set indicator'
  echo 'set mouse'
  echo 'set whitespace "»·"'
  if [[ -d /usr/share/nano ]]; then
    echo 'include "/usr/share/nano/*.nanorc"'
  fi
}

generated_legacy_zshrc_block() {
  cat <<'EOF_LEGACY_ZSHRC'
# Managed by ubuntu_dev_bootstrap.sh
# Repair common broken SSH locale forwarded from macOS, e.g. LC_CTYPE=UTF-8.
if [[ "${LC_CTYPE:-}" == "UTF-8" ]]; then
  export LC_CTYPE=C.UTF-8
fi
if [[ -z "${LANG:-}" || "${LANG:-}" == "UTF-8" ]]; then
  export LANG=C.UTF-8
fi

export ZSH="$HOME/.oh-my-zsh"
ZSH_THEME="robbyrussell"

# Oh My Zsh update behavior
zstyle ':omz:update' mode reminder

plugins=(
  git
  z
  zsh-autosuggestions
  zsh-syntax-highlighting
)

if [[ -s "$ZSH/oh-my-zsh.sh" ]]; then
  source "$ZSH/oh-my-zsh.sh"
fi

if command -v fdfind >/dev/null 2>&1 && ! command -v fd >/dev/null 2>&1; then
  alias fd=fdfind
fi
if command -v batcat >/dev/null 2>&1 && ! command -v bat >/dev/null 2>&1; then
  alias bat=batcat
fi

fzf-history-widget() {
  BUFFER=$(fc -l -n 1 | fzf --height 40% --reverse --tac)
  CURSOR=${#BUFFER}
  zle redisplay
}
if command -v fzf >/dev/null 2>&1; then
  zle -N fzf-history-widget
  bindkey '^R' fzf-history-widget
fi

autoload -Uz compinit
compinit -u
zstyle ':completion:*' menu select

export EDITOR="nano"
export VISUAL="nano"
export PATH="$HOME/.local/bin:$PATH"

export NVM_DIR="$HOME/.nvm"
[ -s "$NVM_DIR/nvm.sh" ] && . "$NVM_DIR/nvm.sh"
[ -s "$NVM_DIR/bash_completion" ] && . "$NVM_DIR/bash_completion"
EOF_LEGACY_ZSHRC
}

legacy_file_matches_generated_zshrc_conf() {
  local file="$1" normalized generated
  [[ -f "$file" ]] || return 1
  normalized="$(mktemp)"
  register_tmp_file "$normalized"
  generated="$(mktemp)"
  register_tmp_file "$generated"
  sed -E '1s/ubuntu_dev_bootstrap_v[0-9]+[.]sh/ubuntu_dev_bootstrap.sh/' "$file" > "$normalized"
  generated_legacy_zshrc_block > "$generated"
  if cmp -s "$normalized" "$generated"; then
    rm -f "$normalized" "$generated"
    return 0
  fi
  rm -f "$normalized" "$generated"
  return 1
}

legacy_file_matches_generated_nano_conf() {
  local file="$1" tmp
  [[ -f "$file" ]] || return 1
  tmp="$(mktemp)"
  register_tmp_file "$tmp"
  generated_nano_block > "$tmp"
  if cmp -s "$file" "$tmp"; then
    rm -f "$tmp"
    return 0
  fi
  rm -f "$tmp"
  return 1
}

legacy_file_matches_generated_tmux_conf() {
  local file="$1" tmp
  [[ -f "$file" ]] || return 1
  tmp="$(mktemp)"
  register_tmp_file "$tmp"
  cat > "$tmp" <<'EOF_TMUX_LEGACY'
set -g mouse on
set -g default-terminal "screen-256color"
EOF_TMUX_LEGACY
  if cmp -s "$file" "$tmp"; then
    rm -f "$tmp"
    return 0
  fi
  rm -f "$tmp"
  return 1
}

maybe_migrate_legacy_full_file_to_managed_blocks() {
  local file="$1"
  local kind="$2"
  local ts
  [[ -f "$file" ]] || return 0
  ts="$(date +%Y%m%d-%H%M%S)"

  case "$kind" in
    zshrc)
      # Older script versions could generate the whole ~/.zshrc. Only migrate it
      # when it exactly matches that generated content. If the user added custom
      # lines, keep the file intact and append/replace only the managed block.
      if legacy_file_matches_generated_zshrc_conf "$file"; then
        cp -a "$file" "${file}.bak.legacy-full-managed.${ts}"
        : > "$file"
        log "Migrated legacy generated ~/.zshrc to managed-block mode; backup: ${file}.bak.legacy-full-managed.${ts}"
      fi
      ;;
    nanorc)
      if legacy_file_matches_generated_nano_conf "$file"; then
        cp -a "$file" "${file}.bak.legacy-full-managed.${ts}"
        : > "$file"
        log "Migrated legacy generated ~/.nanorc to managed-block mode; backup: ${file}.bak.legacy-full-managed.${ts}"
      fi
      ;;
    tmux)
      if legacy_file_matches_generated_tmux_conf "$file"; then
        cp -a "$file" "${file}.bak.legacy-full-managed.${ts}"
        : > "$file"
        log "Migrated legacy generated ~/.tmux.conf to managed-block mode; backup: ${file}.bak.legacy-full-managed.${ts}"
      fi
      ;;
  esac
}

write_zshrc() {
  # Keep user-owned ~/.zshrc content. This function only replaces the block
  # managed by this bootstrap script, so rerunning the script or installing
  # Oh My Zsh later will not wipe custom aliases/functions already in ~/.zshrc.
  local zshrc="$TARGET_HOME/.zshrc"

  backup_file "$zshrc"
  maybe_migrate_legacy_full_file_to_managed_blocks "$zshrc" zshrc

  # If an older run created a standalone managed nvm block, remove it because
  # the Oh My Zsh block below already sources nvm. This prevents duplicate nvm
  # initialization while still preserving any user-owned content outside managed blocks.
  remove_managed_block "$zshrc" "ubuntu-dev-bootstrap-nvm"

  replace_managed_block "$zshrc" "ubuntu-dev-bootstrap-zsh" <<'EOF_ZSHRC'
# Basic zsh / Oh My Zsh config managed by ubuntu-dev-bootstrap.
# This managed block is additive: user-owned config outside the block is preserved.

# Repair common broken SSH locale forwarded from macOS, e.g. LC_CTYPE=UTF-8.
if [[ "${LC_CTYPE:-}" == "UTF-8" ]]; then
  export LC_CTYPE=C.UTF-8
fi
if [[ -z "${LANG:-}" || "${LANG:-}" == "UTF-8" ]]; then
  export LANG=C.UTF-8
fi

: "${ZSH:=$HOME/.oh-my-zsh}"
: "${ZSH_THEME:=robbyrussell}"
export ZSH

# Oh My Zsh update behavior.
zstyle ':omz:update' mode reminder

# Preserve any existing plugin list and add the bootstrap defaults if absent.
typeset -ga plugins
for _ubuntu_dev_bootstrap_plugin in git z zsh-autosuggestions zsh-syntax-highlighting; do
  case " ${plugins[*]} " in
    *" $_ubuntu_dev_bootstrap_plugin "*) ;;
    *) plugins+=("$_ubuntu_dev_bootstrap_plugin") ;;
  esac
done
unset _ubuntu_dev_bootstrap_plugin

if [[ -s "$ZSH/oh-my-zsh.sh" ]]; then
  source "$ZSH/oh-my-zsh.sh"
fi

if command -v fdfind >/dev/null 2>&1 && ! command -v fd >/dev/null 2>&1; then
  alias fd=fdfind
fi
if command -v batcat >/dev/null 2>&1 && ! command -v bat >/dev/null 2>&1; then
  alias bat=batcat
fi

fzf-history-widget() {
  BUFFER=$(fc -l -n 1 | fzf --height 40% --reverse --tac)
  CURSOR=${#BUFFER}
  zle redisplay
}
if command -v fzf >/dev/null 2>&1; then
  zle -N fzf-history-widget
  bindkey '^R' fzf-history-widget
fi

autoload -Uz compinit
compinit -u
zstyle ':completion:*' menu select

export EDITOR="${EDITOR:-nano}"
export VISUAL="${VISUAL:-nano}"
case ":$PATH:" in
  *":$HOME/.local/bin:"*) ;;
  *) export PATH="$HOME/.local/bin:$PATH" ;;
esac

export NVM_DIR="$HOME/.nvm"
[ -s "$NVM_DIR/nvm.sh" ] && . "$NVM_DIR/nvm.sh"
[ -s "$NVM_DIR/bash_completion" ] && . "$NVM_DIR/bash_completion"
EOF_ZSHRC
  if [[ -n "${ACTIVE_TERMINAL_PROXY:-}" ]]; then
    write_terminal_proxy_shell_config "$ACTIVE_TERMINAL_PROXY"
  elif [[ "${TERMINAL_PROXY_CLEARED:-0}" -eq 1 ]]; then
    clear_terminal_proxy_shell_config
  fi
}

write_nano_conf() {
  section "nano config"
  backup_file "$TARGET_HOME/.nanorc"
  maybe_migrate_legacy_full_file_to_managed_blocks "$TARGET_HOME/.nanorc" nanorc
  generated_nano_block | replace_managed_block "$TARGET_HOME/.nanorc" "ubuntu-dev-bootstrap-nano"
}

write_tmux_conf() {
  section "tmux config"
  backup_file "$TARGET_HOME/.tmux.conf"
  maybe_migrate_legacy_full_file_to_managed_blocks "$TARGET_HOME/.tmux.conf" tmux
  replace_managed_block "$TARGET_HOME/.tmux.conf" "ubuntu-dev-bootstrap-tmux" <<'EOF_TMUX'
set -g mouse on
set -g default-terminal "screen-256color"
EOF_TMUX
}

install_omz_and_shell() {
  section "Oh My Zsh + zsh plugins"
  apt_install_required zsh fzf git nano tmux

  if ! command -v zsh >/dev/null 2>&1; then
    die "zsh is required for Oh My Zsh but was not installed. Check apt sources, then rerun this script."
  fi

  if omz_installed; then
    log "Oh My Zsh already installed; skipping installer."
  elif [[ -d "$TARGET_HOME/.oh-my-zsh" ]]; then
    warn "$TARGET_HOME/.oh-my-zsh exists but oh-my-zsh.sh was not found; leaving directory as-is and skipping installer."
  else
    RUNZSH=no CHSH=no KEEP_ZSHRC=yes sh -c "$(curl -fsSL https://raw.githubusercontent.com/ohmyzsh/ohmyzsh/master/tools/install.sh)" "" --unattended --keep-zshrc
  fi

  mkdir -p "$TARGET_HOME/.oh-my-zsh/custom/plugins"
  clone_or_update https://github.com/zsh-users/zsh-autosuggestions.git \
    "$TARGET_HOME/.oh-my-zsh/custom/plugins/zsh-autosuggestions"
  clone_or_update https://github.com/zsh-users/zsh-syntax-highlighting.git \
    "$TARGET_HOME/.oh-my-zsh/custom/plugins/zsh-syntax-highlighting"

  write_zshrc
  write_nano_conf
  write_tmux_conf
  append_shell_basics

  local zsh_bin current_shell
  zsh_bin="$(command -v zsh || true)"
  current_shell="$(getent passwd "$TARGET_USER" 2>/dev/null | awk -F: '{print $7; exit}')"
  if [[ -n "$zsh_bin" ]]; then
    if [[ "$current_shell" == "$zsh_bin" ]]; then
      log "Default shell is already $zsh_bin; skipping chsh."
    elif sudo chsh -s "$zsh_bin" "$TARGET_USER"; then
      log "Default shell changed to $zsh_bin. Log out/in for it to take effect."
    else
      warn "Could not change default shell automatically. You can run: chsh -s $zsh_bin"
    fi
  fi
}

install_common_cli() {
  section "common CLI/dev utilities"
  local packages=()
  mapfile -t packages < <(common_cli_apt_packages)

  apt_install "${packages[@]}"
  append_shell_basics
}

install_compiler_debug() {
  section "compiler/debug/LSP toolchain"
  local packages=()
  mapfile -t packages < <(compiler_debug_apt_packages)

  apt_install "${packages[@]}"
}

install_kernel_fs_tools() {
  section "kernel/filesystem/benchmark tools"
  local packages=()
  mapfile -t packages < <(kernel_fs_apt_packages)

  apt_install "${packages[@]}"
}

install_admin_recovery_tools() {
  section "disk/admin/recovery tools"
  apt_install \
    parted gdisk fdisk dosfstools ntfs-3g exfatprogs \
    lvm2 mdadm cryptsetup-bin efibootmgr \
    dmidecode lshw ethtool psmisc \
    cloud-image-utils
}

install_vm_guest_tools() {
  section "VM guest tools"
  apt_install \
    qemu-guest-agent \
    open-vm-tools \
    cloud-guest-utils

  if has_systemd; then
    sudo systemctl enable --now qemu-guest-agent >/dev/null 2>&1 || true
    sudo systemctl enable --now open-vm-tools >/dev/null 2>&1 || true
  fi
}

install_document_media_tools() {
  section "document/media helper tools"
  local base_packages=()
  mapfile -t base_packages < <(document_media_base_apt_packages)

  apt_install "${base_packages[@]}"

  if ubuntu_universe_multiverse_enabled; then
    warn_document_media_restricted_packages
    apt_install ubuntu-restricted-addons ubuntu-restricted-extras
  else
    log "Skipping Ubuntu restricted media packages because universe/multiverse are not enabled."
  fi
}

install_python_stack() {
  section "Python stack"
  apt_install \
    python3 \
    python3-full \
    python3-pip \
    python3-venv \
    python3-dev \
    python3-setuptools \
    python3-wheel \
    python-is-python3 \
    pipx

  if command -v pipx >/dev/null 2>&1; then
    pipx ensurepath || true
    for tool in uv ruff black ipython; do
      if pipx list 2>/dev/null | grep -q "package ${tool} "; then
        pipx upgrade "$tool" || warn "Could not upgrade pipx package: $tool"
      else
        pipx install "$tool" || warn "Could not install pipx package: $tool"
      fi
    done
  fi
}

install_node_stack() {
  section "Node.js via nvm"
  apt_install_required curl git ca-certificates

  # Keep shell profile edits managed by this script rather than nvm's installer.
  if nvm_installed; then
    log "nvm already installed; skipping installer."
  else
    curl -o- https://raw.githubusercontent.com/nvm-sh/nvm/v0.40.4/install.sh | HOME="$TARGET_HOME" NVM_DIR="$TARGET_HOME/.nvm" PROFILE=/dev/null bash
  fi

  append_shell_basics
  if ! grep -q 'NVM_DIR=.*\.nvm' "$TARGET_HOME/.zshrc" 2>/dev/null; then
    replace_managed_block "$TARGET_HOME/.zshrc" "ubuntu-dev-bootstrap-nvm" <<'EOF_ZSH_NVM'
export NVM_DIR="$HOME/.nvm"
[ -s "$NVM_DIR/nvm.sh" ] && . "$NVM_DIR/nvm.sh"
[ -s "$NVM_DIR/bash_completion" ] && . "$NVM_DIR/bash_completion"
EOF_ZSH_NVM
  fi

  export NVM_DIR="$TARGET_HOME/.nvm"
  if [[ -s "$NVM_DIR/nvm.sh" ]]; then
    # shellcheck disable=SC1091
    . "$NVM_DIR/nvm.sh"
    nvm install --lts
    nvm alias default 'lts/*'
    npm install -g pnpm yarn
  else
    warn "nvm.sh not found after install. Open a new shell and run: nvm install --lts"
  fi

  if ask_yn "Also install Ubuntu apt nodejs/npm packages? Usually unnecessary when using nvm." "N"; then
    apt_install_required nodejs npm
  fi
}



ensure_pipx_for_tldr() {
  if cmd_exists pipx; then
    return 0
  fi

  warn "Skipping TLDR because pipx is not installed. Install the Python/pipx stack first, then rerun quality-of-life CLI extras or --step tldr."
  add_note "TLDR was skipped because pipx was unavailable. Install Python/pipx, then run: pipx ensurepath; pipx install tldr"
  return 1
}

install_tldr_client() {
  section "TLDR client via pipx"

  if cmd_exists tldr; then
    log "TLDR client already installed: $(tldr --version 2>/dev/null | head -n1 || printf 'tldr')"
    return
  fi

  if ! ensure_pipx_for_tldr; then
    return
  fi

  export PATH="$TARGET_HOME/.local/bin:$PATH"
  pipx ensurepath || warn "pipx ensurepath failed. The installed TLDR command may require a new shell or PATH fix."

  if pipx list 2>/dev/null | grep -q 'package tldr '; then
    pipx upgrade tldr || warn "Could not upgrade pipx package: tldr"
  else
    if ! pipx install tldr; then
      warn "pipx install tldr failed. Check network/proxy/PyPI access, then retry with: pipx install tldr"
      add_note "TLDR installation failed. Retry later with: pipx ensurepath; pipx install tldr"
      return
    fi
  fi

  if cmd_exists tldr || [[ -x "$TARGET_HOME/.local/bin/tldr" ]]; then
    log "Installed TLDR Python client with pipx."
    if ask_yn "Update TLDR page cache now?" "Y"; then
      if cmd_exists tldr; then
        tldr --update || warn "Could not update TLDR page cache."
      else
        "$TARGET_HOME/.local/bin/tldr" --update || warn "Could not update TLDR page cache."
      fi
    fi
  else
    warn "pipx installed tldr, but 'tldr' is not on PATH yet. Run 'pipx ensurepath' and open a new shell."
    add_note "TLDR was installed with pipx but is not on PATH. Run: pipx ensurepath; then open a new shell."
  fi
}

install_quality_of_life_cli() {
  section "quality-of-life CLI extras"
  local packages=()
  mapfile -t packages < <(quality_cli_apt_packages)

  apt_install "${packages[@]}"

  append_shell_basics

  install_tldr_client
}

install_build_packaging_tools() {
  section "autotools/packaging build extras"
  apt_install \
    autoconf automake libtool gettext m4 \
    patch patchutils \
    dpkg-dev debhelper devscripts fakeroot lintian equivs
}

install_database_clients() {
  section "database clients"
  apt_install \
    sqlite3 libsqlite3-dev \
    postgresql-client \
    mysql-client \
    redis-tools
}

install_texlive_stack() {
  section "TeX Live / LaTeX toolchain"
  warn "TeX Live can be a large download and may consume several GB of disk space depending on dependencies."
  log "This script installs the Ubuntu apt-packaged TeX Live stack. Binaries should land in /usr/bin, so no custom TeX PATH is written."
  apt_install \
    texlive-latex-recommended \
    texlive-latex-extra \
    texlive-fonts-recommended \
    texlive-xetex \
    texlive-luatex \
    texlive-lang-chinese \
    texlive-bibtex-extra \
    texlive-extra-utils \
    fonts-noto-cjk \
    biber \
    latexmk \
    chktex

  hash -r 2>/dev/null || true

  local cmd missing=()
  for cmd in pdflatex xelatex lualatex latexmk biber chktex kpsewhich; do
    if ! cmd_exists "$cmd"; then
      missing+=("$cmd")
    fi
  done

  if ((${#missing[@]})); then
    warn "TeX Live step finished, but these expected commands are not on PATH: $(join_words "${missing[@]}")"
    warn "For Ubuntu apt TeX Live, these commands normally come from /usr/bin. Check apt output and rerun: bash ubuntu_dev_bootstrap.sh --step texlive"
    add_note "TeX Live appears incomplete or not on PATH. Expected apt binaries under /usr/bin; missing: $(join_words "${missing[@]}"). Rerun: bash ubuntu_dev_bootstrap.sh --step texlive"
  else
    log "TeX commands detected: pdflatex=$(command -v pdflatex), xelatex=$(command -v xelatex), latexmk=$(command -v latexmk), biber=$(command -v biber)"
    if kpsewhich ctex.sty >/dev/null 2>&1; then
      log "Chinese LaTeX support detected: $(kpsewhich ctex.sty)"
    else
      warn "ctex.sty was not found by kpsewhich. Chinese LaTeX support may be incomplete; check texlive-lang-chinese installation."
      add_note "TeX Live installed, but kpsewhich did not find ctex.sty. Check: kpsewhich ctex.sty; sudo apt install texlive-lang-chinese"
    fi
  fi
}

install_server_security_tools() {
  section "server/security maintenance tools"
  apt_install \
    ufw fail2ban unattended-upgrades needrestart apt-listchanges chrony \
    nftables iptables openvpn

  if has_systemd; then
    sudo systemctl enable --now fail2ban >/dev/null 2>&1 || true
    sudo systemctl enable --now chrony >/dev/null 2>&1 || true
  fi

  if command -v unattended-upgrade >/dev/null 2>&1; then
    if ask_yn "Enable unattended security upgrades?" "N"; then
      sudo tee /etc/apt/apt.conf.d/20auto-upgrades >/dev/null <<'EOF_AUTO_UPGRADES'
APT::Periodic::Update-Package-Lists "1";
APT::Periodic::Unattended-Upgrade "1";
EOF_AUTO_UPGRADES
      sudo dpkg-reconfigure -f noninteractive unattended-upgrades || true
    fi
  fi

  if command -v ufw >/dev/null 2>&1; then
    if ask_yn "Enable UFW firewall now? SSH will be allowed first." "Y"; then
      local detected_ssh_port="22"
      local firewall_ssh_port="22"
      if [[ -n "${SSH_CONNECTION:-}" ]]; then
        detected_ssh_port="$(awk '{print $4}' <<<"$SSH_CONNECTION")"
      fi
      prompt_read firewall_ssh_port "SSH port to allow [${detected_ssh_port:-22}]: " "${detected_ssh_port:-22}"
      sudo ufw allow "${firewall_ssh_port}/tcp"
      sudo ufw --force enable
    fi
  fi
}

install_language_runtimes() {
  section "optional language runtimes"

  if cmd_exists rustup; then
    log "rustup already installed: $(rustup --version 2>/dev/null | head -n1)."
    if ask_yn "Run 'rustup update'?" "N"; then
      rustup update || warn "rustup update failed."
    fi
  elif ask_yn "Install Rust via rustup?" "N"; then
    apt_install_required curl ca-certificates build-essential
    curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y
    append_cargo_path
  fi

  if cmd_exists go; then
    log "Go already installed: $(go version 2>/dev/null)."
    maybe_prompt_apt_upgrade "Go" golang-go
  elif ask_yn "Install Go from Ubuntu apt?" "N"; then
    apt_install_required golang-go
  fi

  if cmd_exists javac; then
    log "Java JDK already installed: $(javac -version 2>&1 | head -n1)."
    maybe_prompt_apt_upgrade "Java toolchain" openjdk-21-jdk openjdk-17-jdk default-jdk maven gradle
  elif ask_yn "Install Java JDK + Maven + Gradle?" "N"; then
    apt_update_once
    local jdk_pkg=""
    jdk_pkg="$(first_available_pkg openjdk-21-jdk openjdk-17-jdk default-jdk || true)"
    if [[ -n "$jdk_pkg" ]]; then
      apt_install_required "$jdk_pkg" maven gradle
    else
      warn "No JDK package found; skipping Java stack."
    fi
  fi
}

install_docker_official_packages() {
  section "Docker Engine from Docker official apt repository"
  apt_install_required ca-certificates curl

  if ask_yn "Remove conflicting Ubuntu Docker packages first?" "Y"; then
    apt_update_once
    local remove_pkgs=()
    local pkg
    for pkg in docker.io docker-doc docker-compose docker-compose-v2 podman-docker containerd runc; do
      if pkg_installed "$pkg"; then
        remove_pkgs+=("$pkg")
      fi
    done
    if ((${#remove_pkgs[@]})); then
      apt_get remove -y "${remove_pkgs[@]}" || true
    fi
  fi

  sudo install -m 0755 -d /etc/apt/keyrings
  sudo_with_proxy curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc
  sudo chmod a+r /etc/apt/keyrings/docker.asc

  local codename=""
  if [[ -r /etc/os-release ]]; then
    # shellcheck disable=SC1091
    . /etc/os-release
    codename="${UBUNTU_CODENAME:-${VERSION_CODENAME:-}}"
  fi
  if [[ -z "$codename" ]]; then
    die "Could not determine Ubuntu codename for Docker apt repository."
  fi

  cat <<EOF_DOCKER_SOURCES | sudo tee /etc/apt/sources.list.d/docker.sources >/dev/null
Types: deb
URIs: https://download.docker.com/linux/ubuntu
Suites: ${codename}
Components: stable
Architectures: $(dpkg --print-architecture)
Signed-By: /etc/apt/keyrings/docker.asc
EOF_DOCKER_SOURCES

  apt_update_force
  apt_install_required docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
}

first_available_pkg() {
  local pkg
  for pkg in "$@"; do
    if is_pkg_available "$pkg"; then
      printf '%s\n' "$pkg"
      return 0
    fi
  done
  return 1
}

setup_docker_user_service() {
  sudo groupadd -f docker
  if user_in_group docker; then
    log "${TARGET_USER} is already in docker group."
  else
    sudo usermod -aG docker "$TARGET_USER"
    log "Added ${TARGET_USER} to docker group. Log out/in or run 'newgrp docker' before using docker without sudo."
  fi

  if has_systemd; then
    sudo systemctl enable --now docker >/dev/null 2>&1 || true
    sudo systemctl enable containerd >/dev/null 2>&1 || true
  fi
}

install_docker_stack() {
  section "Docker"

  if docker_stack_ready; then
    log "Docker and Docker Compose already appear installed; skipping package install."
    maybe_prompt_apt_upgrade "Docker" \
      docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin \
      docker.io docker-compose-v2 docker-compose containerd runc
    setup_docker_user_service
    return
  fi

  if ask_step_yn "Docker Engine from Docker official apt repository" "Use Docker official apt repository instead of Ubuntu docker.io?" "Y"; then
    install_docker_official_packages
  else
    apt_update_once

    local compose_pkg=""
    compose_pkg="$(first_available_pkg docker-compose-v2 docker-compose-plugin docker-compose || true)"

    if [[ -n "$compose_pkg" ]]; then
      apt_install_required docker.io "$compose_pkg"
    else
      warn "No Docker Compose package found in apt; installing docker.io only."
      apt_install_required docker.io
    fi
  fi

  if ! cmd_exists docker; then
    warn "docker command not found after install step; skipping Docker group/service setup."
    return
  fi

  setup_docker_user_service
}

docker_login_prompt() {
  section "Docker Hub login"
  if ! command -v docker >/dev/null 2>&1; then
    warn "docker command not found; skipping Docker login."
    return
  fi

  if docker_credentials_detected; then
    log "Docker credential config already exists."
    if ! ask_yn "Run docker login again and overwrite/refresh credentials?" "N"; then
      return
    fi
  fi

  local docker_user docker_token
  prompt_read docker_user "Docker Hub username [paizhang]: " "paizhang"
  prompt_secret docker_token "Docker Hub token/password (input hidden, empty to skip): "
  if [[ -z "$docker_token" ]]; then
    warn "Empty token; skipping Docker login."
    return
  fi
  if printf '%s\n' "$docker_token" | docker login -u "$docker_user" --password-stdin; then
    log "Docker Hub login completed."
  else
    warn "Docker Hub login failed or was cancelled. You can retry later with: docker login -u <username> --password-stdin"
    add_note "Docker Hub login was not completed. Later: printf '<token>' | docker login -u <username> --password-stdin"
  fi
  unset docker_token
}

install_matching_nvidia_utils_if_needed() {
  if cmd_exists nvidia-smi; then
    return
  fi

  local driver_pkg branch server_suffix utils_pkg
  driver_pkg="$(nvidia_installed_driver_package || true)"
  if [[ ! "$driver_pkg" =~ ^nvidia-driver-([0-9]+)(-server)? ]]; then
    warn "Could not infer NVIDIA driver branch for nvidia-utils installation."
    return
  fi

  branch="${BASH_REMATCH[1]}"
  server_suffix="${BASH_REMATCH[2]:-}"
  utils_pkg="nvidia-utils-${branch}${server_suffix}"
  if is_pkg_available "$utils_pkg"; then
    apt_install "$utils_pkg"
  else
    warn "No apt candidate found for ${utils_pkg}; nvidia-smi may remain unavailable until the matching utils package is installed."
  fi
}

install_nvidia_driver_with_ubuntu_drivers() {
  section "NVIDIA driver via ubuntu-drivers"
  apt_install_required ubuntu-drivers-common

  if ! cmd_exists ubuntu-drivers; then
    warn "ubuntu-drivers command is not available after installing ubuntu-drivers-common; skipping NVIDIA driver install."
    add_note "NVIDIA driver was not installed because ubuntu-drivers was unavailable. Check: apt-cache policy ubuntu-drivers-common"
    return
  fi

  local default_profile="2"
  if gnome_desktop_present; then
    default_profile="1"
  fi

  cat >&4 <<'EOF_NVIDIA_DRIVER_MENU'
Choose NVIDIA driver profile:
  1) Generic desktop/workstation driver (ubuntu-drivers install)
  2) Server/compute driver (ubuntu-drivers install --gpgpu)
  0) Skip driver installation
EOF_NVIDIA_DRIVER_MENU

  local profile
  prompt_read profile "Choose [${default_profile}]: " "$default_profile"
  case "$profile" in
    1)
      log "Available generic NVIDIA drivers for this hardware:"
      sudo ubuntu-drivers list || true
      if ask_yn "Install the auto-selected generic NVIDIA driver now? This may replace conflicting NVIDIA driver packages and usually requires a reboot." "Y"; then
        if sudo_with_proxy DEBIAN_FRONTEND=noninteractive ubuntu-drivers install; then
          install_matching_nvidia_utils_if_needed
          log "NVIDIA generic driver installation finished."
          add_note "Reboot before relying on the NVIDIA driver if nvidia-smi does not work in this session."
        else
          warn "ubuntu-drivers failed to install the generic NVIDIA driver."
          add_note "NVIDIA driver installation failed. Check: sudo ubuntu-drivers list; sudo ubuntu-drivers install"
        fi
      fi
      ;;
    2)
      log "Available compute/server NVIDIA drivers for this hardware:"
      sudo ubuntu-drivers list --gpgpu || true
      if ask_yn "Install the auto-selected compute/server NVIDIA driver now? This may replace conflicting NVIDIA driver packages and usually requires a reboot." "Y"; then
        if sudo_with_proxy DEBIAN_FRONTEND=noninteractive ubuntu-drivers install --gpgpu; then
          install_matching_nvidia_utils_if_needed
          log "NVIDIA compute/server driver installation finished."
          add_note "Reboot before relying on the NVIDIA driver if nvidia-smi does not work in this session."
        else
          warn "ubuntu-drivers failed to install the compute/server NVIDIA driver."
          add_note "NVIDIA compute driver installation failed. Check: sudo ubuntu-drivers list --gpgpu; sudo ubuntu-drivers install --gpgpu"
        fi
      fi
      ;;
    0|"")
      log "Skipping NVIDIA driver installation."
      ;;
    *)
      warn "Invalid NVIDIA driver profile; skipping driver installation."
      ;;
  esac
}

install_nvidia_container_toolkit() {
  if ! cmd_exists docker; then
    warn "Docker command is not installed; skipping NVIDIA Container Toolkit."
    add_note "NVIDIA Container Toolkit was skipped because Docker is not installed. Install Docker first, then run: bash ubuntu_dev_bootstrap.sh --step nvidia-container"
    return
  fi

  if nvidia_container_toolkit_installed; then
    log "NVIDIA Container Toolkit already appears installed; skipping package install."
  else
    apt_install_required ca-certificates curl gnupg
    sudo install -m 0755 -d /usr/share/keyrings /etc/apt/sources.list.d

    local key_tmp list_tmp
    key_tmp="$(mktemp)"
    register_tmp_file "$key_tmp"
    if ! curl_with_proxy -fsSL https://nvidia.github.io/libnvidia-container/gpgkey -o "$key_tmp"; then
      warn "Could not download NVIDIA Container Toolkit signing key. Check network/proxy and retry later."
      add_note "NVIDIA Container Toolkit repo setup failed while downloading the signing key. Retry: bash ubuntu_dev_bootstrap.sh --step nvidia-container"
      return 1
    fi
    if ! sudo gpg --dearmor --yes -o /usr/share/keyrings/nvidia-container-toolkit-keyring.gpg "$key_tmp"; then
      warn "Could not install NVIDIA Container Toolkit signing key."
      add_note "NVIDIA Container Toolkit repo setup failed while installing the signing key. Retry: bash ubuntu_dev_bootstrap.sh --step nvidia-container"
      return 1
    fi
    sudo chmod 0644 /usr/share/keyrings/nvidia-container-toolkit-keyring.gpg
    rm -f "$key_tmp"

    list_tmp="$(mktemp)"
    register_tmp_file "$list_tmp"
    if ! curl_with_proxy -fsSL https://nvidia.github.io/libnvidia-container/stable/deb/nvidia-container-toolkit.list -o "$list_tmp"; then
      warn "Could not download NVIDIA Container Toolkit apt source list. Check network/proxy and retry later."
      add_note "NVIDIA Container Toolkit repo setup failed while downloading the apt source list. Retry: bash ubuntu_dev_bootstrap.sh --step nvidia-container"
      return 1
    fi
    if ! sed 's#deb https://#deb [signed-by=/usr/share/keyrings/nvidia-container-toolkit-keyring.gpg] https://#g' "$list_tmp" | \
      sudo tee /etc/apt/sources.list.d/nvidia-container-toolkit.list >/dev/null; then
      warn "Could not write NVIDIA Container Toolkit apt source list."
      add_note "NVIDIA Container Toolkit repo setup failed while writing the apt source list. Retry: bash ubuntu_dev_bootstrap.sh --step nvidia-container"
      return 1
    fi
    rm -f "$list_tmp"

    apt_update_force
    apt_install_required nvidia-container-toolkit
  fi

  if ! cmd_exists nvidia-ctk; then
    warn "nvidia-ctk command is not available after installing NVIDIA Container Toolkit."
    add_note "NVIDIA Container Toolkit installed incompletely; check: apt-cache policy nvidia-container-toolkit"
    return 1
  fi

  if ask_yn "Configure Docker to use the NVIDIA runtime now? This updates /etc/docker/daemon.json and restarts Docker." "Y"; then
    if sudo nvidia-ctk runtime configure --runtime=docker; then
      if has_systemd; then
        sudo systemctl restart docker || warn "Could not restart Docker after NVIDIA runtime configuration."
      else
        warn "systemd is not available; restart Docker manually so the NVIDIA runtime takes effect."
        add_note "Restart Docker manually so the NVIDIA runtime configuration takes effect."
      fi
    else
      warn "nvidia-ctk failed to configure the Docker runtime."
      add_note "NVIDIA Container Toolkit installed, but Docker runtime configuration failed. Retry: sudo nvidia-ctk runtime configure --runtime=docker && sudo systemctl restart docker"
    fi
  fi

  if docker_nvidia_runtime_available; then
    log "Docker reports an NVIDIA runtime."
    return 0
  else
    warn "Docker does not yet report an NVIDIA runtime."
    add_note "Docker does not report an NVIDIA runtime. Check: sudo docker info --format '{{json .Runtimes}}'"
    return 1
  fi
}

run_nvidia_docker_smoke_test() {
  if ! docker_nvidia_runtime_available; then
    warn "Skipping Docker GPU smoke test because Docker does not report an NVIDIA runtime."
    return
  fi

  if ! nvidia_smi_ready; then
    warn "Skipping Docker GPU smoke test because host nvidia-smi is not ready. Reboot after driver installation, then rerun the nvidia-container step."
    return
  fi

  if ask_yn "Run Docker GPU smoke test now? Pulls the ubuntu image and runs: sudo docker run --rm --runtime=nvidia --gpus all ubuntu nvidia-smi" "N"; then
    if sudo docker run --rm --runtime=nvidia --gpus all ubuntu nvidia-smi; then
      log "Docker GPU smoke test succeeded."
    else
      warn "Docker GPU smoke test failed."
      add_note "Docker GPU smoke test failed. Retry: sudo docker run --rm --runtime=nvidia --gpus all ubuntu nvidia-smi"
    fi
  fi
}

install_nvidia_driver_step() {
  section "NVIDIA driver"

  local devices=""
  devices="$(nvidia_pci_devices || true)"
  if [[ -z "$devices" ]]; then
    log "No NVIDIA GPU hardware detected; skipping NVIDIA driver step."
    return
  fi

  log "NVIDIA GPU hardware detected:"
  printf '%s\n' "$devices" | sed 's/^/  /'

  if nvidia_smi_ready; then
    log "nvidia-smi is already working; skipping NVIDIA driver installation."
    nvidia_smi_summary | sed 's/^/  /' || true
    local nvidia_pkgs=()
    mapfile -t nvidia_pkgs < <(nvidia_installed_driver_package_names)
    if ((${#nvidia_pkgs[@]})); then
      maybe_prompt_apt_upgrade "NVIDIA driver packages" "${nvidia_pkgs[@]}"
    fi
    return
  fi

  if cmd_exists nvidia-smi; then
    warn "nvidia-smi is installed but cannot query NVIDIA GPUs."
  fi

  if ask_yn "Install NVIDIA driver using Ubuntu's ubuntu-drivers tool?" "Y"; then
    install_nvidia_driver_with_ubuntu_drivers
  else
    warn "Skipping NVIDIA driver installation."
  fi
}

install_nvidia_container_step() {
  section "NVIDIA Container Toolkit"

  if ! cmd_exists docker; then
    log "Docker command is not installed; skipping NVIDIA Container Toolkit step."
    return
  fi

  if nvidia_container_toolkit_installed && docker_nvidia_runtime_available; then
    log "NVIDIA Container Toolkit and Docker NVIDIA runtime already appear ready; skipping setup."
    maybe_prompt_apt_upgrade "NVIDIA Container Toolkit" \
      nvidia-container-toolkit nvidia-container-toolkit-base libnvidia-container-tools libnvidia-container1
    return
  fi

  if nvidia_container_toolkit_installed; then
    log "NVIDIA Container Toolkit already appears installed; Docker NVIDIA runtime is not configured/detected."
    maybe_prompt_apt_upgrade "NVIDIA Container Toolkit" \
      nvidia-container-toolkit nvidia-container-toolkit-base libnvidia-container-tools libnvidia-container1
    if install_nvidia_container_toolkit && docker_nvidia_runtime_available; then
      run_nvidia_docker_smoke_test
    fi
    return
  fi

  if ask_yn "Install/configure NVIDIA Container Toolkit for Docker GPU workloads?" "Y"; then
    if install_nvidia_container_toolkit && docker_nvidia_runtime_available; then
      run_nvidia_docker_smoke_test
    fi
  else
    warn "Skipping NVIDIA Container Toolkit installation."
  fi
}

install_virtualization_stack() {
  section "QEMU/libvirt/remote filesystem tools"
  apt_install \
    qemu-system-x86 \
    qemu-utils \
    virt-manager \
    libvirt-daemon-system \
    libvirt-clients \
    bridge-utils \
    ovmf \
    cloud-image-utils \
    sshfs \
    nfs-common \
    cifs-utils

  sudo usermod -aG libvirt,kvm "$TARGET_USER" || true

  if has_systemd; then
    sudo systemctl enable --now libvirtd >/dev/null 2>&1 || true
  fi

  log "Added ${TARGET_USER} to libvirt/kvm groups if available. Log out/in for group changes."
}

install_hardware_tools() {
  section "hardware/monitoring tools"
  local base_packages=()
  mapfile -t base_packages < <(hardware_base_apt_packages)

  apt_install "${base_packages[@]}"

  if ubuntu_multiverse_enabled; then
    apt_install nvtop
  else
    log "Skipping nvtop because Ubuntu multiverse is not enabled."
  fi

  if command -v sensors-detect >/dev/null 2>&1; then
    if ask_yn "Run 'sudo sensors-detect --auto' now?" "Y"; then
      sudo sensors-detect --auto || warn "sensors-detect failed or was cancelled."
      sensors || true
    fi
  fi
}

install_desktop_stack() {
  section "desktop utilities/fonts"
  apt_install \
    gnome-tweaks \
    gnome-shell-extensions \
    gnome-remote-desktop \
    dconf-editor \
    flameshot \
    xclip xsel wl-clipboard xauth \
    fonts-firacode \
    fonts-noto-core \
    fonts-noto-cjk \
    fonts-noto-color-emoji
}


install_gnome_desktop_environment() {
  section "GNOME desktop environment"
  warn "This is a large GUI install. On a minimal server/cloud VM it may take a while and consume significant disk space."

  local desktop_pkg=""
  desktop_pkg="$(first_available_pkg ubuntu-desktop-minimal ubuntu-desktop gnome-session || true)"
  if [[ -n "$desktop_pkg" ]]; then
    apt_install "$desktop_pkg" gdm3 gnome-remote-desktop gnome-control-center gnome-terminal xwayland
  else
    warn "No Ubuntu/GNOME desktop meta package was found; installing core GNOME packages instead."
    apt_install gnome-shell gnome-session gdm3 gnome-control-center gnome-terminal gnome-remote-desktop xwayland
  fi

  if has_systemd; then
    sudo systemctl set-default graphical.target >/dev/null 2>&1 || true
    sudo systemctl enable --now gdm.service >/dev/null 2>&1 || \
      sudo systemctl enable --now gdm3.service >/dev/null 2>&1 || true
  else
    warn "systemd is not available; cannot enable GDM automatically."
  fi
}

grd_system_home() {
  local home=""
  home="$(getent passwd gnome-remote-desktop 2>/dev/null | awk -F: '{print $6; exit}' || true)"
  printf '%s' "${home:-/var/lib/gnome-remote-desktop}"
}



validate_grd_tls_pair() {
  local cert="$1" key="$2" cert_pub key_pub

  sudo test -s "$cert" || return 1
  sudo test -s "$key" || return 1
  sudo openssl x509 -in "$cert" -noout -checkend 86400 >/dev/null 2>&1 || return 1
  sudo openssl pkey -in "$key" -noout >/dev/null 2>&1 || return 1

  cert_pub="$(sudo openssl x509 -in "$cert" -pubkey -noout 2>/dev/null | openssl pkey -pubin -outform DER 2>/dev/null | sha256sum | awk '{print $1}')" || return 1
  key_pub="$(sudo openssl pkey -in "$key" -pubout 2>/dev/null | openssl pkey -pubin -outform DER 2>/dev/null | sha256sum | awk '{print $1}')" || return 1
  [[ -n "$cert_pub" && "$cert_pub" == "$key_pub" ]]
}

generate_grd_tls_pair() {
  local cert="$1" key="$2" cn="$3" san

  sudo rm -f "$cert" "$key"
  san="subjectAltName=DNS:${cn},DNS:localhost,IP:127.0.0.1"

  if ! sudo openssl req -x509 -newkey rsa:4096 -sha256 -days 825 -nodes \
      -subj "/CN=${cn}" \
      -addext "$san" \
      -keyout "$key" \
      -out "$cert" >/dev/null 2>&1; then
    warn "OpenSSL certificate generation with subjectAltName failed; retrying without SAN."
    sudo openssl req -x509 -newkey rsa:4096 -sha256 -days 825 -nodes \
      -subj "/CN=${cn}" \
      -keyout "$key" \
      -out "$cert" >/dev/null
  fi
}

prepare_grd_tls() {
  local grd_home tls_dir cn regenerate="N"
  grd_home="$(grd_system_home)"
  tls_dir="$grd_home/.local/share/gnome-remote-desktop/certificates"
  GRD_TLS_KEY="$tls_dir/rdp-tls.key"
  GRD_TLS_CRT="$tls_dir/rdp-tls.crt"
  cn="$(current_hostname)"
  cn="${cn:-ubuntu-grd}"

  if id -u gnome-remote-desktop >/dev/null 2>&1; then
    sudo install -d -o gnome-remote-desktop -g gnome-remote-desktop -m 0700 "$tls_dir"
  else
    sudo install -d -m 0700 "$tls_dir"
  fi

  # The certificate directory is commonly owned by the gnome-remote-desktop
  # system user with mode 0700, so use sudo for existence checks. A normal
  # user-level [[ -s ... ]] check would often report false even when the files
  # exist and are valid.
  if sudo test -s "$GRD_TLS_KEY" && sudo test -s "$GRD_TLS_CRT"; then
    if validate_grd_tls_pair "$GRD_TLS_CRT" "$GRD_TLS_KEY"; then
      if ask_yn "Existing valid GRD TLS certificate/key found. Regenerate?" "N"; then
        regenerate="Y"
      else
        log "Reusing existing valid GRD TLS certificate/key."
      fi
    else
      warn "Existing GRD TLS certificate/key is invalid, expired, unreadable, or mismatched; regenerating."
      regenerate="Y"
    fi
  else
    regenerate="Y"
  fi

  if [[ "$regenerate" == "Y" ]]; then
    generate_grd_tls_pair "$GRD_TLS_CRT" "$GRD_TLS_KEY" "$cn"
  fi

  # Always normalize ownership and permissions, even when reusing existing
  # valid files. Otherwise grdctl can accept a path that the service cannot
  # later read, which may surface as certificate/BIO errors when enabling RDP.
  if id -u gnome-remote-desktop >/dev/null 2>&1; then
    sudo chown gnome-remote-desktop:gnome-remote-desktop "$GRD_TLS_KEY" "$GRD_TLS_CRT"
  fi
  sudo chmod 0600 "$GRD_TLS_KEY" || true
  sudo chmod 0644 "$GRD_TLS_CRT" || true

  if ! validate_grd_tls_pair "$GRD_TLS_CRT" "$GRD_TLS_KEY"; then
    warn "Generated or existing GRD TLS certificate/key did not validate. GRD enablement may fail."
    add_note "GRD TLS certificate/key validation failed. Regenerate manually and run: sudo grdctl --system rdp set-tls-key <key>; sudo grdctl --system rdp set-tls-cert <cert>"
    return 1
  fi

  log "Prepared valid GRD TLS certificate/key: $GRD_TLS_CRT / $GRD_TLS_KEY"
}

allow_grd_rdp_firewall_if_needed() {
  if ! cmd_exists ufw; then
    if ask_yn "UFW is not installed. Install UFW and add a GRD RDP rule for TCP/3389?" "Y"; then
      apt_install_required ufw
    else
      add_note "UFW is not installed. If another firewall or cloud security group is used, allow TCP/3389 for GRD."
      return
    fi
  fi

  if ask_yn "Allow GNOME Remote Desktop RDP port 3389/tcp in UFW?" "Y"; then
    sudo ufw allow 3389/tcp
    if sudo ufw status 2>/dev/null | grep -qi '^Status:[[:space:]]*active'; then
      sudo ufw reload || true
      log "UFW allows TCP/3389 for GRD Remote Login."
    else
      log "Added UFW allow rule for TCP/3389. UFW is currently inactive; the rule will apply when UFW is enabled."
    fi
  else
    warn "Skipped UFW allow rule for GRD TCP/3389."
    add_note "GRD may be unreachable until TCP/3389 is allowed in UFW and any cloud/security-group firewall."
  fi
}



collect_local_ip_addresses() {
  local lines="" ts4="" ts6=""

  if cmd_exists ip; then
    lines+="$(ip -o -4 addr show scope global 2>/dev/null | awk '{split($4,a,"/"); print a[1] " (" $2 ")"}')"$'\n'
    lines+="$(ip -o -6 addr show scope global 2>/dev/null | awk '{split($4,a,"/"); print a[1] " (" $2 ")"}')"$'\n'
  fi

  if cmd_exists hostname; then
    lines+="$(hostname -I 2>/dev/null | tr ' ' '\n' | awk 'NF {print $1 " (hostname -I)"}')"$'\n'
  fi

  if cmd_exists tailscale; then
    ts4="$(try_timeout 5 tailscale ip -4 2>/dev/null || true)"
    ts6="$(try_timeout 5 tailscale ip -6 2>/dev/null || true)"
    if [[ -n "$ts4" ]]; then
      lines+="$(printf '%s\n' "$ts4" | awk 'NF {print $1 " (tailscale)"}')"$'\n'
    fi
    if [[ -n "$ts6" ]]; then
      lines+="$(printf '%s\n' "$ts6" | awk 'NF {print $1 " (tailscale)"}')"$'\n'
    fi
  fi

  printf '%s\n' "$lines" | awk 'NF && !seen[$0]++'
}

print_grd_connection_addresses() {
  local ips ip joined=""
  ips="$(collect_local_ip_addresses || true)"

  section "GRD connection addresses"
  if [[ -z "$ips" ]]; then
    warn "No local IP addresses were detected. Run later: ip addr; tailscale ip -4; tailscale ip -6"
    add_note "GRD RDP listens on TCP/3389. Check addresses with: ip addr; tailscale ip -4; tailscale ip -6"
    return
  fi

  printf '%s\n' "$ips" | while IFS= read -r ip; do
    [[ -n "$ip" ]] && printf '  - %s:3389\n' "$ip"
  done

  joined="$(printf '%s\n' "$ips" | awk 'BEGIN{ORS=""} NF {if (seen++) printf "; "; printf "%s", $0}')"
  add_note "GRD RDP TCP/3389 connection addresses: $joined"
}
print_grd_microsoft_client_note() {
  warn "Microsoft Remote Desktop / mstsc compatibility note: GRD Remote Login often needs 'use redirection server name:i:1'. If the client fails before the GNOME login screen, try 'enablecredsspsupport:i:0'. For self-signed GRD certificates on trusted networks, 'authentication level:i:0' can bypass certificate/authentication prompts."
  add_note "Microsoft Remote Desktop/mstsc compatibility flags for GRD: use redirection server name:i:1; enablecredsspsupport:i:0; and, on trusted links only, authentication level:i:0"
}

grd_rdp_enabled() {
  local status
  status="$(grd_system_status || true)"
  [[ -n "$status" ]] || return 1

  awk '
    BEGIN { in_rdp = 0; found = 0 }
    /^[[:space:]]*RDP:/ {
      in_rdp = 1
      line = tolower($0)
      if (line ~ /(enabled|yes|true)/) found = 1
      next
    }
    /^[^[:space:]].*:/ && $0 !~ /^[[:space:]]*RDP:/ {
      in_rdp = 0
    }
    in_rdp {
      line = tolower($0)
      if (line ~ /(enabled|status)[[:space:]]*:[[:space:]]*(yes|true|enabled)/) found = 1
      if (line ~ /^[[:space:]]*enabled[[:space:]]*$/) found = 1
    }
    END { exit(found ? 0 : 1) }
  ' <<< "$status"
}

verify_grd_rdp_enabled_after_start() {
  if grd_rdp_enabled; then
    log "GRD system RDP backend reports enabled."
    return 0
  fi

  warn "GRD system status does not report RDP as enabled after service start; retrying enable once."
  if ! sudo grdctl --system rdp enable; then
    warn "Retrying 'grdctl --system rdp enable' failed."
    add_note "GRD RDP did not report enabled. Check: sudo grdctl --system status; journalctl -u gnome-remote-desktop.service -b"
    return 1
  fi

  sudo systemctl restart gnome-remote-desktop.service >/dev/null 2>&1 || true
  sleep 1
  if grd_rdp_enabled; then
    log "GRD system RDP backend reports enabled after retry."
    return 0
  fi

  warn "GRD RDP still does not report enabled after retry."
  add_note "GRD RDP may still be disabled. Check: sudo grdctl --system status; sudo grdctl --system rdp enable; journalctl -u gnome-remote-desktop.service -b"
  return 1
}

configure_gnome_remote_desktop() {
  section "GNOME Remote Desktop / RDP Remote Login"

  if ! has_systemd; then
    warn "systemd is required for GNOME Remote Desktop remote-login service management; skipping GRD enablement."
    return
  fi

  apt_install_required gnome-remote-desktop openssl

  if ! cmd_exists grdctl; then
    warn "grdctl command not found after installing gnome-remote-desktop; cannot configure GRD automatically."
    return
  fi
  if ! grd_system_mode_supported; then
    warn "This gnome-remote-desktop/grdctl does not support --system Remote Login. Ubuntu 22.04 only provides user-session desktop sharing here; skipping system GRD configuration."
    add_note "System GNOME Remote Desktop Remote Login was skipped because grdctl --system is unavailable on this Ubuntu release. Use Ubuntu 24.04 or 26.04 for this scripted GRD Remote Login flow."
    return
  fi

  # Some minimal/headless installs need the system user and tmpfiles to be
  # materialized before --system mode works reliably.
  sudo systemd-sysusers /usr/lib/sysusers.d/gnome-remote-desktop-sysusers.conf >/dev/null 2>&1 || true
  sudo systemd-tmpfiles --create /usr/lib/tmpfiles.d/gnome-remote-desktop-tmpfiles.conf >/dev/null 2>&1 || true

  GRD_TLS_KEY=""
  GRD_TLS_CRT=""
  prepare_grd_tls || return

  # TLS/auth settings cannot be changed safely while the backend is enabled.
  sudo grdctl --system rdp disable >/dev/null 2>&1 || true
  sudo grdctl --system rdp set-auth-methods credentials >/dev/null 2>&1 || true
  sudo grdctl --system rdp set-tls-key "$GRD_TLS_KEY"
  sudo grdctl --system rdp set-tls-cert "$GRD_TLS_CRT"

  warn "GRD Remote Login uses a system RDP gateway username/password first, then shows GDM for normal Linux user login."
  if ask_yn "Set/reset GRD RDP gateway credentials now?" "Y"; then
    warn "For safety, credentials will be entered in grdctl's interactive prompt instead of being passed as process arguments."
    if run_with_tty sudo grdctl --system rdp set-credentials; then
      log "GRD RDP gateway credentials configured."
      if sudo grdctl --system status --show-credentials >/dev/null 2>&1; then
        log "GRD system credentials check completed."
      else
        warn "Could not verify GRD credentials with '--show-credentials'. Check manually with: sudo grdctl --system status --show-credentials"
      fi
    else
      warn "GRD credential setup failed or was cancelled. RDP login may fail until credentials are set."
      add_note "Set GRD gateway credentials later with: sudo grdctl --system rdp set-credentials"
    fi
  else
    warn "Skipped GRD credential setup. Run later: sudo grdctl --system rdp set-credentials"
  fi

  if ! sudo grdctl --system rdp enable; then
    warn "grdctl could not enable RDP. If the error mentions 'RDP server certificate is invalid' or 'BIO_new failed', regenerating TLS cert/key once and retrying."
    sudo rm -f "$GRD_TLS_KEY" "$GRD_TLS_CRT"
    if prepare_grd_tls; then
      sudo grdctl --system rdp set-tls-key "$GRD_TLS_KEY"
      sudo grdctl --system rdp set-tls-cert "$GRD_TLS_CRT"
      if ! sudo grdctl --system rdp enable; then
        warn "GRD still could not enable RDP after regenerating TLS files."
        add_note "GRD enablement failed. Check: sudo grdctl --system status; journalctl -u gnome-remote-desktop.service -b. Then rerun: bash ubuntu_dev_bootstrap.sh --step grd"
        return
      fi
    else
      add_note "GRD TLS regeneration failed. Check certificate/key files, then rerun: bash ubuntu_dev_bootstrap.sh --step grd"
      return
    fi
  fi

  sudo systemctl enable --now gdm.service >/dev/null 2>&1 || \
    sudo systemctl enable --now gdm3.service >/dev/null 2>&1 || true
  if sudo systemctl enable --now gnome-remote-desktop.service; then
    sudo systemctl restart gnome-remote-desktop.service || true
  else
    warn "Could not enable/start gnome-remote-desktop.service automatically."
    add_note "GRD service was not started. Check: systemctl status gnome-remote-desktop.service; journalctl -u gnome-remote-desktop.service -b"
  fi
  if ! grd_service_active; then
    warn "gnome-remote-desktop.service is not active after enable/start."
    add_note "GRD service is not active. Check: systemctl status gnome-remote-desktop.service; journalctl -u gnome-remote-desktop.service -b"
  fi
  verify_grd_rdp_enabled_after_start || true
  verify_grd_rdp_port_listening || true
  allow_grd_rdp_firewall_if_needed

  local status_summary=""
  status_summary="$(grd_system_status | tr '\n' '; ' | sed -E 's/[[:space:]]+/ /g' | cut -c1-300)"
  if [[ -n "$status_summary" ]]; then
    log "GRD system status: $status_summary"
  fi
  log "GRD Remote Login should listen on RDP TCP/3389 when GDM and gnome-remote-desktop are healthy."
  print_grd_connection_addresses
  print_grd_microsoft_client_note
}

gnome_remote_desktop_flow() {
  section "GNOME desktop / GRD check"

  if grd_ready; then
    log "GNOME Remote Desktop RDP already appears enabled and listening; skipping GRD configuration."
    return
  fi

  if [[ "${RUN_STEP:-}" != "grd" ]] && desktop_environment_present; then
    log "Desktop environment already detected; skipping GNOME desktop and GRD prompts."
    return
  fi

  if ! ubuntu_release_at_least 24.04; then
    log "Skipping GRD Remote Login: Ubuntu 22.04 gnome-remote-desktop does not provide grdctl --system."
    if gnome_desktop_present; then
      log "GNOME desktop environment detected; skipping GNOME desktop install prompt."
      return
    fi
    if desktop_environment_present; then
      log "Non-GNOME desktop environment detected; skipping GNOME desktop install prompt."
      return
    fi
    warn "GNOME desktop environment was not detected."
    if ask_step_yn "GNOME desktop environment" "Install GNOME desktop environment now? GRD Remote Login is not available on Ubuntu 22.04." "N"; then
      install_gnome_desktop_environment
    fi
    return
  fi

  if gnome_desktop_present; then
    log "GNOME desktop environment detected."
    if grd_installed; then
      log "GNOME Remote Desktop is installed."
    fi
    if ask_step_yn "GNOME Remote Desktop / RDP Remote Login" "Configure/enable GNOME Remote Desktop Remote Login (RDP)?" "N"; then
      configure_gnome_remote_desktop
    fi
    return
  fi

  if desktop_environment_present; then
    log "A non-GNOME desktop environment is already detected; skipping GNOME desktop and GRD prompts."
    return
  fi

  warn "GNOME desktop environment was not detected."
  if ask_step_yn "GNOME desktop environment" "Install GNOME desktop environment now? Required for GRD Remote Login." "N"; then
    install_gnome_desktop_environment
    if ask_step_yn "GNOME Remote Desktop / RDP Remote Login" "Configure/enable GNOME Remote Desktop Remote Login (RDP) now?" "Y"; then
      configure_gnome_remote_desktop
    fi
  else
    warn "Skipping GRD because GNOME desktop is not installed."
  fi
}

install_chrome() {
  section "Google Chrome"
  local arch deb

  if cmd_exists google-chrome || pkg_installed google-chrome-stable; then
    log "Google Chrome already installed; skipping .deb download."
    maybe_prompt_apt_upgrade "Google Chrome" google-chrome-stable
    return
  fi

  arch="$(dpkg --print-architecture)"
  if [[ "$arch" != "amd64" ]]; then
    warn "Google Chrome stable .deb is amd64-only in this script; current arch is $arch. Skipping."
    return
  fi

  deb="$(mktemp /tmp/google-chrome-stable_current_amd64.XXXXXX.deb)"
  register_tmp_file "$deb"
  if wget -O "$deb" https://dl.google.com/linux/direct/google-chrome-stable_current_amd64.deb && apt_get install -y "$deb"; then
    rm -f "$deb"
  else
    rm -f "$deb"
    warn "Google Chrome install failed. Check network/proxy or retry later: bash ubuntu_dev_bootstrap.sh --step chrome"
    add_note "Google Chrome installation failed. Retry later: bash ubuntu_dev_bootstrap.sh --step chrome"
  fi
}

install_vscode() {
  section "Visual Studio Code"
  local arch

  if cmd_exists code || pkg_installed code; then
    log "VS Code already installed; skipping repository setup/install."
    maybe_prompt_apt_upgrade "VS Code" code
    return
  fi

  arch="$(dpkg --print-architecture)"
  case "$arch" in
    amd64|arm64|armhf) ;;
    *)
      warn "VS Code apt repository supports amd64/arm64/armhf in this script; current arch is $arch. Skipping."
      return
      ;;
  esac

  apt_install_required wget gpg apt-transport-https
  sudo mkdir -p /usr/share/keyrings /etc/apt/sources.list.d
  wget -qO- https://packages.microsoft.com/keys/microsoft.asc | gpg --dearmor | sudo tee /usr/share/keyrings/microsoft.gpg >/dev/null
  sudo chmod 0644 /usr/share/keyrings/microsoft.gpg

  cat <<EOF_VSCODE | sudo tee /etc/apt/sources.list.d/vscode.sources >/dev/null
Types: deb
URIs: https://packages.microsoft.com/repos/code
Suites: stable
Components: main
Architectures: amd64,arm64,armhf
Signed-By: /usr/share/keyrings/microsoft.gpg
EOF_VSCODE

  apt_update_force
  apt_install_required code
}

install_vscode_tunnel_service() {
  section "VS Code tunnel service"
  if ! command -v code >/dev/null 2>&1; then
    warn "code command not found; skipping tunnel service."
    return
  fi

  if vscode_tunnel_service_detected; then
    log "A VS Code tunnel user service already appears installed; skipping service install."
    return
  fi

  if has_systemd; then
    sudo loginctl enable-linger "$TARGET_USER" || true
  fi

  warn "'code tunnel service install' may open a browser/device-code authentication flow."
  if ! run_with_tty code tunnel service install; then
    warn "VS Code tunnel service install did not complete. You can retry later: code tunnel service install"
    add_note "VS Code tunnel service was not installed. Later run: code tunnel service install"
  fi
}

install_github_cli() {
  section "GitHub CLI"
  if cmd_exists gh || pkg_installed gh; then
    log "GitHub CLI already installed; skipping repository setup/install."
    maybe_prompt_apt_upgrade "GitHub CLI" gh
    return
  fi

  apt_install_required wget
  sudo mkdir -p -m 755 /etc/apt/keyrings /etc/apt/sources.list.d
  local keyring_tmp
  keyring_tmp="$(mktemp)"
  register_tmp_file "$keyring_tmp"
  wget -nv -O "$keyring_tmp" https://cli.github.com/packages/githubcli-archive-keyring.gpg
  cat "$keyring_tmp" | sudo tee /etc/apt/keyrings/githubcli-archive-keyring.gpg >/dev/null
  rm -f "$keyring_tmp"
  sudo chmod go+r /etc/apt/keyrings/githubcli-archive-keyring.gpg
  echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" | \
    sudo tee /etc/apt/sources.list.d/github-cli.list >/dev/null
  apt_update_force
  apt_install_required gh
}

setup_git_and_github() {
  section "Git/GitHub setup"
  local git_name git_email gh_token current_name current_email

  if ! cmd_exists git; then
    warn "git is not installed; installing it because Git/GitHub setup depends on git."
    apt_install_required git
  fi

  current_name="$(git config --global --get user.name 2>/dev/null || true)"
  current_email="$(git config --global --get user.email 2>/dev/null || true)"

  prompt_read git_name "git user.name [${current_name:-empty to skip}]: " "$current_name"
  if [[ -n "$git_name" ]]; then
    git config --global user.name "$git_name"
  fi

  prompt_read git_email "git user.email [${current_email:-empty to skip}]: " "$current_email"
  if [[ -n "$git_email" ]]; then
    git config --global user.email "$git_email"
  fi

  git config --global init.defaultBranch main

  if ask_step_yn "GitHub CLI" "Install GitHub CLI 'gh' and authenticate?" "Y"; then
    if ! cmd_exists gh; then
      install_github_cli
    fi

    if gh_authenticated; then
      log "GitHub CLI already authenticated for github.com; skipping gh auth login."
      gh auth setup-git || true
    elif [[ -n "${GH_TOKEN:-}" || -n "${GITHUB_TOKEN:-}" ]]; then
      log "GH_TOKEN/GITHUB_TOKEN is set; gh can use the environment token without storing credentials."
      if ask_yn "Run 'gh auth login' anyway to store credentials on disk?" "N"; then
        if ask_yn "Use interactive/browser GitHub login? Recommended." "Y"; then
          run_with_tty gh auth login --git-protocol https
        else
          prompt_secret gh_token "GitHub PAT (input hidden, empty to skip): "
          if [[ -n "$gh_token" ]]; then
            printf '%s\n' "$gh_token" | gh auth login --with-token
            unset gh_token
          else
            warn "Empty token; skipped gh auth login."
          fi
        fi
        gh auth setup-git || true
      fi
    else
      if ask_yn "Use interactive/browser GitHub login? Recommended." "Y"; then
        run_with_tty gh auth login --git-protocol https
      else
        prompt_secret gh_token "GitHub PAT (input hidden, empty to skip): "
        if [[ -n "$gh_token" ]]; then
          printf '%s\n' "$gh_token" | gh auth login --with-token
          unset gh_token
        else
          warn "Empty token; skipped gh auth login."
        fi
      fi
      gh auth setup-git || true
    fi
  fi

  if [[ "$(git config --global --get credential.helper 2>/dev/null || true)" == "store" ]]; then
    log "git credential.helper is already set to store."
  elif ask_yn "Set 'git credential.helper store'? This stores credentials in plaintext." "N"; then
    git config --global credential.helper store
  fi
}


load_nvm_for_current_shell() {
  export NVM_DIR="$TARGET_HOME/.nvm"
  # shellcheck disable=SC1091
  [[ -s "$NVM_DIR/nvm.sh" ]] && . "$NVM_DIR/nvm.sh"
}

npm_global_prefix_writable() {
  cmd_exists npm || return 1
  local prefix="" parent=""
  prefix="$(npm config get prefix 2>/dev/null || true)"
  [[ -n "$prefix" ]] || return 1
  if [[ -d "$prefix" && -w "$prefix" ]]; then
    return 0
  fi
  parent="$(dirname "$prefix")"
  [[ ! -e "$prefix" && -d "$parent" && -w "$parent" ]]
}

node_major_version() {
  cmd_exists node || return 1
  node -p 'Number(process.versions.node.split(".")[0])' 2>/dev/null | head -n1
}

node_major_at_least() {
  local min="$1" major=""
  major="$(node_major_version 2>/dev/null || true)"
  [[ "$major" =~ ^[0-9]+$ && "$major" -ge "$min" ]]
}

npm_ready_for_global_tools() {
  load_nvm_for_current_shell
  cmd_exists node || return 1
  cmd_exists npm || return 1
  node_major_at_least 18 || return 1
  npm_global_prefix_writable || return 1
}

npm_global_package_outdated() {
  local package="$1"
  npm_ready_for_global_tools || return 1
  npm outdated -g --depth=0 "$package" 2>/dev/null | grep -Fq "$package"
}

explain_npm_dependency_missing() {
  local consumer="$1"
  load_nvm_for_current_shell
  if ! cmd_exists node || ! cmd_exists npm; then
    warn "$consumer depends on Node.js/npm, but npm is not available in the current shell."
  elif ! node_major_at_least 18; then
    warn "$consumer depends on a modern Node.js runtime; detected Node.js $(node --version 2>/dev/null || echo unknown). Install Node.js 18+ via nvm."
  elif ! npm_global_prefix_writable; then
    warn "$consumer depends on npm global install, but npm's global prefix is not writable by ${TARGET_USER}. Avoiding sudo npm install -g."
  else
    warn "$consumer npm dependency check failed for an unknown reason."
  fi
}

ensure_npm_for_global_tools() {
  local reason="${1:-user-local global npm tools}"
  load_nvm_for_current_shell
  if npm_ready_for_global_tools; then
    return 0
  fi

  explain_npm_dependency_missing "$reason"

  if ask_step_yn "Node.js via nvm" "Install/repair Node.js via nvm? This is required for ${reason}." "Y"; then
    install_node_stack
    load_nvm_for_current_shell
  fi

  if npm_ready_for_global_tools; then
    return 0
  fi

  warn "npm/Node.js is still unavailable, too old, or global prefix is not writable; skipping ${reason}."
  return 1
}

print_codex_recovery_commands() {
  cat >&4 <<'EOF_CODEX_RECOVERY'
Codex login can be completed later from any TTY/SSH session:
  codex login --device-auth                         # best for remote/headless hosts
  codex login                                       # browser callback on a local desktop/session
  codex login status                               # verify saved credentials
  codex logout                                     # reset saved credentials if login gets stuck

Non-interactive alternatives:
  printenv CODEX_ACCESS_TOKEN | codex login --with-access-token
  printenv OPENAI_API_KEY | codex login --with-api-key
EOF_CODEX_RECOVERY
}

codex_later_note() {
  print_codex_recovery_commands
  add_note "Codex CLI is installed but not logged in. Later, run in a TTY/SSH session: codex login --device-auth. If login gets stuck, reset with: codex logout"
}

run_codex_login_once() {
  if [[ -n "${CODEX_ACCESS_TOKEN:-}" ]]; then
    if ask_yn "CODEX_ACCESS_TOKEN is set. Use it for Codex login?" "Y"; then
      if ! printenv CODEX_ACCESS_TOKEN | codex login --with-access-token; then
        warn "Codex access-token login failed or was cancelled."
        return 1
      fi
      codex_authenticated
      return $?
    fi
  fi

  if [[ -n "${OPENAI_API_KEY:-}" ]]; then
    if ask_yn "OPENAI_API_KEY is set. Use API-key login for Codex? ChatGPT-credit features may be unavailable." "N"; then
      if ! printenv OPENAI_API_KEY | codex login --with-api-key; then
        warn "Codex API-key login failed or was cancelled."
        return 1
      fi
      codex_authenticated
      return $?
    fi
  fi

  if running_over_ssh; then
    warn "SSH/headless session detected; using Codex device-code login. Open the shown URL on your local machine and enter the displayed code."
    if ! run_with_tty codex login --device-auth; then
      warn "Codex device-code login command exited unsuccessfully."
      return 1
    fi
  else
    if ask_yn "Use device-code login instead of browser callback? Useful for remote/headless hosts." "N"; then
      if ! run_with_tty codex login --device-auth; then
        warn "Codex device-code login command exited unsuccessfully."
        return 1
      fi
    else
      if ! run_with_tty codex login; then
        warn "Codex browser login command exited unsuccessfully."
        return 1
      fi
    fi
  fi
  codex_authenticated
}

login_codex_cli() {
  local attempt=1
  while [[ "$attempt" -le 2 ]]; do
    if run_codex_login_once; then
      log "Codex CLI login detected."
      return 0
    fi
    warn "Codex CLI login did not complete successfully."
    if [[ "$attempt" -lt 2 ]] && ask_yn "Retry Codex login now? You can skip and run 'codex login --device-auth' later." "N"; then
      attempt=$((attempt + 1))
      continue
    fi
    warn "Leaving Codex CLI installed but not logged in. Later run: codex login --device-auth"
    codex_later_note
    return 0
  done
}

install_codex_cli() {
  section "OpenAI Codex CLI"

  if codex_installed; then
    log "Codex CLI already installed: $(try_timeout 5 codex --version 2>/dev/null | head -n1 || true)."
    if npm_global_package_outdated "@openai/codex"; then
      if ask_yn "A newer Codex CLI appears available. Upgrade with npm now?" "N"; then
        npm install -g @openai/codex@latest || warn "Codex CLI npm upgrade failed."
      fi
    fi
  else
    if ! npm_ready_for_global_tools; then
      explain_npm_dependency_missing "OpenAI Codex CLI installation"
      warn "Skipping Codex install. The script will not ask for Codex installation until npm/Node.js is ready. Install Node.js via nvm first, then rerun the AI CLI step or run: npm i -g @openai/codex"
      add_note "Codex CLI was skipped because npm/Node.js was not ready. Install Node.js via nvm, then run: npm i -g @openai/codex && codex login --device-auth"
      return 0
    fi
    if ! npm install -g @openai/codex@latest; then
      warn "Codex npm install failed. Check proxy/network/npm config, then retry later: npm install -g @openai/codex@latest"
      add_note "Codex CLI npm install failed. Check proxy/network/npm config, then run: npm install -g @openai/codex@latest && codex login --device-auth"
      return 0
    fi
  fi

  if ! codex_installed; then
    warn "codex command not found after install; open a new shell or check npm global bin path."
    add_note "Codex CLI install was attempted but 'codex' was not found. Check npm global bin path, then run: codex login --device-auth"
    return 0
  fi

  if codex_authenticated; then
    log "Codex CLI is already authenticated; skipping login."
    return 0
  fi

  if ask_yn "Log in to Codex CLI now?" "Y"; then
    login_codex_cli
  else
    warn "Codex installed but not logged in. Later run: codex login --device-auth"
    codex_later_note
  fi
}

install_claude_code_apt() {
  apt_install_required curl gnupg ca-certificates apt-transport-https
  sudo install -d -m 0755 /etc/apt/keyrings /etc/apt/sources.list.d
  if ! sudo_with_proxy curl -fsSL https://downloads.claude.ai/keys/claude-code.asc -o /etc/apt/keyrings/claude-code.asc; then
    warn "Could not download Claude Code apt signing key. Check network/proxy and retry later."
    add_note "Claude Code apt setup failed while downloading the signing key. Check network/proxy, then rerun the AI CLI step."
    return 1
  fi
  sudo chmod 0644 /etc/apt/keyrings/claude-code.asc

  local fpr=""
  fpr="$(gpg --show-keys --with-colons /etc/apt/keyrings/claude-code.asc 2>/dev/null | awk -F: '/^fpr:/ {print $10; exit}')"
  if [[ "$fpr" != "31DDDE24DDFAB679F42D7BD2BAA929FF1A7ECACE" ]]; then
    die "Claude Code apt signing key fingerprint mismatch: ${fpr:-unknown}"
  fi

  echo "deb [signed-by=/etc/apt/keyrings/claude-code.asc] https://downloads.claude.ai/claude-code/apt/stable stable main" | \
    sudo tee /etc/apt/sources.list.d/claude-code.list >/dev/null
  if ! apt_update_force; then
    warn "apt update failed after adding Claude Code repository. Check network/proxy and retry later."
    add_note "Claude Code apt setup failed during apt update. Check network/proxy, then rerun the AI CLI step."
    return 1
  fi
  apt_install claude-code
  if ! claude_code_installed; then
    warn "Claude Code apt install did not complete. Check apt output, network/proxy, and repository availability."
    add_note "Claude Code apt install did not complete. Check apt output and rerun this script, or try the installer from the official Claude Code docs."
    return 1
  fi
}

install_claude_code_npm() {
  if ! npm_ready_for_global_tools; then
    explain_npm_dependency_missing "Claude Code npm fallback"
    warn "Skipping Claude Code npm fallback. Use the recommended apt repository, or install Node.js via nvm first and rerun."
    add_note "Claude Code npm fallback was skipped because npm/Node.js was not ready. Recommended fix: rerun and choose the Anthropic apt repository, or install Node.js via nvm before using npm fallback."
    return 0
  fi
  if ! npm install -g @anthropic-ai/claude-code@latest; then
    warn "Claude Code npm fallback failed. Check proxy/network/npm config, then retry later."
    add_note "Claude Code npm fallback failed. Check proxy/network/npm config, then rerun this script or use the Anthropic apt repository path."
    return 1
  fi
}

claude_auth_login_command_available() {
  cmd_exists claude || return 1
  try_timeout 5 claude auth --help 2>&1 | grep -qE 'login|status|logout'
}

print_claude_recovery_commands() {
  cat >&4 <<'EOF_CLAUDE_RECOVERY'
Claude Code login can be completed later from any TTY/SSH session:
  claude auth login                                 # recommended explicit login command
  claude                                            # then follow /login or first-use prompt
  claude doctor                                     # run diagnostics if auth keeps failing

For SSH/container/WSL logins, open the printed URL on your local machine. If the browser shows a code, paste it back into the remote terminal when prompted. Inside Claude Code, /logout then /login can reset a stuck account login.
EOF_CLAUDE_RECOVERY
}

claude_later_note() {
  print_claude_recovery_commands
  add_note "Claude Code is installed but not logged in. Later, run: claude auth login. In SSH/container/WSL, paste the browser code back into the terminal if prompted."
}

run_claude_login_once() {
  if claude_auth_login_command_available; then
    run_with_tty claude auth login || return 1
  else
    warn "This Claude Code version does not expose 'claude auth login'; launching 'claude' so you can run /login or follow the first-use prompt."
    run_with_tty claude || return 1
  fi
  claude_code_authenticated
}

login_claude_code() {
  if ! cmd_exists claude; then
    warn "claude command not found; cannot log in."
    return 0
  fi

  if claude_code_authenticated; then
    log "Claude Code already appears authenticated or Claude auth environment variable is set; skipping login."
    return 0
  fi

  if [[ -n "${ANTHROPIC_API_KEY:-}" || -n "${ANTHROPIC_AUTH_TOKEN:-}" || -n "${CLAUDE_CODE_OAUTH_TOKEN:-}" ]]; then
    log "A Claude auth environment variable is set in this shell; Claude Code may use it without a browser login."
    if ! ask_yn "Run Claude Code account login anyway and store credentials on disk?" "N"; then
      return 0
    fi
  fi

  if running_over_ssh; then
    warn "SSH/headless session detected. Claude Code may print a login URL; if the browser cannot call back to this host, paste the displayed code back into this terminal when prompted."
  fi

  local attempt=1
  while [[ "$attempt" -le 2 ]]; do
    if run_claude_login_once; then
      log "Claude Code login detected."
      return 0
    fi
    warn "Claude Code login did not complete successfully."
    if [[ "$attempt" -lt 2 ]] && ask_yn "Retry Claude Code login now? You can skip and run 'claude auth login' later." "N"; then
      attempt=$((attempt + 1))
      continue
    fi
    warn "Leaving Claude Code installed but not logged in. Later run: claude auth login  # or: claude"
    claude_later_note
    return 0
  done
}

install_claude_code() {
  section "Claude Code"

  if claude_code_installed; then
    log "Claude Code already installed: $(try_timeout 5 claude --version 2>/dev/null | head -n1 || true)."
    if pkg_installed claude-code; then
      maybe_prompt_apt_upgrade "Claude Code" claude-code
    elif npm_global_package_outdated "@anthropic-ai/claude-code"; then
      if ask_yn "A newer Claude Code npm package appears available. Upgrade with npm now?" "N"; then
        npm install -g @anthropic-ai/claude-code@latest || warn "Claude Code npm upgrade failed."
      fi
    fi
  else
    if ask_yn "Install Claude Code via Anthropic apt repository? Recommended on Ubuntu; does not require Node.js/npm." "Y"; then
      install_claude_code_apt || true
    else
      warn "Using npm fallback. Anthropic recommends not using sudo npm install -g."
      install_claude_code_npm || true
    fi
  fi

  if ! claude_code_installed; then
    warn "Claude Code was not detected after install."
    add_note "Claude Code install was attempted but 'claude' was not found. Check apt/npm install output, then run: claude auth login"
    return 0
  fi

  if claude_code_authenticated; then
    log "Claude Code authentication or Claude auth environment variable detected; skipping login."
  elif ask_yn "Log in to Claude Code now?" "Y"; then
    login_claude_code
  else
    warn "Claude Code installed but not logged in. Run later over SSH/TTY: claude auth login  # or: claude"
    claude_later_note
  fi
}

install_ai_coding_clis() {
  section "AI coding CLIs"
  log "Dependency note: Codex CLI is npm-based and requires Node.js/npm 18+ with a user-writable global prefix. Claude Code uses Anthropic's apt repository by default; npm is only needed for its fallback installer."

  if codex_installed && codex_authenticated; then
    section "OpenAI Codex CLI"
    log "Codex CLI is already installed and authenticated; skipping Codex setup."
    if npm_global_package_outdated "@openai/codex"; then
      if ask_yn "A newer Codex CLI appears available. Upgrade with npm now?" "N"; then
        npm install -g @openai/codex@latest || warn "Codex CLI npm upgrade failed."
      fi
    fi
  elif codex_installed; then
    if ask_step_yn "OpenAI Codex CLI" "OpenAI Codex CLI is installed but no saved login was detected. Check/login Codex now?" "Y"; then
      install_codex_cli
    fi
  elif npm_ready_for_global_tools; then
    if ask_step_yn "OpenAI Codex CLI" "Install OpenAI Codex CLI? Requires npm/Node.js; current npm looks ready." "Y"; then
      install_codex_cli
    fi
  else
    explain_npm_dependency_missing "OpenAI Codex CLI installation"
    warn "Skipping the Codex install prompt because npm/Node.js is not ready. Install Node.js via nvm first if you want Codex CLI."
    add_note "Codex CLI was not prompted/installed because npm/Node.js was not ready. Install Node.js via nvm, then rerun this script or run: npm i -g @openai/codex && codex login --device-auth"
  fi

  if claude_code_installed && claude_code_authenticated; then
    section "Claude Code"
    log "Claude Code is already installed and authenticated; skipping Claude Code setup."
    if pkg_installed claude-code; then
      maybe_prompt_apt_upgrade "Claude Code" claude-code
    elif npm_global_package_outdated "@anthropic-ai/claude-code"; then
      if ask_yn "A newer Claude Code npm package appears available. Upgrade with npm now?" "N"; then
        npm install -g @anthropic-ai/claude-code@latest || warn "Claude Code npm upgrade failed."
      fi
    fi
  elif claude_code_installed; then
    if ask_step_yn "Claude Code" "Claude Code is installed but no saved login was detected. Check/login Claude Code now?" "Y"; then
      install_claude_code
    fi
  elif ask_step_yn "Claude Code" "Install Claude Code? Uses Anthropic apt repository by default; npm is only needed if you choose the npm fallback." "Y"; then
    install_claude_code
  fi
}

install_google_cloud_cli() {
  section "Google Cloud CLI"

  if cmd_exists gcloud || pkg_installed google-cloud-cli; then
    log "Google Cloud CLI already installed; skipping repository setup/install."
    maybe_prompt_apt_upgrade "Google Cloud CLI" google-cloud-cli
  else
    apt_install_required curl gnupg ca-certificates apt-transport-https
    sudo mkdir -p /usr/share/keyrings /etc/apt/sources.list.d
    local gcloud_key_tmp
    gcloud_key_tmp="$(mktemp)"
    register_tmp_file "$gcloud_key_tmp"
    if ! curl_with_proxy -fsSL https://packages.cloud.google.com/apt/doc/apt-key.gpg -o "$gcloud_key_tmp"; then
      warn "Could not download Google Cloud CLI apt signing key. Check network/proxy and retry later."
      add_note "Google Cloud CLI apt setup failed while downloading the signing key. Retry later: bash ubuntu_dev_bootstrap.sh --step gcloud"
      return 0
    fi
    if ! sudo gpg --dearmor --yes -o /usr/share/keyrings/cloud.google.gpg "$gcloud_key_tmp"; then
      warn "Could not install Google Cloud CLI apt signing key."
      add_note "Google Cloud CLI apt setup failed while installing the signing key. Retry later: bash ubuntu_dev_bootstrap.sh --step gcloud"
      return 0
    fi
    sudo chmod 0644 /usr/share/keyrings/cloud.google.gpg
    rm -f "$gcloud_key_tmp"
    echo "deb [signed-by=/usr/share/keyrings/cloud.google.gpg] https://packages.cloud.google.com/apt cloud-sdk main" | \
      sudo tee /etc/apt/sources.list.d/google-cloud-sdk.list >/dev/null
    apt_update_force
    apt_install_required google-cloud-cli
  fi

  if cmd_exists gcloud; then
    if gcloud_authenticated; then
      log "gcloud already has an active authenticated account."
    elif ask_yn "Run 'gcloud init --console-only' now?" "Y"; then
      if ! run_with_tty gcloud init --console-only; then
        warn "gcloud init did not complete. You can run later: gcloud init --console-only"
        add_note "Google Cloud CLI is installed but not initialized. Later run: gcloud init --console-only"
      fi
    else
      warn "Google Cloud CLI installed but not initialized. You can run later: gcloud init"
    fi
  fi
}

disable_grub_splash() {
  section "disable GRUB quiet/splash"
  if [[ ! -f /etc/default/grub ]]; then
    warn "/etc/default/grub not found; skipping."
    return
  fi

  if ! grep -Eq '^GRUB_CMDLINE_LINUX_DEFAULT=.*(^|[[:space:]"=])(quiet|splash)([[:space:]"]|$)' /etc/default/grub; then
    log "GRUB_CMDLINE_LINUX_DEFAULT already has no quiet/splash; skipping edit."
    return
  fi

  local bak
  local tmp
  bak="/etc/default/grub.bak.$(date +%Y%m%d-%H%M%S)"
  tmp="$(mktemp)"
  register_tmp_file "$tmp"
  sudo cp -a /etc/default/grub "$bak"
  awk '
    /^GRUB_CMDLINE_LINUX_DEFAULT=/ {
      prefix = "GRUB_CMDLINE_LINUX_DEFAULT="
      value = substr($0, length(prefix) + 1)
      quote = ""
      if (value ~ /^"/) {
        quote = "\""
        sub(/^"/, "", value)
        sub(/"$/, "", value)
      }

      out = ""
      n = split(value, parts, /[[:space:]]+/)
      for (i = 1; i <= n; i++) {
        if (parts[i] == "" || parts[i] == "quiet" || parts[i] == "splash") {
          continue
        }
        out = out (out == "" ? "" : " ") parts[i]
      }
      print prefix quote out quote
      next
    }
    { print }
  ' /etc/default/grub > "$tmp"
  sudo install -m 0644 "$tmp" /etc/default/grub
  rm -f "$tmp"

  if command -v update-grub >/dev/null 2>&1; then
    sudo update-grub
  else
    warn "update-grub not found; edit applied but bootloader was not regenerated."
  fi
  log "Backed up original GRUB config to $bak."
}

run_single_step() {
  local step="${1:-}"

  section "single-step mode: ${step}"
  case "$step" in
    preflight) preflight_checks ;;
    status) run_status ;;
    proxy) configure_terminal_proxy ;;
    apt-mirror) configure_ubuntu_apt_mirror ;;
    rename-home-dirs) rename_non_english_xdg_home_dirs ;;
    foundation) install_foundation ;;
    ubuntu-repos) maybe_enable_ubuntu_repos ;;
    nopasswd-root) configure_nopasswd_root ;;
    hostname) configure_hostname_before_tailscale ;;
    tailscale) install_tailscale ;;
    oh-my-zsh) install_omz_and_shell ;;
    shell-configs) write_nano_conf; write_tmux_conf; append_shell_basics ;;
    common-cli) install_common_cli ;;
    quality-cli) install_quality_of_life_cli ;;
    tldr) install_tldr_client ;;
    texlive) install_texlive_stack ;;
    document-media) install_document_media_tools ;;
    server-security) install_server_security_tools ;;
    compiler-debug) install_compiler_debug ;;
    autotools-packaging) install_build_packaging_tools ;;
    kernel-fs) install_kernel_fs_tools ;;
    admin-recovery) install_admin_recovery_tools ;;
    vm-guest-tools) install_vm_guest_tools ;;
    python) install_python_stack ;;
    database) install_database_clients ;;
    node) install_node_stack ;;
    languages) install_language_runtimes ;;
    ai-clis) install_ai_coding_clis ;;
    codex) install_codex_cli ;;
    claude-code) install_claude_code ;;
    docker) install_docker_stack ;;
    docker-login) docker_login_prompt ;;
    nvidia-driver) install_nvidia_driver_step ;;
    nvidia-container) install_nvidia_container_step ;;
    virtualization) install_virtualization_stack ;;
    hardware) install_hardware_tools ;;
    desktop) install_desktop_stack ;;
    grd) gnome_remote_desktop_flow ;;
    chrome) install_chrome ;;
    vscode) install_vscode ;;
    vscode-tunnel) install_vscode_tunnel_service ;;
    gcloud) install_google_cloud_cli ;;
    github) setup_git_and_github ;;
    grub) disable_grub_splash ;;
    *)
      warn "Unknown step: $step"
      cat >&4 <<'EOF_STEPS'
Run with --list-steps to see valid step names. Common examples:
  --step tldr
  --step texlive
  --step node
  --step codex
  --step claude-code
  --step nvidia-driver
  --step nvidia-container
  --step vscode-tunnel
EOF_STEPS
      return 2
      ;;
  esac
}

main() {
  log "Ubuntu developer bootstrap"
  log "Ubuntu release: $(ubuntu_pretty_name)"
  log "Target user: ${TARGET_USER}"
  log "Home: ${TARGET_HOME}"

  if [[ "$STATUS_MODE" -eq 1 ]]; then
    log "Status mode requested."
    run_status
    finish_success
    return
  fi

  ensure_sudo
  start_sudo_keepalive

  if [[ -n "$RUN_STEP" ]]; then
    log "Single-step mode requested: $RUN_STEP"
    run_single_step "$RUN_STEP"
    finish_success
    return
  fi

  preflight_checks
  configure_terminal_proxy
  configure_ubuntu_apt_mirror

  section "NOPASSWD root via sudo for ${TARGET_USER}"
  if sudoers_has_nopasswd; then
    log "${TARGET_USER} already appears to have NOPASSWD sudo; skipping nopasswd-root step."
  elif ask_yn "Enable NOPASSWD root via sudo for ${TARGET_USER}? Security-sensitive; makes the rest of the bootstrap smoother." "Y"; then
    SECTION_PREFACE_LABEL="NOPASSWD root via sudo for ${TARGET_USER}"
    configure_nopasswd_root
  fi

  section "disable GRUB quiet/splash"
  if [[ ! -f /etc/default/grub ]]; then
    warn "/etc/default/grub not found; skipping GRUB quiet/splash step."
  elif ! grep -Eq '^GRUB_CMDLINE_LINUX_DEFAULT=.*(^|[[:space:]"=])(quiet|splash)([[:space:]"]|$)' /etc/default/grub; then
    log "GRUB_CMDLINE_LINUX_DEFAULT already has no quiet/splash; skipping GRUB step."
  elif ask_yn "Remove 'quiet splash' from GRUB and run update-grub?" "Y"; then
    SECTION_PREFACE_LABEL="disable GRUB quiet/splash"
    disable_grub_splash
  fi

  local foundation_packages=()
  mapfile -t foundation_packages < <(foundation_apt_packages)
  run_required_apt_step_if_needed "foundation packages" install_foundation \
    "${foundation_packages[@]}"

  maybe_enable_ubuntu_repos

  report_status_overview
  rename_non_english_xdg_home_dirs

  configure_hostname_before_tailscale

  if tailscale_installed && tailscale_logged_in; then
    section "Tailscale"
    log "Tailscale is already installed and authenticated/running; skipping Tailscale step."
    maybe_prompt_apt_upgrade "Tailscale" tailscale
  elif tailscale_installed; then
    if ask_step_yn "Tailscale" "Tailscale already detected but may need service/auth checks. Run Tailscale step?" "Y"; then
      install_tailscale
    fi
  elif ask_step_yn "Tailscale" "Install Tailscale? Early remote-access layer; hostname is confirmed first." "Y"; then
    install_tailscale
  fi

  local common_cli_packages=()
  mapfile -t common_cli_packages < <(common_cli_apt_packages)
  run_apt_step_if_needed "common CLI/dev utilities" "Install common CLI/dev utilities? Provides git, build-essential, tmux/fzf, search, archive, and network tools." "Y" install_common_cli \
    "${common_cli_packages[@]}"

  local compiler_debug_packages=()
  mapfile -t compiler_debug_packages < <(compiler_debug_apt_packages)
  run_apt_step_if_needed "compiler/debug/LSP toolchain" "Install compiler/debug/LSP toolchain? Core dependency for native builds, debugging, and many editor integrations." "Y" install_compiler_debug \
    "${compiler_debug_packages[@]}"

  if python_pipx_tools_ready && apt_step_no_install_needed "Python stack" \
      python3 python3-full python3-pip python3-venv python3-dev \
      python3-setuptools python3-wheel python-is-python3 pipx; then
    log "Python stack and pipx tools are already ready; skipping Python step."
  elif ask_step_yn "Python stack" "Install Python dev stack and pipx tools? Required before pipx-based tools such as TLDR and other Python CLI tools." "Y"; then
    install_python_stack
  fi

  if node_stack_ready; then
    section "Node.js via nvm"
    log "Node.js/npm via nvm plus pnpm/yarn already appear ready; skipping Node.js step."
  elif ask_step_yn "Node.js via nvm" "Install Node.js via nvm plus pnpm/yarn? Required later for npm-based tools such as Codex CLI and Claude Code npm fallback." "Y"; then
    install_node_stack
  fi

  if omz_shell_ready; then
    section "Oh My Zsh + zsh plugins"
    log "Oh My Zsh, expected plugins, and managed shell/editor files already appear ready; skipping shell setup."
  elif omz_installed; then
    if ask_step_yn "Oh My Zsh + zsh plugins" "Oh My Zsh already detected but plugins/configs may need refresh. Refresh now?" "Y"; then
      install_omz_and_shell
    fi
  elif ask_step_yn "Oh My Zsh + zsh plugins" "Install Oh My Zsh, zsh plugins, and managed nano/tmux/zsh configs? Runs after core runtimes so shell config can reference them." "Y"; then
    install_omz_and_shell
  else
    if ask_step_yn "shell/editor convenience configs" "Write managed nano/tmux/bash convenience configs only?" "Y"; then
      write_nano_conf
      write_tmux_conf
      append_shell_basics
    fi
  fi

  local quality_cli_packages=()
  mapfile -t quality_cli_packages < <(quality_cli_apt_packages)
  if quality_cli_extras_ready && apt_step_no_install_needed "quality-of-life CLI extras" \
      "${quality_cli_packages[@]}"; then
    log "Quality-of-life CLI extras and TLDR already appear ready; skipping quality-cli step."
  elif ask_step_yn "quality-of-life CLI extras" "Install quality-of-life CLI extras? Includes TLDR via pipx if the Python/pipx stack is ready." "N"; then
    install_quality_of_life_cli
  fi

  if cmd_exists code; then
    section "Visual Studio Code"
    log "VS Code is already installed; skipping VS Code install step."
    maybe_prompt_apt_upgrade "Visual Studio Code" code
    if vscode_tunnel_service_detected; then
      section "VS Code tunnel service"
      log "VS Code tunnel service already appears installed; skipping tunnel service step."
    elif ask_step_yn "VS Code tunnel service" "Install VS Code tunnel service for this user? Depends on the 'code' command." "Y"; then
      install_vscode_tunnel_service
    fi
  elif ask_step_yn "Visual Studio Code" "Install Visual Studio Code from Microsoft apt repository? Required for the optional VS Code tunnel service." "Y"; then
    install_vscode
    if cmd_exists code; then
      if ask_step_yn "VS Code tunnel service" "Install VS Code tunnel service for this user? Depends on the 'code' command." "Y"; then
        install_vscode_tunnel_service
      fi
    else
      warn "Skipping VS Code tunnel service prompt because the 'code' command is not available after the VS Code install step."
      add_note "VS Code tunnel service was skipped because 'code' was not available. Install/fix VS Code, then run: code tunnel service install"
    fi
  fi

  if github_setup_ready; then
    section "Git/GitHub setup"
    log "Git identity and GitHub CLI authentication already appear ready; skipping Git/GitHub setup."
    maybe_prompt_apt_upgrade "GitHub CLI" gh
  elif ask_step_yn "Git/GitHub setup" "Initialize Git/GitHub auth? Installs GitHub CLI 'gh' if needed." "Y"; then
    setup_git_and_github
  fi

  if ai_coding_clis_ready; then
    section "AI coding CLIs"
    log "Codex CLI and Claude Code already appear installed and authenticated; skipping AI CLI setup."
    if npm_ready_for_global_tools; then
      if npm_global_package_outdated "@openai/codex"; then
        warn "Codex CLI has a newer npm package candidate."
      fi
      if npm_global_package_outdated "@anthropic-ai/claude-code"; then
        warn "Claude Code has a newer npm package candidate."
      fi
    fi
    if pkg_installed claude-code; then
      maybe_prompt_apt_upgrade "Claude Code" claude-code
    fi
  elif ai_coding_clis_installed; then
    section "AI coding CLIs"
    log "Codex CLI and Claude Code are installed; checking login/upgrade state without prompting for installation."
    SECTION_PREFACE_LABEL="AI coding CLIs"
    install_ai_coding_clis
  elif ask_step_yn "AI coding CLIs" "Set up missing AI coding CLIs (Codex CLI and Claude Code)? Codex depends on npm; Node.js is prompted before this step." "Y"; then
    install_ai_coding_clis
  fi

  if cmd_exists gcloud && gcloud_authenticated; then
    section "Google Cloud CLI"
    log "Google Cloud CLI is installed and has an active account; skipping gcloud step."
    maybe_prompt_apt_upgrade "Google Cloud CLI" google-cloud-cli
  elif ask_step_yn "Google Cloud CLI" "Install Google Cloud CLI?" "N"; then
    install_google_cloud_cli
  fi

  if cmd_exists rustup && cmd_exists go && cmd_exists javac; then
    section "optional language runtimes"
    log "Rust, Go, and Java toolchains already appear installed; skipping language runtimes step."
    maybe_prompt_apt_upgrade "Go" golang-go
    maybe_prompt_apt_upgrade "Java toolchain" openjdk-21-jdk openjdk-17-jdk default-jdk maven gradle
  elif ask_step_yn "optional language runtimes" "Install optional Rust/Go/Java language runtimes?" "N"; then
    install_language_runtimes
  fi

  run_apt_step_if_needed "database clients" "Install database clients?" "N" install_database_clients \
    sqlite3 libsqlite3-dev postgresql-client mysql-client redis-tools

  if docker_step_ready; then
    section "Docker"
    log "Docker, Docker Compose, and docker group membership already appear ready; skipping Docker install step."
    maybe_prompt_apt_upgrade "Docker" \
      docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin \
      docker.io docker-compose-v2 docker-compose containerd runc
    if docker_credentials_detected; then
      section "Docker Hub login"
      log "Docker credential config already exists; skipping Docker Hub login."
    elif ask_step_yn "Docker Hub login" "Docker is ready but Docker Hub credentials were not detected. Log in now?" "Y"; then
      docker_login_prompt
    fi
  elif ask_step_yn "Docker" "Install Docker + Compose?" "N"; then
    install_docker_stack
    if cmd_exists docker; then
      if ask_step_yn "Docker Hub login" "Log in to Docker Hub now? Depends on a working docker command; token/password requested via hidden prompt." "Y"; then
        docker_login_prompt
      fi
    else
      warn "Skipping Docker Hub login prompt because docker is not available after the install step."
      add_note "Docker Hub login was skipped because the docker command was not available. Fix Docker installation first, then run: docker login --username <name> --password-stdin"
    fi
  fi

  install_nvidia_driver_step
  install_nvidia_container_step

  run_apt_step_if_needed "QEMU/libvirt/remote filesystem tools" "Install QEMU/libvirt/virt-manager/remote filesystem tools? Host-side virtualization tools." "N" install_virtualization_stack \
    qemu-system-x86 qemu-utils virt-manager libvirt-daemon-system \
    libvirt-clients bridge-utils ovmf cloud-image-utils sshfs nfs-common \
    cifs-utils

  run_apt_step_if_needed "autotools/packaging build extras" "Install autotools/packaging build extras?" "N" install_build_packaging_tools \
    autoconf automake libtool gettext m4 patch patchutils \
    dpkg-dev debhelper devscripts fakeroot lintian equivs

  local kernel_fs_packages=()
  mapfile -t kernel_fs_packages < <(kernel_fs_apt_packages)
  run_apt_step_if_needed "kernel/filesystem/benchmark tools" "Install kernel/filesystem/benchmark extras? Depends on compiler/debug basics for many workflows." "N" install_kernel_fs_tools \
    "${kernel_fs_packages[@]}"

  run_apt_step_if_needed "disk/admin/recovery tools" "Install disk/admin/recovery tools?" "N" install_admin_recovery_tools \
    parted gdisk fdisk dosfstools ntfs-3g exfatprogs lvm2 mdadm \
    cryptsetup-bin efibootmgr dmidecode lshw ethtool psmisc cloud-image-utils

  run_apt_step_if_needed "VM guest tools" "Install VM guest tools? Only needed inside virtual machines." "N" install_vm_guest_tools \
    qemu-guest-agent open-vm-tools cloud-guest-utils

  run_hardware_step_if_needed

  run_apt_step_if_needed "server/security maintenance tools" "Install server/security maintenance tools?" "N" install_server_security_tools \
    ufw fail2ban unattended-upgrades needrestart apt-listchanges chrony \
    nftables iptables openvpn

  run_document_media_step_if_needed

  run_apt_step_if_needed "TeX Live / LaTeX toolchain" "Install TeX Live / LaTeX stack? Large download; useful for papers, PDFs, and technical documents." "N" install_texlive_stack \
    texlive-latex-recommended texlive-latex-extra texlive-fonts-recommended \
    texlive-xetex texlive-luatex texlive-lang-chinese texlive-bibtex-extra \
    texlive-extra-utils fonts-noto-cjk biber latexmk chktex

  run_apt_step_if_needed "desktop utilities/fonts" "Install desktop utilities and fonts?" "N" install_desktop_stack \
    gnome-tweaks gnome-shell-extensions gnome-remote-desktop dconf-editor \
    flameshot xclip xsel wl-clipboard xauth fonts-firacode fonts-noto-core \
    fonts-noto-cjk fonts-noto-color-emoji

  gnome_remote_desktop_flow

  if ! desktop_environment_present; then
    section "Google Chrome"
    if cmd_exists google-chrome || pkg_installed google-chrome-stable; then
      log "Google Chrome is installed, but no desktop environment was detected; skipping Chrome maintenance prompt."
    else
      log "No desktop environment detected; skipping Chrome install prompt."
    fi
  elif cmd_exists google-chrome || pkg_installed google-chrome-stable; then
    section "Google Chrome"
    log "Google Chrome is already installed; skipping Chrome install step."
    maybe_prompt_apt_upgrade "Google Chrome" google-chrome-stable
  elif ask_step_yn "Google Chrome" "Install Google Chrome?" "N"; then
    install_chrome
  fi

  section "done"
  cat <<'DONE'
Recommended checks:
  1. Open a new login shell so shell config and group membership changes take effect.
  2. Check core tools as needed: git --version; python3 --version; node -v; docker --version; code --version.
  3. For Docker in the current terminal, run: newgrp docker
  4. For GRD, connect to one of the printed IP addresses on TCP/3389 and make sure UFW/cloud firewalls allow TCP/3389.
  5. For NVIDIA GPUs, check: nvidia-smi; sudo docker run --rm --runtime=nvidia --gpus all ubuntu nvidia-smi
  6. For TeX Live, check: latexmk -v; xelatex --version; kpsewhich ctex.sty
  7. For AI CLIs, check: codex login status; claude --version; claude
DONE
  finish_success N
}

main "$@"
