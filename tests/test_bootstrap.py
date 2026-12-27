"""Exercise the real bootstrap with isolated homes and mocked external installs."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

REPO = Path(__file__).resolve().parents[1]
REAL_GIT = shutil.which("git")

DRIVER = r'''
import hashlib, io, json, os, pathlib, subprocess, sys, tarfile
name = pathlib.Path(sys.argv[0]).name
args = sys.argv[1:]
with open(os.environ["MOCK_LOG"], "a") as log:
    log.write(json.dumps([name, *args]) + "\n")
if name == "uname":
    print(os.environ["MOCK_OS"] if args == ["-s"] else os.environ["MOCK_ARCH"])
elif name == "id":
    print(os.environ.get("MOCK_UID", "0") if args == ["-u"] and os.environ["MOCK_OS"] == "Linux" else
          "1000" if args == ["-u"] else "tester")
elif name == "sudo":
    sys.exit(subprocess.call(args))
elif name == "getent":
    print("tester:x:1000:1000::" + os.environ["HOME"] + ":/bin/bash")
elif name == "dscl":
    print("UserShell: /bin/bash")
elif name == "git":
    if args and args[0] == "clone":
        shutil = __import__("shutil")
        shutil.copytree(os.environ["MOCK_REPO"], args[-1], ignore=shutil.ignore_patterns(".git", "__pycache__"))
    elif len(args) > 2 and args[0] == "-C" and args[2] == "fetch":
        sys.exit(int(os.environ.get("MOCK_OMZ_FETCH_EXIT", "0")))
    elif len(args) > 2 and args[0] == "-C" and args[2] == "checkout":
        pathlib.Path(args[1], "oh-my-zsh.sh").write_text("# mock\n")
    else:
        sys.exit(subprocess.call([os.environ["REAL_GIT"], *args]))
elif name == "node":
    sys.exit(int(os.environ.get("MOCK_OLD_NODE", "0")))
elif name == "nvim":
    print("NVIM " + os.environ.get("MOCK_NVIM_VERSION", "v0.12.6"))
elif name == "brew":
    if args == ["install", "tailscale"]:
        pathlib.Path(os.environ["MOCK_BIN"], "tailscale").symlink_to(os.environ["MOCK_DRIVER"])
elif name == "tailscale":
    if args[0] == "status":
        sys.exit(int(os.environ.get("MOCK_TAILSCALE_STATUS", "1")))
    key_file = pathlib.Path(next(a.split("file:", 1)[1] for a in args if a.startswith("--auth-key=file:")))
    assert key_file.read_text() == os.environ["MOCK_EXPECT_KEY"]
    assert key_file.stat().st_mode & 0o777 == 0o600
    sys.exit(int(os.environ.get("MOCK_ENROLL_EXIT", "0")))
elif name == "curl":
    url = next(a for a in args if a.startswith("https://"))
    output = pathlib.Path(args[args.index("-o") + 1])
    if os.environ.get("MOCK_FAIL_DOWNLOAD"):
        sys.exit(22)
    if url.endswith("/ohmyzsh/master/tools/install.sh"):
        output.write_text('mkdir -p "$HOME/.oh-my-zsh"\nprintf "# mock\\n" > "$HOME/.oh-my-zsh/oh-my-zsh.sh"\n')
    elif url == "https://bun.com/install":
        output.write_text('mkdir -p "$BUN_INSTALL/bin"\nln -s "$MOCK_DRIVER" "$BUN_INSTALL/bin/bun"\n')
    elif url == "https://tailscale.com/install.sh":
        output.write_text('ln -s "$MOCK_DRIVER" "$MOCK_BIN/tailscale"\n')
    elif url == "https://api.github.com/repos/jesseduffield/lazygit/releases/latest":
        output.write_text('{"tag_name":"v0.62.2"}')
    elif url.endswith("/index.tab"):
        output.write_text('version\tlts\nv24.0.0\tKrypton\n')
    elif url.endswith("/SHASUMS256.txt"):
        archive = next(output.parent.glob("node-*.tar.xz"))
        digest = hashlib.sha256(archive.read_bytes()).hexdigest()
        if os.environ.get("MOCK_BAD_CHECKSUM"):
            digest = "0" * 64
        output.write_text(digest + "  " + archive.name + "\n")
    elif "lazygit/releases/download" in url or url.endswith(".tar.xz"):
        is_node = url.endswith(".tar.xz")
        name = url.rsplit("/", 1)[1].removesuffix(".tar.xz")
        files = [name + "/bin/" + tool for tool in ["node", "npm", "npx"]] if is_node else ["lazygit"]
        content = b'#!/bin/sh\nexit 0\n'
        with tarfile.open(output, "w:xz" if is_node else "w:gz") as tar:
            for file in files:
                info = tarfile.TarInfo(file)
                info.size, info.mode = len(content), 0o755
                tar.addfile(info, io.BytesIO(content))
    elif "neovim/releases/download" in url:
        archive = url.rsplit("/", 1)[1].removesuffix(".tar.gz")
        content = b'#!/bin/sh\nMOCK_NVIM_VERSION=v0.12.6 exec "$MOCK_BIN/nvim" "$@"\n'
        with tarfile.open(output, "w:gz") as tar:
            info = tarfile.TarInfo(archive + "/bin/nvim")
            info.size, info.mode = len(content), 0o755
            tar.addfile(info, io.BytesIO(content))
    else:
        raise AssertionError("Unexpected download: " + url)
'''


class BootstrapTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="dotfiles-test-")
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.home = self.root / "home with spaces"
        self.home.mkdir()
        self.bin = self.root / "bin"
        self.bin.mkdir()
        self.log = self.root / "commands.jsonl"
        self.log.touch()
        self.driver = self.bin / "mock.py"
        self.driver.write_text(f"#!{sys.executable}\n" + DRIVER)
        self.driver.chmod(0o755)
        self.checkout = self.root / "checkout"
        self.checkout.mkdir()
        for name in ["shell", "git", "tmux", "nvim", "wezterm", "rex", "btop", "neofetch", "supertree"]:
            shutil.copytree(REPO / name, self.checkout / name)
        self.os_release = self.root / "os-release"
        self.os_release.write_text('ID=ubuntu\nVERSION_ID="24.04"\n')
        shells = self.root / "shells"
        shells.write_text("/bin/bash\n/bin/zsh\n")
        self.script = self.checkout / "bootstrap.sh"
        # Only redirect OS fixture files; all installation/control flow is real.
        self.script.write_text((REPO / "bootstrap.sh").read_text()
                               .replace("/etc/os-release", str(self.os_release))
                               .replace("/etc/shells", str(shells))
                               .replace("/Applications/Tailscale.app/Contents/MacOS/Tailscale", str(self.root / "missing-tailscale-app")))
        self.env = {
            "HOME": str(self.home),
            # Apple's Python caches the mock commands under ~/Library by default.
            "PYTHONDONTWRITEBYTECODE": "1",
            "PATH": str(self.bin) + ":/usr/bin:/bin:/usr/sbin:/sbin",
            "XDG_CONFIG_HOME": str(self.home / ".config"),
            "GIT_CONFIG_GLOBAL": str(self.home / ".gitconfig"),
            "TMPDIR": str(self.root),
            "MOCK_OS": "Linux", "MOCK_ARCH": "aarch64",
            "MOCK_BIN": str(self.bin), "MOCK_DRIVER": str(self.driver),
            "MOCK_LOG": str(self.log), "REAL_GIT": REAL_GIT,
            "MOCK_REPO": str(REPO), "TERM": "xterm-256color",
        }
        for name in ["uname", "id", "sudo", "getent", "dscl", "git", "brew",
                     "node", "nvim", "curl", "apt-get", "chsh", "systemctl",
                     "fdfind", "lazygit", "tailscaled"]:
            (self.bin / name).symlink_to(self.driver)

    def run_bootstrap(self, *args, ok=True, script=None):
        result = subprocess.run(["/bin/bash", str(script or self.script), *args],
                                env=self.env, text=True, capture_output=True, timeout=30)
        if ok:
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        else:
            self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
        return result

    def commands(self, name):
        return [row[1:] for row in map(json.loads, self.log.read_text().splitlines()) if row[0] == name]

    def test_config_only_copies_active_setup_and_is_idempotent(self):
        self.run_bootstrap("--config-only")
        config = self.home / ".config/nvim"
        self.assertTrue((config / "lua/plugins/ui.lua").exists())
        self.assertFalse((config / "lua/plugins/telescope.lua").exists())
        self.assertFalse((config / ".git").exists())
        self.assertEqual((self.home / ".wezterm.lua").read_bytes(), (REPO / "wezterm/wezterm.lua").read_bytes())
        self.assertEqual((self.home / ".config/rex/init.lua").read_bytes(), (REPO / "rex/init.lua").read_bytes())
        self.assertEqual((self.home / ".config/rex/worktrees.lua").read_bytes(), (REPO / "rex/worktrees.lua").read_bytes())
        self.assertEqual((self.home / ".config/rex/worktree_host.lua").read_bytes(), (REPO / "rex/worktree_host.lua").read_bytes())
        self.assertTrue((self.home / ".config/dotfiles/aliases.zsh").exists())
        self.assertTrue((self.home / ".config/btop/btop.conf").exists())
        self.assertTrue((self.home / ".config/neofetch/config.conf").exists())
        self.assertTrue((self.home / ".config/supertree/supertree.conf").exists())
        self.run_bootstrap("--config-only")
        self.assertEqual((self.home / ".gitconfig").read_text().count("path ="), 1)
        self.assertFalse((self.home / ".local/state/dotfiles/backups").exists())
        for name in ["brew", "apt-get", "curl", "chsh", "tailscale"]:
            self.assertEqual(self.commands(name), [])

    @unittest.skipUnless(shutil.which("zsh"), "Zsh required for shell shortcuts")
    def test_zsh_shortcuts_override_plugin_and_forward_arguments(self):
        self.run_bootstrap("--config-only")
        script = r"""
        alias gp='git push'
        alias grb='git rebase'
        source "$XDG_CONFIG_HOME/dotfiles/aliases.zsh" || exit 1
        git() { print -r -- "$*" }
        gp feature
        rb
        grb main
        """
        # Read one command at a time so Zsh expands aliases after sourcing.
        output = subprocess.check_output([shutil.which("zsh"), "-f", "-s"],
                                         input=script, env=self.env, text=True)
        self.assertEqual(output.splitlines(), [
            "pull --rebase --autostash origin feature",
            "pull --rebase --autostash origin dev",
            "push --force-with-lease",
            "fetch origin main",
            "rebase --autostash origin/main",
            "grb: rebased onto origin/main",
        ])

    def test_backups_preserve_symlinks_old_nvim_and_git_credentials(self):
        old_shell = self.home / "original.zshrc"
        old_shell.write_text("# original\n")
        (self.home / ".zshrc").symlink_to(old_shell)
        old_nvim = self.home / ".config/nvim"
        old_nvim.mkdir(parents=True)
        (old_nvim / "old.lua").write_text("-- old config\n")
        gitconfig = self.home / ".gitconfig"
        gitconfig.write_text('[credential]\n\thelper = keep-me\n')
        self.run_bootstrap("--config-only")
        backups = list((self.home / ".local/state/dotfiles/backups").iterdir())
        self.assertEqual(len(backups), 1)
        self.assertTrue((backups[0] / ".zshrc").is_symlink())
        self.assertEqual(old_shell.read_text(), "# original\n")
        self.assertTrue((backups[0] / ".config/nvim/old.lua").exists())
        self.assertFalse((old_nvim / "old.lua").exists())
        self.assertIn("helper = keep-me", gitconfig.read_text())
        self.assertEqual((backups[0] / ".gitconfig").read_text(), '[credential]\n\thelper = keep-me\n')

    def test_custom_config_and_zdotdir(self):
        self.env["XDG_CONFIG_HOME"] = str(self.home / "config")
        self.env["ZDOTDIR"] = str(self.home / "zsh")
        rex = self.home / "config/rex"
        rex.mkdir(parents=True)
        (rex / "init.lua").write_text("-- previous bindings\n")
        (rex / "worktrees.lua").write_text("-- previous workflow\n")
        (rex / "local.lua").write_text("-- local settings\n")
        self.run_bootstrap("--config-only")
        self.assertEqual((rex / "init.lua").read_bytes(), (REPO / "rex/init.lua").read_bytes())
        self.assertEqual((rex / "worktrees.lua").read_bytes(), (REPO / "rex/worktrees.lua").read_bytes())
        self.assertEqual((rex / "worktree_host.lua").read_bytes(), (REPO / "rex/worktree_host.lua").read_bytes())
        self.assertEqual((rex / "local.lua").read_text(), "-- local settings\n")
        self.assertFalse((self.home / ".config/rex").exists())
        backup, = (self.home / ".local/state/dotfiles/backups").glob("*/config/rex/init.lua")
        self.assertEqual(backup.read_text(), "-- previous bindings\n")
        self.assertEqual(backup.with_name("worktrees.lua").read_text(), "-- previous workflow\n")
        self.assertTrue((self.home / "config/nvim/init.lua").exists())
        self.assertTrue((self.home / "zsh/.zshrc").exists())
        self.assertTrue((self.home / "config/dotfiles/aliases.zsh").exists())
        self.assertTrue((self.home / "config/btop/btop.conf").exists())
        self.assertTrue((self.home / ".config/supertree/config").exists())

    def test_ubuntu_installs_dependencies_skips_tailscale_without_key(self):
        result = self.run_bootstrap("--yes")
        self.assertIn("Skipping Tailscale", result.stdout)
        packages = self.commands("apt-get")
        self.assertEqual(packages[0], ["update"])
        self.assertIn("build-essential", packages[1])
        self.assertIn("zsh", packages[1])
        self.assertTrue((self.home / ".oh-my-zsh/oh-my-zsh.sh").exists())
        self.assertTrue((self.home / ".bun/bin/bun").exists())
        self.assertTrue(self.commands("chsh"))
        self.assertIn(["--headless", '+lua require("config.bootstrap").restore()', "+qa"], self.commands("nvim"))
        self.assertFalse(self.commands("tailscale"))

    def assert_debian_install(self, version, arch, binary_arch):
        self.os_release.write_text(f'ID=debian\nVERSION_ID="{version}"\n')
        self.env.update(MOCK_ARCH=arch, MOCK_OLD_NODE="1", MOCK_NVIM_VERSION="v0.9.0",
                        TAILSCALE_AUTH_KEY="tskey-auth-debian", MOCK_EXPECT_KEY="tskey-auth-debian")
        (self.bin / "lazygit").unlink()
        result = self.run_bootstrap("--yes")
        self.assertIn(f"Detected debian on {binary_arch}", result.stdout)
        packages = self.commands("apt-get")
        self.assertEqual(packages[0], ["update"])
        for package in ["zsh", "tmux", "fd-find", "btop", "build-essential", "python3-venv"]:
            self.assertIn(package, packages[1])
        self.assertTrue((self.home / ".local/bin/fd").is_symlink())
        self.assertTrue((self.home / ".local/bin/lazygit").is_file())
        for name in ["node", "npm", "npx", "nvim"]:
            self.assertTrue((self.home / ".local/bin" / name).is_symlink())
        downloads = [" ".join(c) for c in self.commands("curl")]
        node_arch = "x64" if binary_arch == "x86_64" else "arm64"
        for archive in [f"node-v24.0.0-linux-{node_arch}.tar.xz",
                        f"lazygit_0.62.2_Linux_{binary_arch}.tar.gz",
                        f"nvim-linux-{binary_arch}.tar.gz"]:
            self.assertTrue(any(archive in c for c in downloads), archive)
        self.assertTrue((self.home / ".config/nvim/init.lua").exists())
        self.assertTrue((self.home / ".oh-my-zsh/oh-my-zsh.sh").exists())
        self.assertTrue((self.home / ".bun/bin/bun").exists())
        self.assertTrue(self.commands("getent"))
        self.assertTrue(self.commands("chsh"))
        self.assertFalse(self.commands("dscl"))
        self.assertFalse(self.commands("brew"))
        self.assertIn(["--headless", '+lua require("config.bootstrap").restore()', "+qa"], self.commands("nvim"))
        self.assertIn(["enable", "--now", "tailscaled"], self.commands("systemctl"))
        self.assertEqual(self.commands("tailscale")[-1][0], "up")
        self.assertNotIn(self.env["TAILSCALE_AUTH_KEY"], result.stdout + result.stderr + self.log.read_text())

    def test_debian_12_arm64_full_bootstrap_as_root(self):
        self.assert_debian_install("12", "aarch64", "arm64")
        self.assertFalse(self.commands("sudo"))

    def test_debian_13_x86_64_full_bootstrap_with_sudo(self):
        self.env["MOCK_UID"] = "1000"
        self.assert_debian_install("13", "x86_64", "x86_64")
        self.assertTrue(any("apt-get" in c for c in self.commands("sudo")))

    def test_debian_config_only_skips_installation(self):
        self.os_release.write_text('ID=debian\nVERSION_ID="12"\n')
        self.run_bootstrap("--config-only")
        self.assertTrue((self.home / ".zshrc").exists())
        self.assertTrue((self.home / ".config/nvim/init.lua").exists())
        for name in ["apt-get", "brew", "curl", "chsh", "systemctl", "tailscale"]:
            self.assertFalse(self.commands(name))

    def test_macos_uses_brew_and_skip_options(self):
        self.env.update(MOCK_OS="Darwin", MOCK_ARCH="x86_64")
        self.run_bootstrap("--skip-shell", "--skip-nvim-plugins", "--skip-tailscale")
        self.assertIn("git", self.commands("brew")[0])
        self.assertFalse(self.commands("apt-get"))
        self.assertFalse(self.commands("chsh"))
        self.assertFalse(any("--headless" in c for c in self.commands("nvim")))

    def test_oh_my_zsh_uses_captured_revision_and_keeps_existing_install(self):
        self.run_bootstrap("--yes", "--skip-shell", "--skip-nvim-plugins")
        revision = (REPO / "shell/oh-my-zsh.rev").read_text().strip()
        self.assertTrue(any(c[2:] == ["fetch", "--depth=1", "origin", revision]
                            for c in self.commands("git") if c[0] == "-C"))
        self.log.write_text("")
        self.run_bootstrap("--yes", "--skip-shell", "--skip-nvim-plugins")
        self.assertFalse(any("fetch" in c for c in self.commands("git")))

    def test_oh_my_zsh_fetch_failure_leaves_no_partial_install(self):
        self.env["MOCK_OMZ_FETCH_EXIT"] = "1"
        self.run_bootstrap("--yes", ok=False)
        self.assertFalse((self.home / ".oh-my-zsh").exists())
        self.assertFalse(list(self.root.glob("dotfiles.*")))

    def test_neovim_download_uses_detected_architecture(self):
        self.env["MOCK_NVIM_VERSION"] = "v0.9.0"
        self.run_bootstrap("--yes", "--skip-shell", "--skip-nvim-plugins")
        self.assertTrue(any("v0.12.6/nvim-linux-arm64.tar.gz" in " ".join(c) for c in self.commands("curl")))
        self.assertTrue((self.home / ".local/bin/nvim").is_symlink())

    def test_fresh_ubuntu_downloads_lazygit_and_current_node_lts(self):
        (self.bin / "lazygit").unlink()
        self.env["MOCK_OLD_NODE"] = "1"
        self.run_bootstrap("--yes", "--skip-shell")
        self.assertTrue((self.home / ".local/bin/lazygit").is_file())
        for name in ["node", "npm", "npx"]:
            self.assertTrue((self.home / ".local/bin" / name).is_symlink())
        self.assertTrue(any("node-v24.0.0-linux-arm64.tar.xz" in " ".join(c) for c in self.commands("curl")))

    def test_node_checksum_mismatch_stops_installation(self):
        self.env.update(MOCK_OLD_NODE="1", MOCK_BAD_CHECKSUM="1")
        self.run_bootstrap("--yes", ok=False)
        self.assertFalse((self.home / ".local/bin/node").exists())

    def test_tailscale_file_enrollment_hides_key_and_cleans_up(self):
        key = self.root / "auth-key"
        secret = "tskey-auth-test-value"
        key.write_text(secret)
        self.env["MOCK_EXPECT_KEY"] = secret
        result = self.run_bootstrap("--yes", "--tailscale-auth-key-file", str(key))
        self.assertIn(["enable", "--now", "tailscaled"], self.commands("systemctl"))
        up = self.commands("tailscale")[-1]
        self.assertEqual(up[0], "up")
        path = next(a.split("file:", 1)[1] for a in up if a.startswith("--auth-key="))
        self.assertFalse(Path(path).exists())
        self.assertNotIn(secret, result.stdout + result.stderr + self.log.read_text())
        self.assertEqual(key.read_text(), secret)

    def test_tailscale_failure_cleans_key_and_returns_failure(self):
        self.env.update(TAILSCALE_AUTH_KEY="tskey-auth-test-fail", MOCK_EXPECT_KEY="tskey-auth-test-fail", MOCK_ENROLL_EXIT="1")
        result = self.run_bootstrap("--yes", ok=False)
        self.assertIn("Bootstrap failed", result.stderr)
        up = self.commands("tailscale")[-1]
        path = next(a.split("file:", 1)[1] for a in up if a.startswith("--auth-key="))
        self.assertFalse(Path(path).exists())

    def test_tailscale_macos_starts_service(self):
        self.env.update(MOCK_OS="Darwin", MOCK_ARCH="arm64", TAILSCALE_AUTH_KEY="tskey-auth-mac", MOCK_EXPECT_KEY="tskey-auth-mac")
        self.run_bootstrap("--yes")
        self.assertIn(["install", "tailscale"], self.commands("brew"))
        self.assertIn(["services", "start", "tailscale"], self.commands("brew"))

    def test_skip_tailscale_overrides_provided_key(self):
        self.env["TAILSCALE_AUTH_KEY"] = "tskey-auth-unused"
        self.run_bootstrap("--yes", "--skip-tailscale")
        self.assertFalse(self.commands("tailscale"))

    def test_standalone_command_clones_repo(self):
        standalone = self.root / "bootstrap.sh"
        shutil.copy2(self.script, standalone)
        self.run_bootstrap("--config-only", script=standalone)
        self.assertTrue(self.commands("git")[0][0] == "clone")
        self.assertTrue((self.home / ".local/share/dotfiles/bootstrap.sh").exists())

    def test_bash_c_one_command_install_clones_repo(self):
        result = subprocess.run(["/bin/bash", "-c", self.script.read_text(), "bootstrap", "--config-only"],
                                cwd=self.root, env=self.env, text=True, capture_output=True, timeout=30)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertTrue((self.home / ".local/share/dotfiles/bootstrap.sh").exists())

    def test_download_failure_exits_and_cleans_temporary_files(self):
        self.env["MOCK_FAIL_DOWNLOAD"] = "1"
        self.run_bootstrap("--yes", ok=False)
        self.assertFalse(list(self.root.glob("dotfiles.*")))

    def test_rejects_unsupported_os_and_arch_before_writing(self):
        self.env["MOCK_OS"] = "FreeBSD"
        self.run_bootstrap("--config-only", ok=False)
        self.assertEqual(list(self.home.iterdir()), [])
        self.env.update(MOCK_OS="Darwin", MOCK_ARCH="riscv64")
        self.run_bootstrap("--config-only", ok=False)

    def test_rejects_unsupported_linux_even_if_debian_related(self):
        self.os_release.write_text('ID=linuxmint\nID_LIKE="ubuntu debian"\n')
        result = self.run_bootstrap("--config-only", ok=False)
        self.assertIn("Only Debian, Ubuntu and macOS are supported", result.stderr)
        self.assertEqual(list(self.home.iterdir()), [])
        self.assertFalse(self.commands("apt-get"))

    def test_rejects_sudo_invocation(self):
        self.env["SUDO_USER"] = "tester"
        result = self.run_bootstrap("--config-only", ok=False)
        self.assertIn("without sudo", result.stderr)

    def test_invalid_auth_key_is_not_logged(self):
        self.env["TAILSCALE_AUTH_KEY"] = "invalid-private-value"
        result = self.run_bootstrap("--yes", ok=False)
        self.assertNotIn(self.env["TAILSCALE_AUTH_KEY"], result.stdout + result.stderr)
        self.assertFalse(self.commands("tailscale"))


if __name__ == "__main__":
    unittest.main()
