#!/usr/bin/env bash
# Compatible with the Bash 3.2 shipped by macOS.
set -Eeuo pipefail

log() { printf '\n==> %s\n' "$*"; }
die() { printf 'Error: %s\n' "$*" >&2; exit 1; }
have() { command -v "$1" >/dev/null 2>&1; }

usage() {
  cat <<'EOF'
Usage: bash bootstrap.sh [options]
  --config-only               Only copy configs; no installs, chsh or Tailscale
  --skip-shell                Do not change the login shell
  --skip-nvim-plugins         Install Neovim without downloading its plugins
  --skip-tailscale            Do not prompt for or install Tailscale
  --tailscale-auth-key-file F Read the optional Tailscale auth key from file F
  --yes                      Skip optional prompts (sudo may still need a password)
  -h, --help                 Show this help

Optional environment:
  DOTFILES_REPO_URL       HTTPS repository to clone for a standalone invocation
  DOTFILES_REF            Branch/tag to clone (default: main)
  DOTFILES_DIR            Standalone checkout path (default: ~/.local/share/dotfiles)
  NVIM_VERSION            Release tag (default: v0.12.6, matching the source machine)
  TAILSCALE_AUTH_KEY      Auth key for unattended enrollment (never saved to configs)
  TAILSCALE_AUTH_KEY_FILE Alternative to passing the key through the environment
EOF
}

CONFIG_ONLY=0
SKIP_SHELL=0
SKIP_NVIM_PLUGINS=0
SKIP_TAILSCALE=0
ASSUME_YES=0
TAILSCALE_KEY_FILE=${TAILSCALE_AUTH_KEY_FILE:-}
while [[ $# -gt 0 ]]; do
  case "$1" in
    --config-only) CONFIG_ONLY=1 ;;
    --skip-shell) SKIP_SHELL=1 ;;
    --skip-nvim-plugins) SKIP_NVIM_PLUGINS=1 ;;
    --skip-tailscale) SKIP_TAILSCALE=1 ;;
    --yes) ASSUME_YES=1 ;;
    --tailscale-auth-key-file)
      [[ $# -ge 2 && -n $2 ]] || die "$1 requires a file path"
      TAILSCALE_KEY_FILE=$2
      shift
      ;;
    -h|--help) usage; exit 0 ;;
    *) die "Unknown option: $1 (see --help)" ;;
  esac
  shift
done

