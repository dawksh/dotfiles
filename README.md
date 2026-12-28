# Dotfiles

Bootstrap Daksh's terminal setup on Debian, Ubuntu or macOS, on x86_64 or ARM64.
The live configs on Daksh’s Mac are the source of truth for Neovim, Zsh, Rex,
tmux and WezTerm. This repo holds a portable snapshot for other machines.

## Refreshing the snapshot

Start with the Mac’s live files in the table below and review the differences
before committing. Bootstrap copies files **to** the machine and replaces the
Neovim directory, including any separate Git checkout. Avoid running it on
the source Mac to capture changes.

- Copy Neovim settings and the lockfile without its `.git` directory. Keep
  the repo’s pinned plugin installer and headless restore code.
- Port shell settings into `shell/` and update `shell/oh-my-zsh.rev` from
  `git -C ~/.oh-my-zsh rev-parse HEAD`. Keep secrets and personal paths local.
- Copy the Rex Lua files listed below and `~/.wezterm.lua`. Keep the conditional
  Supertree include in tmux so the config works without `st`.
- Exclude Git and Supertree from Mac refreshes. Keep the btop and Neofetch
  defaults when the corresponding configs are absent.

## Installing on another machine

From a checkout:

```sh
bash bootstrap.sh
```

To install directly from `main` on a new machine:

```sh
bash -c "$(curl -fsSL https://raw.githubusercontent.com/dawksh/dotfiles/main/bootstrap.sh)"
```

The standalone command installs Git first, then clones the repo over HTTPS into
`~/.local/share/dotfiles`. It never requires an SSH key. If that checkout already
exists, run its `bootstrap.sh` instead. For Debian or Ubuntu images without curl,
install it first: `sudo apt-get update && sudo apt-get install -y curl` (omit
`sudo` as root).

Run as the user whose home you want configured. Debian and Ubuntu support root
directly or a regular user with sudo access; macOS needs a regular admin user.
Do not run the whole script with `sudo`. A sudo password may be needed. Use
Debian 12+, Ubuntu 22.04+, or a macOS version supported by Homebrew and Bun;
fresh macOS installations may also need Apple's Command Line Tools installed
through Homebrew's installer.

The script installs:

- Git, Zsh, Bun, Oh My Zsh, Neovim, and tmux.
- ripgrep, fd, fzf, lazygit, Node.js/npm, Python, and build tools for the editor.
  Debian and Ubuntu use apt and official binary releases; macOS uses Homebrew and
  official installers. Debian and Ubuntu get a current Node LTS binary if Node
  22+ isn't installed.
- btop with the source machine's layout and display settings.
- Neovim **v0.12.6**, matching the source machine, and the plugin revisions in
  `nvim/lazy-lock.json`. It restores plugins in headless mode. Language servers,
  formatters, and parsers managed by Mason/Tree-sitter may finish installing when
  you first open Neovim; they need internet access. Run `:LazyHealth` to inspect.

It copies the following configs and changes the user's login shell to Zsh:

