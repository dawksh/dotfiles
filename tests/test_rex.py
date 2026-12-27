"""Run the palette actions against disposable Git repositories and a private Rex server."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import time
import unittest

REPO = Path(__file__).resolve().parents[1]
REX = shutil.which("rex") or "/Applications/Rex.app/Contents/Helpers/Rex Server.rex/Contents/MacOS/rex"

# Drive prompts without a GUI. Keep Rex's actual session API, substituting sleep
# for the interactive programs so these tests never launch an agent or editor.
DRIVER = r'''
local answers, result, focused
rex.block.call = function(_, method)
  assert(method == "process")
  return { foreground = { cwd = focused } }
end
local function prompt(options)
  if options.title == "Choose repository" then result.repositories = options.items end
  if options.title == "Switch Worktree" then result.worktrees = options.items end
  local answer = table.remove(answers, 1)
  if not answer then return nil, "cancelled" end
  if answer == "remove fixture" then
    local path = os.getenv("HOME") .. "/stale"
    assert(os.rename(path, path .. ".moved"))
    answer = path
  end
  if not options.items then return answer end
  for _, item in ipairs(options.items) do
    if item.title == answer or item.id == answer then return item.id end
  end
  error("Missing choice " .. answer .. " in " .. options.title)
end
rex.ui.pick, rex.ui.input = prompt, prompt
rex.client.queue = function(name, args)
  assert(name == "session.select")
  result.selection = args
end
local call = rex.call
rex.call = function(method, args)
  if method == "session.create" or method == "session.new_window" or method == "session.new_split" then
    result.tabs = {}
    for i, window in ipairs(args.initial_windows or { args }) do
      local options = window.layout.block.options
      result.tabs[i] = { dir = options.cwd, command = options.command }
      options.shell, options.command = "none", { "/bin/sleep", "120" }
    end
  end
  return call(method, args)
end
local register = rex.action
rex.action = function(action)
  local run = action.run
  action.args = { answers = "array", focused = "string?" }
  action.run = function(ctx, args)
    answers, result, focused = args.answers, {}, args.focused
    if ctx.origin == "key" then ctx.client_id = "test-client" end
    run(ctx)
    return result
  end
  register(action)
end
'''


@unittest.skipUnless(os.access(REX, os.X_OK), "Rex not installed")
class WorktreeTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory(prefix="rex-test-", dir="/tmp")
        self.addCleanup(temp.cleanup)
        self.home = Path(temp.name).resolve()
        self.repo = self.home / "projects" / "repo's #1"
        self.repo.mkdir(parents=True)
        self.env = dict(HOME=str(self.home), XDG_STATE_HOME=str(self.home / "state"),
                        XDG_CONFIG_HOME=str(self.home), ZDOTDIR=str(self.home),
                        PATH=os.environ["PATH"], SHELL="/bin/sh")
        self.git("init", "-q", "-b", "main")
        self.git("-c", "user.name=Test", "-c", "user.email=test@example.com", "commit", "-qm", "base", "--allow-empty")
        config = self.home / "init.lua"
        shutil.copy(REPO / "rex/worktrees.lua", self.home)
        config.write_text(DRIVER + (REPO / "rex/init.lua").read_text())
        socket = self.home / "server.sock"
        address = "unix://" + str(socket)
        self.cli = [REX, "--autostart=false", "-S", address]
        server = subprocess.Popen([REX, "server", "run", "--listen", address, "--restore=false",
                                   "--config", str(config), "--state-dir", str(self.home / "server"),
                                   "--log-level", "error"], env=self.env, cwd=self.home, stderr=subprocess.DEVNULL)
        self.addCleanup(server.wait, 10)
        self.addCleanup(server.terminate)
        for _ in range(100):
            if socket.exists() or server.poll() is not None:
                break
            time.sleep(0.025)
        self.assertTrue(socket.exists())
        self.assertEqual(self.rex("whoami", "--json")["pid"], server.pid)

    def git(self, *args):
        return subprocess.check_output(["git", *args], cwd=self.repo, env=self.env, text=True).strip()

    def rex(self, *args):
        output = subprocess.check_output([*self.cli, *args], env=self.env, cwd=self.home, text=True,
                                         stderr=subprocess.PIPE, timeout=10)
        return json.loads(output) if "--json" in args else output

    def choose(self, *answers, action="worktrees"):
        return self.rex("do", action, "--args", json.dumps({"answers": [self.repo.name, *answers]}), "--json")

    def test_open_create_reuse_and_recover(self):
        main = self.choose("main")
        opened = self.choose("New worktree…", "feat/login", "main")
        selection = opened["selection"]
        self.assertNotEqual(selection["session_id"], main["selection"]["session_id"])
        view = self.rex("session", "inspect", selection["session_id"], "--json")
        self.assertEqual(view["label"], self.repo.name + "/feat/login")
        self.assertEqual([w["label"] for w in view["windows"]], ["Claude", "Neovim", "Shell"])
        self.assertEqual(selection["window_id"], view["windows"][0]["window_id"])
        self.assertEqual([t.get("command") for t in opened["tabs"]], [["claude"], ["nvim"], None])
        path = Path(opened["tabs"][0]["dir"])
        self.assertTrue(path.is_relative_to(self.home / "projects/.worktrees"))
        self.assertTrue(all(t["dir"] == str(path) for t in opened["tabs"]))
        self.assertEqual(self.git("-C", str(path), "branch", "--show-current"), "feat/login")
        self.assertEqual(self.git("branch", "--show-current"), "main")

        # Reopen after a rename without forcing focus back to the first tab.
        self.rex("session", "rename", selection["session_id"], "renamed")
        again = self.choose("feat/login")
        self.assertEqual(again["selection"], {"session_id": selection["session_id"]})
        self.assertNotIn("tabs", again)
        self.assertEqual(len(self.rex("ls", "--json")["sessions"]), 2)
        self.rex("kill", selection["session_id"])
        self.assertNotEqual(self.choose("feat/login")["selection"]["session_id"], selection["session_id"])

    def test_switch_only_open_worktrees_in_reverse_open_order(self):
        main = self.choose("main")["selection"]["session_id"]
        feature = self.choose("new", "feature", "main")["selection"]["session_id"]
        other = self.home / "other"
        self.git("clone", "-q", str(self.repo), str(other))
        self.rex("do", "worktrees", "--args", json.dumps({"answers": ["other", "main"]}), "--json")
        self.rex("new", "ordinary", "--", "/bin/sleep", "120")
        self.rex("session", "rename", feature, "renamed")
        keymap = self.rex("keymap", "--json")
        action, = [b["action"] for b in keymap["bindings"] if b["keys"] == ["alt+w"]]

        def switch(*answers):
            return self.rex("do", action, "--args", json.dumps({"answers": answers}), "--json")

        result = switch(str(self.repo))
        self.assertEqual([w["title"] for w in result["worktrees"]],
                         ["other/main", self.repo.name + "/feature", self.repo.name + "/main"])
        self.assertEqual(result["selection"], {"session_id": main})
        self.assertNotIn("tabs", result)
        self.rex("kill", feature)
        cancelled = switch()
        self.assertNotIn("selection", cancelled)
        self.assertEqual([w["id"] for w in cancelled["worktrees"]], [str(other), str(self.repo)])

    def test_agent_picker_keeps_editor_and_shell_and_reuses_agent(self):
        session = self.choose("main")["selection"]["session_id"]

        def select_agent(name):
            return self.rex("do", "worktree_choose_agent", "-s", session,
                            "--args", json.dumps({"answers": [name]}), "--json")

        opened = select_agent("Codex")
        self.assertEqual(opened["tabs"], [{"dir": str(self.repo), "command": ["codex", "--no-daemon"]}])
        view = self.rex("session", "inspect", session, "--json")
        self.assertEqual([w["label"] for w in view["windows"]], ["Codex", "Neovim", "Shell", "Claude"])
        select_agent("Claude")
        view = self.rex("session", "inspect", session, "--json")
        self.assertEqual([w["label"] for w in view["windows"]], ["Claude", "Neovim", "Shell", "Codex"])

    def test_split_and_close_preserve_checkout(self):
        session = self.choose("main")["selection"]["session_id"]

        def answer(action, choice):
            return self.rex("do", action, "-s", session, "--args", json.dumps({"answers": [choice]}), "--json")

        right = answer("worktree_split_right", "Codex")
        self.assertEqual(right["tabs"], [{"dir": str(self.repo), "command": ["codex", "--no-daemon"]}])
        below = answer("worktree_split_down", "Shell")
        self.assertEqual(below["tabs"], [{"dir": str(self.repo)}])
        answer("worktree_close", "cancel")
        self.assertEqual(len(self.rex("ls", "--json")["sessions"]), 1)
        answer("worktree_close", "close")
        self.assertFalse(self.rex("ls", "--json")["sessions"])
        self.assertEqual(self.git("branch", "--show-current"), "main")

    def test_worktree_keys_select_and_restore_tabs(self):
        sid = self.choose("main")["selection"]["session_id"]
        self.rex("session", "rename", sid, "renamed")
        keymap = self.rex("keymap", "--json")
        keys = {b["keys"][0]: b["action"] for b in keymap["bindings"]}
        for digit, role, label in [(2, "editor", "Neovim"), (3, "shell", "Shell"), (1, "agent", "Claude")]:
            action = keys[f"alt+[Digit{digit}]"]
            self.assertEqual(action, "worktree_" + role)
            for reopen in (False, True):
                if reopen:
                    self.rex("window", "close", "-s", sid, target["window_id"])
                result = self.rex("do", action, "-s", sid, "--origin", "key", "--args", '{"answers":[]}', "--json")
                view = self.rex("session", "inspect", sid, "--json")
                self.assertEqual(len(view["windows"]), 3)
                target = view["windows"][digit - 1]
                self.assertEqual(target["label"], label)
                self.assertEqual(view["active_window_id"], target["window_id"])
                self.assertEqual(result["selection"], {"session_id": sid, "window_id": target["window_id"]})

    def test_new_worktree_picker_discovers_repos_without_machine_specific_paths(self):
        api = self.home / "src" / "company" / "api"
        api.parent.mkdir(parents=True)
        self.git("clone", "-q", str(self.repo), str(api))
        self.git("clone", "-q", str(self.repo), str(self.home / "personal"))
        self.git("worktree", "add", "-q", "--detach", str(self.home / "linked"))
        for path in (".cache/ignored", "src/node_modules/ignored", "src/team/deep/ignored"):
            (self.home / path / ".git").mkdir(parents=True)
        opened = self.rex("do", "worktree_new", "--args", json.dumps({"answers": ["api", "main"]}), "--json")
        self.assertEqual(opened["tabs"][0]["dir"], str(api))
        self.assertEqual([r["title"] for r in opened["repositories"] if r["id"] != "path"],
                         ["api", "personal", self.repo.name])

    def test_existing_branch_detached_checkout_and_repository_picker(self):
        self.git("branch", "review")
        opened = self.choose("review", action="worktree_new")
        self.assertEqual(self.choose("review", action="worktree_new")["selection"]["session_id"],
                         opened["selection"]["session_id"])
        detached = self.home / "detached repo"
        self.git("worktree", "add", "-q", "--detach", str(detached))
        picked = self.choose("repo", "path", str(self.repo), str(detached))
        self.assertEqual(picked["tabs"][0]["dir"], str(detached))

    def test_focused_repo_and_missing_checkout_during_selection(self):
        session = self.choose("main")["selection"]["session_id"]
        self.git("worktree", "add", "-q", "-b", "stale", str(self.home / "stale"))
        args = {"answers": ["remove fixture"], "focused": str(self.repo)}
        with self.assertRaises(subprocess.CalledProcessError) as caught:
            self.rex("do", "worktrees", "-s", session, "--args", json.dumps(args), "--json")
        self.assertTrue((self.home / "stale.moved").is_dir())
        self.assertIn("stale", caught.exception.stderr)
        self.assertEqual(len(self.rex("ls", "--json")["sessions"]), 1)

    def test_cancel_and_invalid_input_leave_git_and_rex_unchanged(self):
        before = self.git("worktree", "list", "--porcelain")
        self.choose("new", "cancelled")
        self.choose("new")
        self.choose()
        with self.assertRaises(subprocess.CalledProcessError) as caught:
            self.choose("--force", action="worktree_new")
        self.assertIn("--force", caught.exception.stderr)
        self.assertEqual(self.git("worktree", "list", "--porcelain"), before)
        self.assertEqual(self.git("branch", "--list"), "* main")
        self.assertFalse(self.rex("ls", "--json")["sessions"])
