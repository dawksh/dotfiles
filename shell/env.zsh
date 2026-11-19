# Shared by login and interactive shells; safe to source more than once.
if [[ -z ${HOMEBREW_PREFIX:-} ]]; then
  if [[ -x /opt/homebrew/bin/brew ]]; then
    eval "$(/opt/homebrew/bin/brew shellenv)"
  elif [[ -x /usr/local/bin/brew ]]; then
    eval "$(/usr/local/bin/brew shellenv)"
  fi
fi

export BUN_INSTALL="${BUN_INSTALL:-$HOME/.bun}"
typeset -U path PATH
path=("$HOME/.local/bin" "$BUN_INSTALL/bin" $path)
export EDITOR=nvim
export VISUAL=nvim

# Keep integrations from the original machine when those tools are installed.
for tool_dir in \
  "$HOME/.local/share/solana/install/active_release/bin" \
  "$HOME/.opencode/bin" "$HOME/.cre/bin" "$HOME/.okc/bin"; do
  [[ -d $tool_dir ]] && path=("$tool_dir" $path)
done
unset tool_dir
export CRE_INSTALL="$HOME/.cre"

# The original .profile also loaded Rust's environment when available.
[[ -f "$HOME/.cargo/env" ]] && source "$HOME/.cargo/env"

if [[ $OSTYPE == darwin* && -n ${HOMEBREW_PREFIX:-} && -d "$HOMEBREW_PREFIX/opt/openjdk@17" ]]; then
  export JAVA_HOME="$HOMEBREW_PREFIX/opt/openjdk@17/libexec/openjdk.jdk/Contents/Home"
  path=("$HOMEBREW_PREFIX/opt/openjdk@17/bin" $path)
fi