| Source | Destination | Settings |
| --- | --- | --- |
| `shell/zshrc` | `~/.zshrc` | Oh My Zsh `amuse`, Git plugin, completions, history, key bindings |
| `shell/aliases.zsh` | `~/.config/dotfiles/aliases.zsh` | Personal editor, tmux, Yarn and Git shortcuts |
| `shell/zprofile` | `~/.zprofile` | Portable Homebrew and PATH setup |
| `shell/env.zsh` | `~/.config/dotfiles/env.zsh` | Bun/local binaries, Neovim as editor |
| `git/gitconfig` | `~/.config/dotfiles/gitconfig` | Git identity: daksh / akshd@outlook.com |
| `git/ignore` | `~/.config/git/ignore` | Ignore local Claude settings |
| `tmux/tmux.conf` | `~/.tmux.conf` | Ctrl-A prefix, Option-Left/Right word movement, Shift-Enter, prefix then `\|` or `-` to split, prefix then `r` to reload |
| `nvim/` | `~/.config/nvim/` | LazyVim, Rosé Pine Moon, Diffview, Claude Code, Markdown, TypeScript, JSON, project-local Biome |
| `wezterm/wezterm.lua` | `~/.wezterm.lua` | Framer colors, 14pt font, 120×28 window, 95% opacity, hidden single-tab bar, Option-arrow word movement |
| `rex/init.lua`, `rex/worktrees.lua`, `rex/worktree_host.lua` | `~/.config/rex/` | Local and remote Git worktrees, Ctrl-A then Tab or Shift-Tab switches tabs, Ctrl-A twice sends Ctrl-A, Option-H/J/K/L moves between panes |
| `btop/btop.conf` | `~/.config/btop/btop.conf` | Network/process/CPU/memory layout, colors, graphs |
| `neofetch/config.conf` | `~/.config/neofetch/config.conf` | System information and appearance preferences |
| `supertree/` | `~/.config/supertree/` | Codex harness preference, worktree/sidebar/window shortcuts |

`XDG_CONFIG_HOME` and `ZDOTDIR` are respected. Git uses an include for the managed
identity, preserving existing credential helpers and other settings. The ignore
file uses Git's default XDG location; an existing `core.excludesFile` still takes
precedence. Optional NVM, rbenv, Cargo, Solana, OpenCode, CRE, OKC, and Java
integrations are enabled only if installed. These tools, WezTerm, Rex, Neofetch,
Supertree (`st`), and Codex are not installed by this repo. Their captured configs
take effect when the corresponding programs are installed. WezTerm settings
apply on the computer running WezTerm, including for SSH sessions.

The bundled Supertree config uses Codex with the
`--dangerously-bypass-approvals-and-sandbox` option. Edit
`~/.config/supertree/config` to change that command. Its tmux shortcuts load only
when `~/.local/bin/st` is executable. Supertree uses `~/.config/supertree` even
with a custom `XDG_CONFIG_HOME`, matching the installed tool's default.

All shell aliases and helper functions come from the same Oh My Zsh core and
Git plugin as the source machine, plus `shell/aliases.zsh`. Fresh installations
use the commit in `shell/oh-my-zsh.rev`; existing installations are retained.
This also reproduces directory navigation, completion, Emacs key bindings,
arrow-key history search, shared history, and the `amuse` prompt. Standard Oh My
Zsh update prompts remain enabled, so accepting an update can change these
defaults later. A few aliases adapt to the OS (for example, BSD vs GNU `ls`).

Some familiar shortcuts:

| Shortcut | Behavior |
| --- | --- |
| `vi` | Neovim |
| `taa` / `tdd` | Attach to / detach from tmux |
| `g`, `gst`, `gsb` | Git, status, short branch status |
| `ga`, `gaa`, `gcmsg` | Stage files, stage all, commit with a message |
| `gco`, `gcb`, `gsw` | Checkout, create branch, switch branch |
| `gd`, `gds`, `glog` | Diff, staged diff, graph log |
| `gc`, `gs`, `glg` | Checkout, show, one-line log |
| `gl`, `gpr` | Pull, pull with rebase |
| `gp [branch]` | Pull from origin with rebase and autostash |
| `rb` | Run `gp dev`, then push with `--force-with-lease` on success |
| `grb [base]` | Fetch and rebase onto `origin/<base>` (default `dev`). Launch Claude Code on unresolved conflicts if installed |
| `commit` | Run Yarn prettify, lint with fixes and typecheck |
| `gsta`, `gstp`, `gwt` | Stash, pop stash, worktree |
| `ll`, `la`, `l` | Directory listings |
| `md`, `..`, `...`, `-`, `1`–`9` | Make directory, parent navigation, directory stack |

These shortcuts override some Oh My Zsh defaults. In particular, `gp` pulls and
`gc` checks out a branch. Use `git push` and `git commit` for those operations.
The bootstrap does not install Yarn or Claude Code.