[[ -n ${HOME:-} && $HOME == /* && $HOME != / ]] || die 'HOME must be an absolute home directory'
if [[ -n ${SUDO_USER:-} && $SUDO_USER != root ]]; then
  die 'Run as your normal user, without sudo. The script uses sudo only where needed.'
fi

case "$(uname -s)" in
  Darwin) PLATFORM=macos ;;
  Linux)
    [[ -r /etc/os-release ]] || die 'Cannot detect this Linux distribution'
    # shellcheck disable=SC1091
    . /etc/os-release
    case "${ID:-}" in
      ubuntu|debian) PLATFORM=$ID ;;
      *) die 'Only Debian, Ubuntu and macOS are supported' ;;
    esac
    ;;
  *) die 'Only Debian, Ubuntu and macOS are supported' ;;
esac
case "$(uname -m)" in
  x86_64) ARCH=x86_64 ;;
  arm64|aarch64) ARCH=arm64 ;;
  *) die 'Only x86_64 and ARM64 are supported' ;;
esac

CONFIG_DIR=${XDG_CONFIG_HOME:-$HOME/.config}
ZSH_DOT_DIR=${ZDOTDIR:-$HOME}
[[ $CONFIG_DIR == /* && $ZSH_DOT_DIR == /* ]] || die 'XDG_CONFIG_HOME and ZDOTDIR must be absolute paths'
LOCAL_BIN="$HOME/.local/bin"
NVIM_VERSION=${NVIM_VERSION:-v0.12.6}
export BUN_INSTALL="${BUN_INSTALL:-$HOME/.bun}"
export PATH="$LOCAL_BIN:$BUN_INSTALL/bin:$PATH"
TEMP_DIR=$(mktemp -d "${TMPDIR:-/tmp}/dotfiles.XXXXXX")
trap 'rm -rf "$TEMP_DIR"' EXIT
trap 'printf "Bootstrap failed at line %s. Fix the error above and rerun.\n" "$LINENO" >&2' ERR
BACKUP_DIR=""

as_root() {
  if [[ $(id -u) == 0 ]]; then
    "$@"
  else
    have sudo || die 'sudo is required to install system packages'
    sudo "$@"
  fi
}

download() { curl --fail --location --silent --show-error --retry 3 "$1" -o "$2"; }

ensure_brew() {
  if ! have brew; then
    if [[ -x /opt/homebrew/bin/brew ]]; then
      eval "$(/opt/homebrew/bin/brew shellenv)"
    elif [[ -x /usr/local/bin/brew ]]; then
      eval "$(/usr/local/bin/brew shellenv)"
    else
      [[ $(id -u) != 0 ]] || die 'Homebrew must be installed as a normal macOS user'
      log 'Installing Homebrew'
      download https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh "$TEMP_DIR/homebrew.sh"
      NONINTERACTIVE=1 /bin/bash "$TEMP_DIR/homebrew.sh"
      if [[ -x /opt/homebrew/bin/brew ]]; then
        eval "$(/opt/homebrew/bin/brew shellenv)"
      elif [[ -x /usr/local/bin/brew ]]; then
        eval "$(/usr/local/bin/brew shellenv)"
      fi
    fi
  fi
  have brew || die 'Homebrew installation did not produce a brew executable'
}

install_packages() {
  log "Installing packages for $PLATFORM ($ARCH)"
  mkdir -p "$LOCAL_BIN"
  if [[ $PLATFORM == macos ]]; then
    ensure_brew
    brew install git zsh tmux ripgrep fd fzf lazygit node python btop
  else
    as_root env DEBIAN_FRONTEND=noninteractive apt-get update
    as_root env DEBIAN_FRONTEND=noninteractive apt-get install -y \
      ca-certificates curl git zsh tmux ripgrep fd-find fzf unzip btop \
      build-essential python3 python3-venv xz-utils
    if ! have fd && have fdfind; then
      ln -s "$(command -v fdfind)" "$LOCAL_BIN/fd"
    fi
    if ! have lazygit; then
      download https://api.github.com/repos/jesseduffield/lazygit/releases/latest "$TEMP_DIR/lazygit-release.json"
      local version
      version=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["tag_name"].lstrip("v"))' "$TEMP_DIR/lazygit-release.json")
      download "https://github.com/jesseduffield/lazygit/releases/download/v$version/lazygit_${version}_Linux_${ARCH}.tar.gz" "$TEMP_DIR/lazygit.tar.gz"
      tar -xzf "$TEMP_DIR/lazygit.tar.gz" -C "$TEMP_DIR" lazygit
      install -m 755 "$TEMP_DIR/lazygit" "$LOCAL_BIN/lazygit"
    fi
  fi
}

resolve_repo() {
  local script_dir="" checkout
  # BASH_SOURCE is empty for the documented `bash -c "$(curl ...)"` command.
  if [[ -n ${BASH_SOURCE[0]:-} ]]; then
    script_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
  fi
  if [[ -f "$script_dir/shell/zshrc" && -f "$script_dir/nvim/init.lua" ]]; then
    REPO_DIR=$script_dir
    return
  fi
  checkout=${DOTFILES_DIR:-$HOME/.local/share/dotfiles}
  if [[ -e $checkout ]]; then
    die "Checkout path already exists: $checkout. Run its bootstrap.sh, or choose another DOTFILES_DIR."
  fi
  have git || die 'Git is required; run without --config-only to install it'
  mkdir -p "$(dirname "$checkout")"
  git clone --depth 1 --branch "${DOTFILES_REF:-main}" \
    "${DOTFILES_REPO_URL:-https://github.com/dawksh/dotfiles.git}" "$checkout"
  REPO_DIR=$checkout
}

backup() {
  local target=$1 relative
  [[ -e $target || -L $target ]] || return 0
  if [[ -z $BACKUP_DIR ]]; then
    mkdir -p "$HOME/.local/state/dotfiles/backups"
    BACKUP_DIR=$(mktemp -d "$HOME/.local/state/dotfiles/backups/$(date +%Y%m%d-%H%M%S).XXXXXX")
    chmod 700 "$BACKUP_DIR"
    log "Saving previous configs in $BACKUP_DIR"
  fi
  relative=${target#"$HOME/"}
  if [[ $target != "$HOME/"* ]]; then relative="external/${target#/}"; fi
  mkdir -p "$BACKUP_DIR/$(dirname "$relative")"
  cp -pPR "$target" "$BACKUP_DIR/$relative"
}

copy_config() {
  local source=$1 target=$2
  if [[ ! -L $target ]] && diff -qr "$source" "$target" >/dev/null 2>&1; then
    return
  fi
  # Never replace the checkout when it already occupies the destination.
  if [[ -d $target ]]; then
    local resolved_target resolved_repo
    resolved_target=$(cd "$target" && pwd -P)
    resolved_repo=$(cd "$REPO_DIR" && pwd -P)
    if [[ $resolved_target/ == "$resolved_repo/"* || $resolved_repo/ == "$resolved_target/"* ]]; then
      die "Config destination overlaps the repository: $target"
    fi
  fi
  backup "$target"
  mkdir -p "$(dirname "$target")"
  # Move aside instead of following a symlink or merging stale config files.
  if [[ -e $target || -L $target ]]; then
    mv "$target" "$TEMP_DIR/replaced-$(basename "$target")"
  fi
  cp -pR "$source" "$target"
}

install_configs() {
  log 'Copying shell, Git, tmux, terminal and Neovim configs'
  copy_config "$REPO_DIR/shell/env.zsh" "$CONFIG_DIR/dotfiles/env.zsh"
  copy_config "$REPO_DIR/shell/aliases.zsh" "$CONFIG_DIR/dotfiles/aliases.zsh"
  copy_config "$REPO_DIR/shell/zprofile" "$ZSH_DOT_DIR/.zprofile"
  copy_config "$REPO_DIR/shell/zshrc" "$ZSH_DOT_DIR/.zshrc"
  copy_config "$REPO_DIR/tmux/tmux.conf" "$HOME/.tmux.conf"
  copy_config "$REPO_DIR/git/gitconfig" "$CONFIG_DIR/dotfiles/gitconfig"
  copy_config "$REPO_DIR/git/ignore" "$CONFIG_DIR/git/ignore"
  copy_config "$REPO_DIR/nvim" "$CONFIG_DIR/nvim"
  copy_config "$REPO_DIR/wezterm/wezterm.lua" "$HOME/.wezterm.lua"
  copy_config "$REPO_DIR/rex/worktree_host.lua" "$CONFIG_DIR/rex/worktree_host.lua"
  copy_config "$REPO_DIR/rex/worktrees.lua" "$CONFIG_DIR/rex/worktrees.lua"
  copy_config "$REPO_DIR/rex/init.lua" "$CONFIG_DIR/rex/init.lua"
  copy_config "$REPO_DIR/btop/btop.conf" "$CONFIG_DIR/btop/btop.conf"
  copy_config "$REPO_DIR/neofetch/config.conf" "$CONFIG_DIR/neofetch/config.conf"
  # st currently reads ~/.config even when XDG_CONFIG_HOME is customized.
  copy_config "$REPO_DIR/supertree/config" "$HOME/.config/supertree/config"
  copy_config "$REPO_DIR/supertree/supertree.conf" "$HOME/.config/supertree/supertree.conf"

  have git || die 'Git is needed to configure the global include'
  local include_path="$CONFIG_DIR/dotfiles/gitconfig"
  if ! git config --global --get-all include.path 2>/dev/null | grep -Fxq "$include_path"; then
    # Keep credential helpers and any other existing Git settings.
    if [[ -n ${GIT_CONFIG_GLOBAL:-} ]]; then
      backup "$GIT_CONFIG_GLOBAL"
    elif [[ ! -e "$HOME/.gitconfig" && -f "$CONFIG_DIR/git/config" ]]; then
      backup "$CONFIG_DIR/git/config"
    else
      backup "$HOME/.gitconfig"
    fi
    git config --global --add include.path "$include_path"
  fi
}

install_bun() {
  if have bun; then return; fi
  log 'Installing Bun'
  download https://bun.com/install "$TEMP_DIR/bun.sh"
  # The managed zshrc already handles PATH; prevent the upstream installer
  # from editing any existing bash/zsh startup files.
  SHELL=/bin/sh bash "$TEMP_DIR/bun.sh"
  "$BUN_INSTALL/bin/bun" --version
}

install_node() {
  # Debian and Ubuntu repositories can ship Node versions too old for Mason's LSPs.
  # Use the current official LTS binary when Node 22+ is not already available.
  if have node && node -e 'process.exit(Number(process.versions.node.split(".")[0]) >= 22 ? 0 : 1)'; then return; fi
  log 'Installing Node.js LTS for Neovim language servers'
  local version node_arch archive destination
  node_arch=$ARCH
  [[ $ARCH != x86_64 ]] || node_arch=x64
  download https://nodejs.org/dist/index.tab "$TEMP_DIR/node-index.tab"
  version=$(python3 -c 'import csv,sys; print(next(r["version"] for r in csv.DictReader(open(sys.argv[1]), delimiter="\t") if r["lts"] != "-"))' "$TEMP_DIR/node-index.tab")
  archive="node-$version-linux-$node_arch"
  download "https://nodejs.org/dist/$version/$archive.tar.xz" "$TEMP_DIR/$archive.tar.xz"
  download "https://nodejs.org/dist/$version/SHASUMS256.txt" "$TEMP_DIR/node-shasums.txt"
  (cd "$TEMP_DIR"; grep "  $archive.tar.xz\$" node-shasums.txt | sha256sum -c -)
  destination="$HOME/.local/share/node/$version"
  mkdir -p "$destination" "$LOCAL_BIN"
  tar -xJf "$TEMP_DIR/$archive.tar.xz" -C "$destination" --strip-components=1
  local executable
  for executable in node npm npx; do
    ln -sfn "$destination/bin/$executable" "$LOCAL_BIN/$executable"
  done
  hash -r
  node --version
}

install_neovim() {
  if have nvim && nvim --version | head -n 1 | grep -Fxq "NVIM $NVIM_VERSION"; then return; fi
  log "Installing Neovim $NVIM_VERSION"
  local os_name=linux archive destination
  [[ $PLATFORM != macos ]] || os_name=macos
  archive="nvim-${os_name}-${ARCH}"
  destination="$HOME/.local/share/neovim/$NVIM_VERSION"
  download "https://github.com/neovim/neovim/releases/download/$NVIM_VERSION/$archive.tar.gz" "$TEMP_DIR/nvim.tar.gz"
  mkdir -p "$destination" "$LOCAL_BIN"
  tar -xzf "$TEMP_DIR/nvim.tar.gz" -C "$destination" --strip-components=1
  ln -sfn "$destination/bin/nvim" "$LOCAL_BIN/nvim"
  hash -r
  "$LOCAL_BIN/nvim" --version
}

install_oh_my_zsh() {
  if [[ -f "$HOME/.oh-my-zsh/oh-my-zsh.sh" ]]; then return; fi
  [[ ! -e "$HOME/.oh-my-zsh" ]] || die "$HOME/.oh-my-zsh exists but is not a complete installation"
  local revision staging="$TEMP_DIR/oh-my-zsh"
  revision=$(cat "$REPO_DIR/shell/oh-my-zsh.rev")
  [[ ${#revision} == 40 && $revision != *[!0-9a-f]* ]] || die 'Invalid Oh My Zsh revision'
  log "Installing Oh My Zsh $revision (matching aliases, functions and theme)"
  # Fetch the captured commit into a temporary checkout, leaving existing shell
  # configs alone and avoiding an incomplete installation after a failed fetch.
  (
    umask 022
    git init --quiet "$staging"
    git -C "$staging" remote add origin https://github.com/ohmyzsh/ohmyzsh.git
    git -C "$staging" fetch --depth=1 origin "$revision"
    git -C "$staging" checkout --quiet -b master FETCH_HEAD
  )
  mv "$staging" "$HOME/.oh-my-zsh"
}

set_login_shell() {
  [[ $SKIP_SHELL == 0 ]] || return 0
  local shell_path current_shell account
  shell_path=$(command -v zsh)
  account=$(id -un)
  if [[ $PLATFORM != macos ]]; then
    current_shell=$(getent passwd "$account" | cut -d: -f7)
  else
    current_shell=$(dscl . -read "/Users/$account" UserShell | awk '{print $2}')
  fi
  [[ $current_shell != "$shell_path" ]] || return 0
  if ! grep -Fxq "$shell_path" /etc/shells; then
    printf '%s\n' "$shell_path" | as_root tee -a /etc/shells >/dev/null
  fi
  log "Setting $account's login shell to $shell_path"
  as_root chsh -s "$shell_path" "$account"
}

setup_tailscale() {
  [[ $SKIP_TAILSCALE == 0 ]] || return 0
  local auth_key=${TAILSCALE_AUTH_KEY:-}
  if [[ -n $TAILSCALE_KEY_FILE ]]; then
    [[ -r $TAILSCALE_KEY_FILE ]] || die 'Cannot read the Tailscale auth key file'
    auth_key=$(cat "$TAILSCALE_KEY_FILE")
  elif [[ -z $auth_key && $ASSUME_YES == 0 ]]; then
    printf '\nTailscale auth key (hidden; Enter skips Tailscale): ' >&2
    if [[ -t 0 ]]; then
      IFS= read -r -s auth_key || true
    else
      { IFS= read -r -s auth_key </dev/tty; } 2>/dev/null || true
    fi
    printf '\n' >&2
  fi
  [[ -n $auth_key ]] || { log 'Skipping Tailscale (no auth key provided)'; return; }
  [[ $auth_key == tskey-auth-* && $auth_key != *[[:space:]]* ]] || die 'Expected a Tailscale auth key beginning with tskey-auth-'
  # Never put the secret on a command line, in the repo, or in a backup.
  (umask 077; printf '%s' "$auth_key" >"$TEMP_DIR/tailscale-auth-key")
  unset auth_key TAILSCALE_AUTH_KEY
  log 'Installing and registering Tailscale'
  if [[ $PLATFORM == macos ]]; then
    # Reuse a running desktop app rather than start a competing daemon.
    if ! have tailscale && [[ -x /Applications/Tailscale.app/Contents/MacOS/Tailscale ]]; then
      ln -s /Applications/Tailscale.app/Contents/MacOS/Tailscale "$LOCAL_BIN/tailscale"
    fi
    if ! have tailscale; then
      brew install tailscale
    fi
    if ! tailscale status --json >/dev/null 2>&1 && have tailscaled; then
      as_root "$(command -v brew)" services start tailscale
    fi
  else
    if ! have tailscale; then
      download https://tailscale.com/install.sh "$TEMP_DIR/tailscale.sh"
      as_root sh "$TEMP_DIR/tailscale.sh"
    fi
    have systemctl || die 'Tailscale requires a running systemd service manager on Debian and Ubuntu'
    as_root systemctl enable --now tailscaled
  fi
  as_root "$(command -v tailscale)" up --auth-key="file:$TEMP_DIR/tailscale-auth-key" --timeout=60s
  rm -f "$TEMP_DIR/tailscale-auth-key"
}

main() {
  log "Detected $PLATFORM on $ARCH"
  if [[ $CONFIG_ONLY == 0 ]]; then
    install_packages
  fi
  resolve_repo
  install_configs
  if [[ $CONFIG_ONLY == 0 ]]; then
    install_bun
    if [[ $PLATFORM != macos ]]; then install_node; fi
    install_neovim
    install_oh_my_zsh
    if [[ $SKIP_NVIM_PLUGINS == 0 ]]; then
      log 'Restoring Neovim plugins from lazy-lock.json'
      DOTFILES_NVIM_LOCKFILE="$REPO_DIR/nvim/lazy-lock.json" \
        nvim --headless '+lua require("config.bootstrap").restore()' +qa
    fi
    set_login_shell
    setup_tailscale
  fi
  log 'Done. Start a new login session, or run: exec zsh -l'
  [[ -z $BACKUP_DIR ]] || printf 'Previous configs: %s\n' "$BACKUP_DIR"
}

main
