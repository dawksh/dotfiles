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
local answers, result, focused, focus_id
local original_block_call = rex.block.call
rex.block.call = function(kind, method, opts)
  if not focused or opts.block_id ~= focus_id then return original_block_call(kind, method, opts) end
  assert(method == "process")
  return { foreground = { cwd = focused } }
end
local function prompt(options)
  if options.title == "Split right" then result.programs = options.items end
  if options.title == "Choose repository" then result.repositories = options.items end
  if options.title == "Switch Worktree" then result.worktrees = options.items end
  local answer = table.remove(answers, 1)
  if not answer then return nil, "cancelled" end
  if answer == "press Return" then return options.items[1].id end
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
local queue = rex.client.queue
rex.client.queue = function(name, args)
  if name == "pane.focus" then return queue(name, args) end
  if name == "session.select" then
    result.selection = args
    return
  end
  if result.navigation then
    -- The Mac rejects remote IDs in a queued session.select.
    assert(name == "client.tab.goto" or name == "session.next" or name == "session.previous", name)
    table.insert(result.navigation, { name, args and args.index })
    return
  end
  error("Unexpected action " .. name)
end
local call = rex.call
local exec = rex.exec
local local_id, remote_focus
-- Present the first session as local and all later ones as a second server.
local function sessions(remote)
  if remote then result.live_reads = (result.live_reads or 0) + 1 end
  local all = call("session.list").sessions
  local entries = {}
  for _, s in ipairs(all) do
    if (s.session_id ~= local_id) == remote then entries[#entries + 1] = s end
  end
  return { sessions = entries }
end
local function execute(_, argv, opts)
  if local_id and argv[2] == "--autostart=false" then
    return { ok = true, stdout = rex.json.encode(sessions(false)) }
  end
  return exec(argv, opts)
end
rex.exec = setmetatable({ start = function(argv, opts)
  assert(opts.detach and argv[4] == "rex-refresh" and argv[6] == "test-vps")
  result.refresh = true
  -- Only allow the fixture CLI in the background refresh.
  argv[3] = 'PATH="$HOME/bin:/usr/bin:/bin"\n' .. argv[3]
  argv[7] = "/usr/bin/false"
  return exec.start(argv, opts)
end }, { __call = execute })
rex.servers = function() return local_id and { "test-vps" } or {} end
rex.server = function(label)
  assert(label == "test-vps")
  return { call = function(method) assert(method == "session.list"); return sessions(true) end }
end
rex.call = function(method, args)
  if local_id and method == "session.list" then return sessions(remote_focus) end
  if method == "session.new_block" then
    -- macOS login resets HOME to the account home. Keep discovery in the fixture.
    local cmd = args.options.command
    table.insert(cmd, 1, "REX_REPO_ROOTS=")
    table.insert(cmd, 1, "HOME=" .. os.getenv("HOME"))
    table.insert(cmd, 1, "/usr/bin/env")
  end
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
  action.args = { answers = "array", focused = "string?", remote = "boolean?", local_id = "string?" }
  action.run = function(ctx, args)
    answers, result, focused, focus_id = args.answers, {}, args.focused, ctx.block_id
    if ctx.origin == "key" then ctx.client_id = "test-client" end
    local_id, remote_focus = args.local_id, args.remote
    if local_id then
      ctx.server, ctx.client_id = args.remote and "test-vps" or nil, "test-client"
      result.navigation = {}
    end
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
        shutil.copy(REPO / "rex/worktree_host.lua", self.home)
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

    def test_new_worktrees_link_local_dependencies_once(self):
        for name in ("package.json", "apps/web ui/package.json", "docs/package.json",
                     "tools/pyproject.toml", "php/composer.json", "ruby/Gemfile"):
            path = self.repo / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.touch()
        (self.repo / ".gitignore").write_text("node_modules\n.venv\nvendor\n.env\n")
        self.git("add", ".")
        self.git("-c", "user.name=Test", "-c", "user.email=test@example.com", "commit", "-qm", "packages")
        self.git("branch", "review")
        dependencies = ["node_modules", "apps/web ui/node_modules", "tools/.venv", "php/vendor", "ruby/vendor/bundle"]
        for name in dependencies:
            (self.repo / name).mkdir(parents=True)
        (self.repo / ".env").touch()

        for branch, answers in [("feature", ["main"]), ("review", [])]:
            opened = self.choose(branch, *answers, action="worktree_new")
            path = Path(opened["tabs"][0]["dir"])
            for name in dependencies:
                self.assertTrue((path / name).is_symlink(), name)
                self.assertTrue((path / name).samefile(self.repo / name))
            self.assertFalse(os.path.lexists(path / "docs/node_modules"))
            self.assertFalse(os.path.lexists(path / ".env"))
            self.assertEqual(self.git("-C", str(path), "status", "--porcelain"), "")

        (path / "node_modules").unlink()
        self.choose("review", action="worktree_new")
        self.assertFalse(os.path.lexists(path / "node_modules"))
        self.assertTrue((self.repo / "node_modules").is_dir())

    def test_linking_skips_existing_destinations_and_symlink_parents(self):
        outside = self.home / "outside"
        outside.mkdir()
        (self.repo / "Gemfile").touch()
        (self.repo / "vendor").symlink_to(outside)
        (self.repo / "node_modules").symlink_to("missing")
        self.git("add", "Gemfile", "vendor", "node_modules")
        self.git("-c", "user.name=Test", "-c", "user.email=test@example.com", "commit", "-qm", "symlinks")
        self.git("branch", "existing")
        for name in ("vendor", "node_modules"):
            (self.repo / name).unlink()
        self.git("rm", "--cached", "vendor", "node_modules")
        (self.repo / "vendor/bundle").mkdir(parents=True)
        (self.repo / "node_modules").mkdir()
        path = Path(self.choose("existing", action="worktree_new")["tabs"][0]["dir"])
        self.assertEqual(os.readlink(path / "node_modules"), "missing")
        self.assertFalse(os.path.lexists(outside / "bundle"))

    def test_switch_only_open_worktrees_in_reverse_open_order(self):
        main = self.choose("main")["selection"]["session_id"]
        feature = self.choose("new", "feature", "main")["selection"]["session_id"]
        other = self.home / "other"
        self.git("clone", "-q", str(self.repo), str(other))
        other_id = self.rex("do", "worktrees", "--args", json.dumps({"answers": ["other", "main"]}),
                            "--json")["selection"]["session_id"]
        self.rex("new", "ordinary", "--", "/bin/sleep", "120")
        self.rex("session", "rename", feature, "renamed")
        keymap = self.rex("keymap", "--json")
        action, = [b["action"] for b in keymap["bindings"] if b["keys"] == ["alt+w"]]

        def switch(*answers):
            return self.rex("do", action, "--args", json.dumps({"answers": answers}), "--json")

        result = switch(main)
        self.assertEqual([w["title"] for w in result["worktrees"]],
                         ["other/main", self.repo.name + "/feature", self.repo.name + "/main"])
        self.assertEqual(result["selection"], {"session_id": main})
        self.assertNotIn("tabs", result)
        self.rex("kill", feature)
        cancelled = switch()
        self.assertNotIn("selection", cancelled)
        self.assertEqual([w["id"] for w in cancelled["worktrees"]], [main, other_id])

    def test_return_toggles_between_recent_worktrees(self):
        main = self.choose("main")["selection"]["session_id"]
        feature = self.choose("new", "feature", "main")["selection"]["session_id"]
        other = self.choose("new", "other", "main")["selection"]["session_id"]

        def switch(current, *answers):
            return self.rex("do", "worktree_switch", "-s", current, "--origin", "key",
                            "--args", json.dumps({"answers": list(answers)}), "--json")

        # Start from an older worktree as if it was clicked in the sidebar.
        self.assertEqual(switch(main, feature)["selection"]["session_id"], feature)
        for current, previous in [(feature, main), (main, feature), (feature, main)]:
            cancelled = switch(current)
            self.assertNotIn("selection", cancelled)
            result = switch(current, "press Return")
            self.assertEqual(result["worktrees"], cancelled["worktrees"])
            self.assertEqual([w["id"] for w in result["worktrees"]], [previous, other, current])
            self.assertEqual(result["worktrees"][-1]["detail"], "Current")
            self.assertEqual(result["selection"], {"session_id": previous})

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

    def test_split_queues_one_focus_move_into_new_pane(self):
        sid = self.choose("main")["selection"]["session_id"]

        def focused():
            view = self.rex("session", "inspect", sid, "--json")
            return next(w["focused_block_id"] for w in view["windows"] if w["window_id"] == view["active_window_id"])

        def blocks():
            return {b["block_id"] for b in self.rex("block", "ls", "-s", sid, "--json")["blocks"]}

        def split(direction, origin, answers):
            request = {"session_id": sid, "block_id": focused(), "origin": origin,
                       "action": "worktree_split_" + direction, "args": {"answers": answers}}
            response = self.rex("api", "call", "client.action", json.dumps(request))
            return json.loads(response)["client_actions"] or []

        anchor = focused()
        self.assertEqual(split("right", "key", []), [])
        self.assertEqual(focused(), anchor)
        for direction, origin in [("right", "key"), ("down", "key"), ("right", "palette")]:
            before, anchor = blocks(), focused()
            actions = split(direction, origin, ["Shell"])
            new, = blocks() - before
            self.assertEqual(focused(), anchor)
            self.assertEqual(actions, [{"action": "pane.focus", "args": {"direction": direction, "wrap": False}}])
            # Apply the queued move to the private server's real split layout.
            self.rex("api", "call", "-s", sid, "session.focus_direction", json.dumps(actions[0]["args"]))
            self.assertEqual(focused(), new)

    def test_agent_key_recovers_replacement_pane_without_duplicating_tab(self):
        sid = self.choose("main")["selection"]["session_id"]
        original = self.rex("session", "inspect", sid, "--json")["windows"][0]
        self.rex("do", "worktree_split_right", "-s", sid, "-b", original["focused_block_id"],
                 "--args", '{"answers":["Claude"]}', "--json")
        self.rex("block", "close", "-s", sid, original["focused_block_id"])
        before = self.rex("session", "inspect", sid, "--json")["windows"]
        replacement = before[0]["focused_block_id"]
        self.assertNotEqual(replacement, original["focused_block_id"])
        for _ in range(2):
            result = self.rex("do", "worktree_agent", "-s", sid, "--origin", "key",
                              "--args", '{"answers":[]}', "--json")
            self.assertNotIn("tabs", result)
            self.assertEqual(result["selection"]["window_id"], original["window_id"])
            view = self.rex("session", "inspect", sid, "--json")
            self.assertEqual([w["window_id"] for w in view["windows"]], [w["window_id"] for w in before])
            state = self.home / "state/rex/worktrees" / (sid + ".json")
            self.assertEqual(json.loads(state.read_text())["slots"]["Claude"], replacement)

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

    def test_switch_refreshes_in_background_without_live_remote_reads(self):
        local = self.choose("main")["selection"]["session_id"]
        args = json.dumps({"local_id": local, "remote": False, "answers": []})
        cache = self.home / "state/rex/worktrees/sidebar-test-vps.json"
        exe = self.home / "bin/rex"
        exe.parent.mkdir()
        exe.write_text("""#!/bin/sh
echo '{"sessions":[{"label":"test","session_id":"remote"}]}'
""")
        exe.chmod(0o700)

        def picker():
            result = self.rex("do", "worktree_switch", "-s", local, "--args", args, "--json")
            self.assertNotIn("live_reads", result)
            self.assertEqual([w["id"] for w in result["worktrees"]], [local])
            return result

        self.assertTrue(picker()["refresh"])
        for _ in range(100):
            if cache.exists():
                break
            time.sleep(0.02)
        self.assertEqual(json.loads(cache.read_text())["response"]["sessions"][0]["label"], "test")
        self.assertNotIn("refresh", picker())

    def test_remote_worktree_keeps_agent_and_shell_on_its_host(self):
        # Use the private server for the remote transport, including real unplaced
        # blocks. A local session with the same path must keep its own index.
        local = self.choose("main")["selection"]["session_id"]
        binaries = self.home / ".local/bin"
        binaries.mkdir(parents=True)
        for name in ("claude", "codex"):
            (binaries / name).symlink_to("/bin/sleep")

        def remote(sid, action, *answers):
            args = json.dumps({"remote": sid != local, "local_id": local, "answers": list(answers),
                               "focused": str(self.home if sid == base else self.repo)})
            return self.rex("do", action, "-s", sid, "--args", args, "--json")

        base = self.rex("new", "test-vps", "-c", str(self.home), "--json", "--", "/bin/sleep", "120")["session_id"]
        first = remote(base, "worktrees", self.repo.name, "main")
        sid = self.rex("ls", "--json")["sessions"][-1]["session_id"]
        self.assertEqual(first["navigation"], [["session.next"], ["client.tab.goto", 1]])
        self.assertNotEqual(sid, local)
        self.assertEqual(first["tabs"], [{"dir": str(self.repo), "command": [str(binaries / "claude")]},
                                         {"dir": str(self.repo)}])
        self.assertEqual(self.choose("main")["selection"]["session_id"], local)
        self.assertFalse(remote(sid, "worktrees", "main")["navigation"])
        current = remote(sid, "worktree_switch", sid)
        self.assertNotIn("live_reads", current)
        self.assertNotIn("refresh", current)
        self.assertFalse(current["navigation"])
        self.assertNotIn("selection", current)
        self.assertEqual([w["id"] for w in current["worktrees"]], [local, sid])
        self.assertEqual([w["subtitle"].split(" · ")[0] for w in current["worktrees"]], ["Local", "test-vps"])
        self.assertEqual(remote(sid, "worktree_switch", "press Return")["selection"], {"session_id": local})
        cross = remote(local, "worktree_switch", "press Return")
        self.assertEqual(cross["live_reads"], 1)
        self.assertEqual([w["id"] for w in cross["worktrees"]], [sid, local])
        self.assertEqual(cross["navigation"], [["session.next"], ["session.next"]])
        self.assertNotIn("selection", cross)
        for action in ("worktree_editor", "worktree_shell", "worktree_agent"):
            result = remote(sid, action)
            self.assertEqual(result["navigation"], [["client.tab.goto", 1 if action == "worktree_agent" else 2]])
            view = self.rex("session", "inspect", sid, "--json")
            self.assertEqual([w["label"] for w in view["windows"]], ["Claude", "Shell"])
            self.assertEqual(view["active_window_id"], view["windows"][int(action != "worktree_agent")]["window_id"])
        request = {"session_id": sid, "origin": "key", "action": "worktree_split_right",
                   "args": {"remote": True, "local_id": local, "answers": ["Codex"], "focused": str(self.repo)}}
        response = json.loads(self.rex("api", "call", "client.action", json.dumps(request)))
        self.assertEqual(response["client_actions"], [{"action": "pane.focus",
                                                       "args": {"direction": "right", "wrap": False}}])
        split = response["result"]
        self.assertEqual([p["title"] for p in split["programs"]], ["Codex", "Claude", "Shell"])
        self.assertEqual(split["tabs"][0]["command"], [str(binaries / "codex"), "--no-daemon"])
        self.rex("new", "ordinary", "--", "/bin/sleep", "120")
        (self.repo / "node_modules").mkdir()
        created = remote(sid, "worktree_new", "feature/vps", "main")
        self.assertEqual(created["navigation"], [["session.next"], ["session.next"], ["client.tab.goto", 1]])
        other = self.rex("ls", "--json")["sessions"][-1]["session_id"]
        self.assertEqual(remote(other, "worktree_switch", sid)["navigation"],
                         [["session.previous"], ["session.previous"]])
        self.assertEqual(remote(sid, "worktrees", "feature/vps")["navigation"],
                         [["session.next"], ["session.next"]])
        path = Path(created["tabs"][0]["dir"])
        self.assertTrue(path.is_relative_to(self.home / "projects/.worktrees"))
        self.assertEqual(self.git("-C", str(path), "branch", "--show-current"), "feature/vps")
        self.assertTrue((path / "node_modules").is_symlink())
        self.assertTrue((path / "node_modules").samefile(self.repo / "node_modules"))
        self.assertEqual(len(created["tabs"]), 2)
        self.assertEqual(len(self.rex("block", "ls", "-s", sid, "--json")["blocks"]), 3)
        remote(other, "worktree_close", "close")
        self.assertEqual([w["id"] for w in remote(local, "worktree_switch")["worktrees"]], [sid, local])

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