Run `alias` for the complete alias list and `functions <name>` to inspect a
helper such as `git_main_branch`. Shell history settings are retained (50,000
entries in memory and 10,000 saved); command history itself stays on each machine.

Add machine-specific settings/secrets to `~/.zshrc.local` or
`~/.zprofile.local`; these are sourced last and aren't managed by the script.
SSH keys, API tokens, GitHub authentication, and application state are not copied.
For editor icons, select a Nerd Font in the terminal on your laptop, including
when connecting to a server over SSH.

## Rex worktrees

Focus a session on the machine where you want to work, then search for
`worktree` in the Rex command palette. Discovery, Git and new terminals
use that machine. Files and credentials stay on their original host.

- **Open Worktree…** lists checkouts for the focused terminal's repository.
  Choose **Switch repository…** to pick a repository or enter a path.
  This picker also opens outside a Git checkout.
- **New Worktree…** asks for a branch name. For a new branch, choose the
  current commit or a local branch as the base. For an existing branch,
  Rex opens its checkout or creates one if needed. New directories live
  under `~/projects/.worktrees/`.

When Rex creates a checkout, it uses Python 3 to symlink installed dependencies
from the main checkout on the same host. It links root and nested Node
`node_modules`, Python `.venv` and `venv`, Composer `vendor` and Ruby
`vendor/bundle`. Tracked project manifests identify package directories.
Rex skips missing dependencies, tracked sources and existing destinations.
Reopening a checkout leaves it alone.

Installs and upgrades through a link can change dependencies for every
checkout sharing it. For a branch that needs different versions, unlink
the symlink before installing its own dependencies. Git ignore patterns
ending in `/` match directories only, so use `node_modules` to ignore
both the directory and the link.

The picker finds main Git repositories up to three folders below your home
directory, including layouts like `~/repo`, `~/work/repo` and `~/src/org/repo`.
It skips hidden directories, dependency folders, common macOS system and
personal folders, and linked worktrees. To search different locations, set
`REX_REPO_ROOTS` in the Rex server environment to a colon-separated list
such as `$HOME/Code:/Volumes/Work`. **Enter repository path…** works for
other locations.

Each checkout gets a Rex session named `repo/branch`. Local sessions start
Claude Code, Neovim and a shell. Remote sessions start only Claude Code
and a shell. Claude gets focus on first open. Use **Choose
Worktree Agent…** to switch to Codex (`codex --no-daemon`) or back to Claude.
Both agents can stay open. Install the agents you use separately.

For a VPS, first open a Rex session on the host. The remote host needs
Git, Python 3, and the agent installed and signed in. Leave the session
open when disconnecting or putting the laptop to sleep. Reconnect to the
same host and select the same session to resume. Closing the agent pane,
ending the session or restarting the VPS stops the running agent.

| Shortcut | Action |
| --- | --- |
| Option-1 | Focus the selected agent, including a replacement pane after a split. Start it if missing. |
| Option-2 | Focus or start Neovim locally or the shell on a remote host |
| Option-3 | Focus or start the shell on either host |
| Option-H, Option-J, Option-K, Option-L | Focus the pane to the left, below, above or right, respectively |
| Option-X | Close the focused pane |
| Option-W | Show Mac and VPS worktrees by most recent use, with the current one last. Press Return to go back to the previous worktree. |
| Option-V, Option-Shift-V | Split right or below and focus the new pane after choosing an agent, shell or local Neovim. |
| Cmd-Ctrl-W | Confirm closing the session while keeping the checkout on disk |

Reopening selects the same session, even after a rename, and leaves its tabs
alone. A closed session starts fresh programs the next time you open it.
The picker tracks worktree opens, switches and tab shortcuts. Repeating
Option-W then Return toggles between two worktrees.
Option-W reads remote session lists from a local cache. Opening the picker
refreshes lists older than 30 seconds in the background. A session changed
outside the worktree actions may appear or disappear on the next opening.
Selecting a VPS worktree checks the live session order before switching.
Rex for Mac resolves queued Go to Session actions locally. To reach a VPS
worktree, the picker steps through sessions in sidebar order, counting
ordinary sessions along the way. The picker assumes the Mac is listed first.
Session IDs and pane assignments stay under
`${XDG_STATE_HOME:-~/.local/state}/rex/worktrees/`.

