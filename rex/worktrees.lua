-- Git and terminals follow the focused host. The Mac keeps the picker index.
local workspace_host = require("worktree_host")
local home = os.getenv("HOME")
local state = (os.getenv("XDG_STATE_HOME") or home .. "/.local/state") .. "/rex/worktrees"

local function run(exec, argv, opts)
  local result, err = exec(argv, opts)
  if not result then error(err, 0) end
  if not result.ok then
    error(result.stderr ~= "" and result.stderr or (argv[1] .. " failed"), 0)
  end
  return result.stdout
end

local function git(host, dir, ...)
  return run(host.exec, { "git", "-C", dir, ... })
end

local function call(method, args)
  local result, err = rex.call(method, args)
  if err then error(tostring(err), 0) end
  return result
end

local function ask(prompt, options)
  local answer, why, detail = prompt(options)
  if not answer and why ~= "cancelled" then error(detail or why, 0) end
  return answer
end

local function basename(path)
  return path:match("[^/]+$")
end

local function digest(text)
  return run(rex.exec, { "git", "hash-object", "--stdin" }, { stdin = text, cwd = home }):match("^%x+")
end

local function folder(name, identity)
  local slug = name:gsub("[^%w_-]", "-"):sub(1, 48)
  return slug .. "-" .. digest(identity):sub(1, 8)
end

-- A pane can be on a different machine from the server running this config.
local function current_repo(ctx, host)
  if not ctx.block_id then return end
  local host_id = host.id or call("server.status").host_id
  local blocks = call("session.list_blocks", { session_id = ctx.session_id }).blocks
  for _, block in ipairs(blocks) do
    if block.block_id == ctx.block_id and block.host_id ~= host_id then
      error("Select a terminal on the session’s own host.", 0)
    end
  end
  local process = rex.block.call("com.superlogical.terminal", "process", { block_id = ctx.block_id })
  local cwd = process and process.foreground and process.foreground.cwd
  if cwd then
    local result = host.exec({ "git", "-C", cwd, "rev-parse", "--show-toplevel" })
    if result and result.ok then return (result.stdout:gsub("\n$", "")) end
  end
end