These actions use Git directly. Existing Supertree checkouts are available,
but its running programs stay in Supertree. Rex skips Supertree's setup
hooks and environment file copies. Close programs in a
checkout before removing it with your usual Git tools.

Run `rex config check rex/init.lua` to check the source files. Bootstrap copies
`init.lua`, `worktrees.lua` and `worktree_host.lua` individually, preserving other Rex files.
Use `rex config reload` after installing changes. If you set `REX_CONFIG`,
Rex reads that file instead. The worktree tests run when Rex is installed.
They use a temporary home, a private Rex server and test Git repositories.

## Tailscale and installation options

At the end, the script asks for a **Tailscale auth key** (`tskey-auth-…`) with input
hidden. Press Enter to skip both installation and enrollment. If supplied, it
installs Tailscale, starts its service, and registers this device. The key is read
through a temporary file with mode 600 and deleted on exit; it never becomes a
command-line argument or part of the configs/backups. Get a key from the
[Tailscale admin console](https://login.tailscale.com/admin/settings/keys).

For an unattended run, use a protected key file:

```sh
bash bootstrap.sh --yes --tailscale-auth-key-file /secure/path/tailscale-key
```

`TAILSCALE_AUTH_KEY` or `TAILSCALE_AUTH_KEY_FILE` can also be supplied by a secret
manager. `--yes` skips Tailscale unless a key is supplied. A failed enrollment
exits with an error and can be retried; configurations are already installed.
Debian and Ubuntu need a running systemd service manager and TUN support for
Tailscale. macOS reuses an existing Tailscale desktop app when available;
otherwise it installs Homebrew's CLI/daemon. This daemon differs from the native
macOS app, including its DNS integration; see
[Tailscale's macOS variants](https://tailscale.com/docs/concepts/macos-variants).
The script doesn't enable Tailscale SSH, advertise routes, or configure an exit node.

Other options:

```sh
bash bootstrap.sh --config-only        # no installation, shell change, or Tailscale
bash bootstrap.sh --skip-shell         # retain the current login shell
bash bootstrap.sh --skip-tailscale     # skip even if a key is supplied
bash bootstrap.sh --skip-nvim-plugins  # download plugins when nvim first starts
bash bootstrap.sh --help
```

Rerun after pulling repo updates to copy the new configs. Identical configs are
left alone. Changed files/directories and symlinks are backed up under
`~/.local/state/dotfiles/backups/<timestamp>.<suffix>/`, preserving paths relative
to your home. Paths outside your home are stored under `external/`. Existing
Neovim plugin caches and state are retained. To restore, copy a backed-up file to
its original path; move the current directory aside first when restoring a
directory. For example:

```sh
cp ~/.local/state/dotfiles/backups/<backup>/.zshrc ~/.zshrc
```

New installations use the upstream versions of packages, Bun, and Node LTS.
Existing Bun/Oh My Zsh installations are retained. Oh My Zsh, Neovim and its
plugins start at the captured versions; use `NVIM_VERSION=v…` to choose another
Neovim release. Package installs and downloads require internet access.

Implementation references: [Neovim downloads](https://neovim.io/doc/install/),
[Bun installer](https://bun.com/docs/installation),
[Tailscale auth-key CLI](https://tailscale.com/docs/reference/tailscale-cli/up),
[Tailscale Linux installation](https://tailscale.com/docs/install/linux), and
[Homebrew Tailscale service](https://formulae.brew.sh/formula/tailscale).

Run the isolated bootstrap checks with `python3 -m unittest discover -s tests -v`.
They mock package installs and services; they don't install software on the host.