-- Match ~/repo, ~/group/repo and ~/code/org/repo without scanning an entire
-- home directory. A linked worktree has a .git file, not a .git directory.
local function repositories(host)
  local home = host.home
  local items, seen = {}, {}
  local roots = host.roots
  if roots == "" then roots = home end
  for root in roots:gmatch("[^:]+") do
    root = root:gsub("^~/", function() return home .. "/" end)
    if root:sub(1, 1) == "/" then
      local found = host.exec({
        "find", "-H", root, "-mindepth", "1", "-maxdepth", "4",
        "(", "-name", ".git", "-type", "d", "-print0", "-prune", ")", "-o",
        "(", "-name", ".*", "-o", "-name", "node_modules", "-o", "-name", "vendor",
        "-o", "-path", home .. "/Library", "-o", "-path", home .. "/Applications",
        "-o", "-path", home .. "/Desktop", "-o", "-path", home .. "/Documents",
        "-o", "-path", home .. "/Downloads", "-o", "-path", home .. "/Movies",
        "-o", "-path", home .. "/Music", "-o", "-path", home .. "/Pictures", ")", "-prune",
      })
      for path in (found and found.stdout or ""):gmatch("([^%z]+)/%.git%z") do
        if not seen[path] then
          seen[path] = true
          items[#items + 1] = { id = path, title = basename(path), subtitle = path, icon = "folder" }
        end
      end
    end
  end
  table.sort(items, function(a, b)
    if a.title == b.title then return a.id < b.id end
    return a.title < b.title
  end)
  return items
end

local function choose_repo(host)
  local home = host.home
  local items = repositories(host)
  items[#items + 1] = { id = "path", title = "Enter repository path…" }
  local dir = ask(rex.ui.pick, { title = "Choose repository", items = items })
  if dir ~= "path" then return dir end
  dir = ask(rex.ui.input, { title = "Repository path", value = home .. "/" })
  if dir then
    dir = dir:gsub("^~/", function() return home .. "/" end)
    if dir:sub(1, 1) ~= "/" then error("Enter an absolute path or use ~/.", 0) end
  end
  return dir
end

local function worktrees(host, repo)
  local trees = {}
  for record in git(host, repo, "worktree", "list", "--porcelain", "-z"):gmatch("(.-)%z%z") do
    local path = record:match("^worktree ([^%z]+)")
    local branch = record:match("%zbranch refs/heads/([^%z]+)")
    local head = record:match("%zHEAD (%x+)")
    if head and not record:match("%zprunable") then
      trees[#trees + 1] = { path = path, branch = branch, title = branch or ("Detached " .. head:sub(1, 8)) }
    end
  end
  if not trees[1] then error("No available Git checkout in " .. repo, 0) end
  return trees
end

local agents = { Claude = true, Codex = true }
local function executable(host, name)
  if host.remote then
    return host.programs[name] or error(name .. " is not installed on the selected host.", 0)
  end
  local path = home .. "/.local/bin/" .. name
  local found = rex.exec({ "test", "-x", path })
  return found and found.ok and path or name
end

local function tab(host, dir, label)
  local command
  if label == "Claude" then command = { executable(host, "claude") }
  elseif label == "Codex" then command = { executable(host, "codex"), "--no-daemon" }
  elseif label == "Neovim" and not host.remote then command = { "nvim" }
  elseif label ~= "Shell" then error("Unknown program", 0) end
  return {
    window_label = label,
    layout = rex.layout.block {
      label = label,
      flavor = "com.superlogical.terminal.shell",
      options = { cwd = dir, command = command },
    },
  }
end

-- Keep the original checkout -> session file compatible with older dotfiles.
local function read_session(id)
  if not id then return end
  local f = io.open(state .. "/" .. id .. ".json", "r")
  if not f then return end
  local data = f:read("*a")
  f:close()
  return rex.json.decode(data)
end

local function save_session(id, info)
  local path = state .. "/" .. id .. ".json"
  local f = assert(io.open(path .. ".tmp", "w"))
  assert(f:write(rex.json.encode(info)))
  assert(f:close())
  assert(os.rename(path .. ".tmp", path))
end

-- Cache only session IDs, labels and their sidebar order on the Mac.
local bundled = "/Applications/Rex.app/Contents/Helpers/Rex Server.rex/Contents/MacOS/rex"
local function cache_key(label)
  return "sidebar-" .. label:gsub("[^%w.%-]", function(c) return ("_%02x"):format(c:byte()) end)
end

local function remember_sessions(label, sessions)
  save_session(cache_key(label), { updated = os.time(), response = { sessions = sessions or {} } })
  return sessions or {}
end

-- Refresh at most one request per host at a time. Never overwrite a newer
-- list saved by a foreground open/close while the command was running.
local refresh = [=[
umask 077
file=$1
lock=$file.refresh
mkdir "$lock" 2>/dev/null || exit 0
trap 'rm -f "$lock/start" "$lock/list" "$lock/new"; rmdir "$lock"' EXIT
: > "$lock/start"
exe=$(command -v rex) || exe=$3
"$exe" --autostart=false --timeout 8s -S "$2" ls --json > "$lock/list" || exit 1
[ "$file" -nt "$lock/start" ] && exit 0
printf '{"updated":%s,"response":%s}\n' "$(date +%s)" "$(cat "$lock/list")" > "$lock/new" &&
  mv "$lock/new" "$file"
]=]

local function cached_sessions(label)
  local key = cache_key(label)
  local cache = read_session(key)
  if not cache or os.time() - cache.updated >= 30 then
    rex.exec.start({ "/bin/sh", "-c", refresh, "rex-refresh", state .. "/" .. key .. ".json", label, bundled },
      { detach = true })
  end
  return cache and cache.response.sessions or {}
end

-- Older sessions have only a directory index. The first shortcut can inspect
-- the windows once the client is attached to the selected session.
local function load_slots(id, info)
  if info.slots then return end
  local slots = {}
  for _, w in ipairs(call("session.view", { session_id = id }).windows) do
    local name = w.label
    if agents[name] or name == "Neovim" or name == "Shell" then
      slots[name] = w.focused_block_id
    end
  end
  info.agent = slots.Codex and not slots.Claude and "Codex" or "Claude"
  info.slots = slots
  save_session(id, info)
end

local function checkout_key(host, dir)
  local identity = run(host.exec, { "ls", "-di", dir })
  return digest(host.remote and (host.id .. "\n" .. identity) or identity)
end

local function check_directory(host, info)
  if host.id ~= info.host_id or checkout_key(host, info.dir) ~= info.key
      or git(host, info.dir, "rev-parse", "--show-toplevel") ~= info.dir .. "\n" then
    error("Checkout changed. Reopen it from Open Worktree.", 0)
  end
end

-- The Mac resolves queued session.select IDs on the local server. Use the
-- sidebar order for remote destinations, counting ordinary sessions too.
local function step_sessions(sessions, source, target)
  local from, to
  for i, s in ipairs(sessions) do
    if s.session_id == source then from = i end
    if s.session_id == target then to = i end
  end
  if not from or not to then error("Session closed. Reopen the worktree picker.", 0) end
  local action = to > from and "session.next" or "session.previous"
  for _ = 1, math.abs(to - from) do rex.client.queue(action) end
end

local function select_session(host, id, window)
  if not host.remote then
    return rex.client.queue("session.select", { session_id = id, window_id = window })
  end
  if id ~= host.session_id then
    local sessions = remember_sessions(host.server, call("session.list").sessions)
    step_sessions(sessions, host.session_id, id)
    -- Only brand-new sessions request a tab here. The agent is first and
    -- the new session cannot be inspected until the client attaches.
    if window then rex.client.queue("client.tab.goto", { index = 1 }) end
    return
  end
  if window then
    -- A restored or moved pane need not be at its original tab number.
    for index, tab in ipairs(call("session.view", { session_id = id }).windows) do
      if tab.window_id == window then
        return rex.client.queue("client.tab.goto", { index = index })
      end
    end
    error("The selected tab was closed.", 0)
  end
end

-- The checkout index doubles as the recency list. Record both ends so the
-- worktree we just left comes first even if we reached it from the sidebar.
local function mark_recent(id)
  if not id then return end
  local ok, info = pcall(read_session, id)
  if ok and info and info.key and info.key:match("^%x+$") then
    rex.exec({ "touch", "-c", state .. "/" .. info.key })
  end
end

local function open_tree(host, main, tree)
  local dir = tree.path
  local common = git(host, main, "rev-parse", "--path-format=absolute", "--git-common-dir")
  -- Rex falls back to HOME for missing directories. Recheck after the picker.
  if git(host, dir, "rev-parse", "--path-format=absolute", "--show-toplevel", "--git-common-dir")
      ~= dir .. "\n" .. common then
    error("Checkout changed. Reopen the worktree picker.", 0)
  end

  -- A label can change. Include the directory inode in case a path gets reused.
  local key = checkout_key(host, dir)
  run(rex.exec, { "mkdir", "-p", state })
  local file = state .. "/" .. key
  local saved = io.open(file, "r")
  local previous
  if saved then
    previous = saved:read("*l")
    saved:close()
    for _, session in ipairs(call("session.list").sessions or {}) do
      if session.session_id == previous then
        if not read_session(previous) then
          save_session(previous, { dir = dir, host_id = host.id, key = key })
        end
        select_session(host, previous)
        mark_recent(host.session_id)
        mark_recent(previous)
        return
      end
    end
  end

  local label = basename(main) .. "/" .. tree.title
  if #label > 128 then label = folder(basename(main), main) .. "/" .. folder(tree.title, dir) end
  local names = host.remote and { "Claude", "Shell" } or { "Claude", "Neovim", "Shell" }
  local tabs = {}
  for i, name in ipairs(names) do tabs[i] = tab(host, dir, name) end
  local created = call("session.create", {
    label = label,
    idempotency_key = key .. (previous or ""),
    initial_windows = tabs,
  })
  mark_recent(host.session_id)
  local output = assert(io.open(file, "w"))
  assert(output:write(created.session_id, "\n"))
  assert(output:close())
  local windows = created.initial_windows
  local slots = {}
  for i, name in ipairs(names) do slots[name] = windows[i].block_ids[1] end
  save_session(created.session_id, { dir = dir, host_id = host.id, key = key, slots = slots })
  select_session(host, created.session_id, windows[1].window_id)
end

-- Run once on the checkout's host, before starting the agent. Use Git's
-- manifest list to find nested packages without walking dependency trees.
local link_dependencies = [=[
import os, subprocess, sys
from pathlib import Path

main, tree = map(Path, sys.argv[1:])
python = (".venv", "venv")
modules = {
    "package.json": ("node_modules",),
    "pyproject.toml": python, "requirements.txt": python, "Pipfile": python,
    "setup.py": python, "setup.cfg": python,
    "composer.json": ("vendor",), "Gemfile": ("vendor/bundle",),
}
patterns = list(modules) + ["*/" + name for name in modules]
files = subprocess.check_output(["git", "ls-files", "-z", "--", *patterns], cwd=tree)
paths = {Path("node_modules")}
for raw in files.split(b"\0"):
    if raw:
        manifest = Path(os.fsdecode(raw))
        paths.update(manifest.parent / name for name in modules.get(manifest.name, ()))

for rel in sorted(paths):
    src, dst = main / rel, tree / rel
    try:
        if not src.is_dir() or os.path.lexists(dst):
            continue
        # A branch can replace a package's parent with a symlink.
        if src.resolve() != src or dst.parent.resolve() != dst.parent:
            continue
        # Never expose code tracked only on the main branch as dependencies.
        if subprocess.check_output(["git", "--literal-pathspecs", "ls-files", "-z", "--", str(rel)], cwd=main):
            continue
        dst.parent.mkdir(parents=True, exist_ok=True)
        dst.symlink_to(src, target_is_directory=True)
    except (OSError, RuntimeError, subprocess.CalledProcessError) as exc:
        print(f"Could not link {rel}: {exc}", file=sys.stderr)
]=]

local function create_tree(host, repo, trees)
  local main = trees[1].path
  local branch = ask(rex.ui.input, { title = "New worktree in " .. basename(main), placeholder = "Branch name" })
  if not branch then return end
  if git(host, repo, "check-ref-format", "--branch", branch) ~= branch .. "\n" then
    error("Enter a literal branch name.", 0)
  end
  for _, tree in ipairs(trees) do
    if tree.branch == branch then return open_tree(host, main, tree) end
  end

  local bases = { { id = "HEAD", title = "Current commit", icon = "branch" } }
  local existing = false
  for name in git(host, repo, "for-each-ref", "--format=%(refname:strip=2)", "refs/heads"):gmatch("[^\n]+") do
    if name == branch then existing = true end
    bases[#bases + 1] = { id = "refs/heads/" .. name, title = name, icon = "branch" }
  end
  local dir = host.home .. "/projects/.worktrees/" .. folder(basename(main), main) .. "/" .. folder(branch, branch)
  if existing then
    git(host, repo, "worktree", "add", "--", dir, branch)
  else
    local base = ask(rex.ui.pick, { title = "Create " .. branch .. " from…", items = bases })
    if not base then return end
    git(host, repo, "worktree", "add", "-b", branch, "--", dir, base)
  end
  -- Use Git's canonical path, including when ~/projects is a symlink.
  for _, tree in ipairs(worktrees(host, repo)) do
    if tree.branch == branch then
      local result, err = host.exec({ "python3", "-I", "-c", link_dependencies, main, tree.path })
      if not result or not result.ok or result.stderr ~= "" then
        rex.log("Worktree dependency links", result and result.stderr or tostring(err))
      end
      return open_tree(host, main, tree)
    end
  end
  error("Could not find the new checkout. Reopen the worktree picker.", 0)
end

local function open_picker(ctx, create)
  local host = workspace_host(ctx)
  local repo = current_repo(ctx, host) or choose_repo(host)
  while repo do
    local trees = worktrees(host, repo)
    if create then return create_tree(host, repo, trees) end

    local items = {}
    for _, tree in ipairs(trees) do
      items[#items + 1] = { id = tree.path, title = tree.title, subtitle = tree.path, icon = "branch" }
    end
    items[#items + 1] = { id = "new", title = "New worktree…", icon = "plus" }
    items[#items + 1] = { id = "repo", title = "Switch repository…", icon = "folder" }
    local choice = ask(rex.ui.pick, { title = basename(trees[1].path) .. " worktrees", items = items })
    if not choice then return end
    if choice == "new" then return create_tree(host, repo, trees) end
    for _, tree in ipairs(trees) do
      if choice == tree.path then return open_tree(host, trees[1].path, tree) end
    end
    repo = choose_repo(host)
  end
end

rex.action {
  name = "worktrees", title = "Open Worktree…", category = "Git",
  run = function(ctx) open_picker(ctx, false) end,
}

rex.action {
  name = "worktree_new", title = "New Worktree…", category = "Git",
  run = function(ctx) open_picker(ctx, true) end,
}

local function process(id)
  local result = rex.block.call("com.superlogical.terminal", "process", { block_id = id })
  return result
end

-- The first choice on a split is the other agent. A fresh worktree starts with Claude.
local function choose(title, complement, include_tools, remote)
  local items = {}
  local function add(name) items[#items + 1] = { id = name, title = name } end
  if complement then add("Codex"); add("Claude")
  else add("Claude"); add("Codex") end
  if include_tools then add("Shell") end
  if include_tools and not remote then add("Neovim") end
  return ask(rex.ui.pick, { title = title, items = items })
end

local function session_pane(ctx, host)
  if not ctx.block_id then return end
  local host_id = host.id or call("server.status").host_id
  for _, b in ipairs(call("session.list_blocks", { session_id = ctx.session_id }).blocks) do
    if b.block_id == ctx.block_id and b.host_id == host_id and b.creator_name == "com.superlogical.terminal" then
      return b, process(b.block_id)
    end
  end
end

local function split(ctx, down)
  local host = workspace_host(ctx)
  local b, p = session_pane(ctx, host)
  if not b then
    return rex.client.queue("pane.split", { direction = down and "down" or "right" })
  end
  local info = read_session(ctx.session_id)
  if info then load_slots(ctx.session_id, info) end
  local fg = p and p.foreground
  local dir = info and info.dir or (fg and fg.cwd)
  if not dir then error("No working directory for this pane.", 0) end
  local program = fg and (fg.invoked_path or fg.path or fg.name) or ""
  local claude = b.label == "Claude" or (info and info.slots.Claude == ctx.block_id)
      or program:lower():find("claude", 1, true)
  local name = choose(down and "Split below" or "Split right", claude, true, host.remote)
  if not name then return end
  if info then check_directory(host, info) end
  -- After the picker closes, Rex.app restores keyboard focus to the anchor.
  -- Let the client move once from that pane, even in a nested split.
  local client_focus = ctx.client_id and (ctx.origin == "key" or ctx.origin == "palette")
  call("session.new_split", {
    session_id = ctx.session_id, anchor_id = ctx.block_id,
    direction = down and "vertical" or "horizontal", side = "after",
    layout = tab(host, dir, name).layout, focus = not client_focus,
  })
  if client_focus then
    rex.client.queue("pane.focus", { direction = down and "down" or "right", wrap = false })
  end
end

local function is_agent_process(p, role)
  if not p then return false end
  for _, field in ipairs({ "invoked_path", "script", "name", "path", "argv0" }) do
    local exe = p[field] and basename(p[field])
    if exe and exe:lower():gsub("%.js$", "") == role:lower() then return true end
  end
  return false
end

local function show_slot(ctx, number, pick)
  local id = ctx.session_id
  local host = workspace_host(ctx)
  local info = read_session(id)
  if info and info.host_id ~= host.id then error("This worktree belongs to another host.", 0) end
  if not info then
    if not pick then return rex.client.queue("client.tab.goto", { index = number }) end
    local _, p = session_pane(ctx, host)
    if not p or not p.foreground then error("Choose a terminal on this host first.", 0) end
    local name = choose("Open agent")
    if not name then return end
    local args = tab(host, p.foreground.cwd, name)
    args.session_id = id
    call("session.new_window", args)
    return
  end
  load_slots(id, info)
  -- Keep Option-3 as a shell alias for muscle memory on two-tab hosts.
  if host.remote and number == 3 then number = 2 end
  local name = number == 1 and (info.agent or "Claude")
      or (number == 2 and not host.remote and "Neovim" or "Shell")
  if pick then
    name = choose("Choose worktree agent")
    if not name then return end
  end

  -- Check membership before focusing. A tab may have been renamed, split or closed.
  local placed = {}
  local blocks = call("session.list_blocks", { session_id = id }).blocks
  for _, b in ipairs(blocks) do
    if b.window_id then placed[b.block_id] = b.window_id end
  end
  local function alive(p)
    -- A failed process lookup isn't evidence that the pane exited.
    return not p or not p.last_exit or p.foreground or p.child
  end
  local function running(role)
    local saved = info.slots[role]
    if placed[saved] and alive(process(saved)) then return saved end
    if not agents[role] then return end

    -- Closing one side of a split can leave a replacement agent in the
    -- original tab. Prefer its pane label, then check renamed terminals.
    for _, b in ipairs(blocks) do
      if b.window_id and b.label == role and alive(process(b.block_id)) then return b.block_id end
    end
    for _, b in ipairs(blocks) do
      if b.window_id and b.creator_name == "com.superlogical.terminal" then
        local p = process(b.block_id)
        if p and (is_agent_process(p.foreground, role) or is_agent_process(p.child, role)) then
          return b.block_id
        end
      end
    end
  end
  local block = running(name)
  if number == 1 and name ~= "Claude" and not pick and not block then
    name = "Claude"
    block = running(name)
  end
  local window = placed[block]
  local recovered = block and info.slots[name] ~= block
  if block then
    call("session.focus_block", { session_id = id, block_id = block })
    if recovered then info.slots[name] = block end
  else
    check_directory(host, info)
    local args = tab(host, info.dir, name)
    args.session_id = id
    local created = call("session.new_window", args)
    window = created.window_id
    info.slots[name] = created.block_ids[1]
  end
  local changed = not block or (number == 1 and name ~= (info.agent or "Claude"))
  if number == 1 and changed then
    -- Keep a second live agent accessible without displacing the editor or shell.
    local old = placed[info.slots[info.agent or "Claude"]]
    if old and old ~= window then
      call("session.move_window", { session_id = id, window_id = old })
    end
    info.agent = name
  end
  if changed or recovered then save_session(id, info) end
  if changed then
    local windows = call("session.view", { session_id = id }).windows
    local before = windows[number]
    if before and before.window_id ~= window then
      call("session.move_window", { session_id = id, window_id = window, before_window_id = before.window_id })
    end
  end
  -- Server focus and the tab shown by the Mac client can differ.
  if ctx.client_id then
    select_session(host, id, window)
    mark_recent(id)
  end
end

local function shortcut(key, name, title, fn)
  rex.action { name = name, title = title, category = "Worktree", run = fn }
  rex.bind(key, name)
end

-- rex.call follows the focused session. rex.exec still runs on the Mac,
-- which lets a VPS tab include the Mac's sessions in the same picker.
local function local_sessions(ctx)
  if not ctx.server then return call("session.list").sessions end
  for _, exe in ipairs({ "rex", bundled }) do
    local result = rex.exec({ exe, "--autostart=false", "ls", "--json" })
    if result and result.ok then return assert(rex.json.decode(result.stdout)).sessions end
  end
  error("Could not list local Rex sessions.", 0)
end

local function sidebar(ctx, live)
  local ordered = {}
  local function append(label, sessions)
    for _, s in ipairs(sessions or {}) do
      ordered[#ordered + 1] = { session_id = s.session_id, label = s.label, server = label }
    end
  end
  append(nil, local_sessions(ctx))
  local labels, seen = rex.servers() or {}, {}
  if ctx.server then labels[#labels + 1] = ctx.server end
  for _, label in ipairs(labels) do
    if not seen[label] then
      seen[label] = true
      if live then
        local response, err
        if label == ctx.server then response = call("session.list")
        else response, err = rex.server(label).call("session.list") end
        if not response then error(tostring(err), 0) end
        append(label, remember_sessions(label, response.sessions))
      else
        append(label, cached_sessions(label))
      end
    end
  end
  return ordered
end

local function switch_worktree(ctx)
  local mac = workspace_host({})
  local active = {}
  for _, session in ipairs(sidebar(ctx)) do
    local ok, info = pcall(read_session, session.session_id)
    if ok and type(info) == "table" and info.key and info.dir
        and (info.host_id ~= nil) == (session.server ~= nil) then
      active[info.key] = { session = session, info = info }
    end
  end

  -- Keep the current checkout accessible but never ahead of the previous one.
  local items, targets, titles, current = {}, {}, {}, nil
  local files = next(active) and rex.exec({ "ls", "-1t" }, { cwd = state })
  for key in (files and files.stdout or ""):gmatch("[^\n]+") do
    local target = active[key]
    if target then
      local dir, s = target.info.dir, target.session
      if not s.server and not titles[dir] then
        local found, trees = pcall(worktrees, mac, dir)
        if found then
          for _, tree in ipairs(trees) do
            titles[tree.path] = basename(trees[1].path) .. "/" .. tree.title
          end
        end
      end
      local title = s.server and s.label or titles[dir]
      if title then
        targets[s.session_id] = target
        local item = { id = s.session_id, title = title,
          subtitle = (s.server or "Local") .. " · " .. dir, icon = "branch" }
        if s.session_id == ctx.session_id then
          item.detail = "Current"
          current = item
        else
          items[#items + 1] = item
        end
      end
    end
  end
  if current then items[#items + 1] = current end
  if #items == 0 then error("No open worktrees. Use Open Worktree… first.", 0) end
  local id = ask(rex.ui.pick, { title = "Switch Worktree", items = items })
  if not id or id == ctx.session_id then return end
  local target = targets[id]
  if not target.session.server then
    check_directory(mac, target.info)
    select_session(mac, id)
  elseif target.session.server == ctx.server then
    local sessions = remember_sessions(ctx.server, call("session.list").sessions)
    step_sessions(sessions, ctx.session_id, id)
  else
    step_sessions(sidebar(ctx, true), ctx.session_id, id)
  end
  mark_recent(ctx.session_id)
  mark_recent(id)
end

shortcut("alt+w", "worktree_switch", "Switch Worktree…", switch_worktree)
shortcut("alt+[Digit1]", "worktree_agent", "Focus or Start Agent", function(ctx) show_slot(ctx, 1) end)
shortcut("alt+[Digit2]", "worktree_editor", "Focus or Start Neovim or Remote Shell", function(ctx) show_slot(ctx, 2) end)
shortcut("alt+[Digit3]", "worktree_shell", "Focus or Start Shell", function(ctx) show_slot(ctx, 3) end)
rex.action {
  name = "worktree_choose_agent", title = "Choose Worktree Agent…", category = "Worktree",
  run = function(ctx) show_slot(ctx, 1, true) end,
}
rex.unbind("cmd+d")
rex.unbind("cmd+shift+d")
shortcut("alt+v", "worktree_split_right", "Split Right With…", function(ctx) split(ctx, false) end)
shortcut("alt+shift+v", "worktree_split_down", "Split Below With…", function(ctx) split(ctx, true) end)
shortcut("cmd+ctrl+w", "worktree_close", "Close Worktree Session…", function(ctx)
  local id = ctx.session_id
  if not id then error("Choose a session first.", 0) end
  local view = call("session.view", { session_id = id })
  local choice = ask(rex.ui.pick, {
    title = "Close " .. view.label .. "?",
    items = {
      { id = "cancel", title = "Cancel" },
      { id = "close", title = "Close all tabs and programs", subtitle = "Keep the Git worktree and files on disk" },
    },
  })
  if choice == "close" then
    call("session.destroy", { session_id = id, undoable = true })
    if ctx.server then
      local remaining = {}
      for _, s in ipairs(cached_sessions(ctx.server)) do
        if s.session_id ~= id then remaining[#remaining + 1] = s end
      end
      remember_sessions(ctx.server, remaining)
    end
  end
end)
