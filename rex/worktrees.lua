-- One Rex session per local Git checkout. Tabs are identified by pane ID, not position.
local home = os.getenv("HOME")
local projects = home .. "/projects"
local state = (os.getenv("XDG_STATE_HOME") or home .. "/.local/state") .. "/rex/worktrees"

local function run(argv, opts)
  local result, err = rex.exec(argv, opts)
  if not result then error(err, 0) end
  if not result.ok then
    error(result.stderr ~= "" and result.stderr or (argv[1] .. " failed"), 0)
  end
  return result.stdout
end

local function git(dir, ...)
  return run({ "git", "-C", dir, ... })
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
  return run({ "git", "hash-object", "--stdin" }, { stdin = text, cwd = home }):match("^%x+")
end

local function folder(name, identity)
  local slug = name:gsub("[^%w_-]", "-"):sub(1, 48)
  return slug .. "-" .. digest(identity):sub(1, 8)
end

-- A pane can be on a different machine from the server running this config.
local function current_repo(ctx)
  if ctx.server then error("Open Worktrees from a local Rex session.", 0) end
  if not ctx.block_id then return end
  local host = call("server.status").host_id
  local blocks = call("session.list_blocks", { session_id = ctx.session_id }).blocks
  for _, block in ipairs(blocks) do
    if block.block_id == ctx.block_id and block.host_id ~= host then
      error("Open Worktrees from a local terminal.", 0)
    end
  end
  local process = rex.block.call("com.superlogical.terminal", "process", { block_id = ctx.block_id })
  local cwd = process and process.foreground and process.foreground.cwd
  if cwd then
    local result = rex.exec({ "git", "-C", cwd, "rev-parse", "--show-toplevel" })
    if result and result.ok then return (result.stdout:gsub("\n$", "")) end
  end
end

-- Match ~/repo, ~/group/repo and ~/code/org/repo without scanning an entire
-- home directory. A linked worktree has a .git file, not a .git directory.
local function repositories()
  local items, seen = {}, {}
  local roots = os.getenv("REX_REPO_ROOTS") or ""
  if roots == "" then roots = home end
  for root in roots:gmatch("[^:]+") do
    root = root:gsub("^~/", function() return home .. "/" end)
    if root:sub(1, 1) == "/" then
      local found = rex.exec({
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

local function choose_repo()
  local items = repositories()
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

local function worktrees(repo)
  local trees = {}
  for record in git(repo, "worktree", "list", "--porcelain", "-z"):gmatch("(.-)%z%z") do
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
local function executable(name)
  local path = home .. "/.local/bin/" .. name
  local found = rex.exec({ "test", "-x", path })
  return found and found.ok and path or name
end

local function tab(dir, label)
  local command
  if label == "Claude" then command = { executable("claude") }
  elseif label == "Codex" then command = { executable("codex"), "--no-daemon" }
  elseif label == "Neovim" then command = { "nvim" }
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

local function check_directory(info)
  if digest(run({ "ls", "-di", info.dir })) ~= info.key
      or git(info.dir, "rev-parse", "--show-toplevel") ~= info.dir .. "\n" then
    error("Checkout changed. Reopen it from Open Worktree.", 0)
  end
end

local function open_tree(main, tree)
  local dir = tree.path
  local common = git(main, "rev-parse", "--path-format=absolute", "--git-common-dir")
  -- Rex falls back to HOME for missing directories. Recheck after the picker.
  if git(dir, "rev-parse", "--path-format=absolute", "--show-toplevel", "--git-common-dir")
      ~= dir .. "\n" .. common then
    error("Checkout changed. Reopen the worktree picker.", 0)
  end

  -- A label can change. Include the directory inode in case a path gets reused.
  local key = digest(run({ "ls", "-di", dir }))
  run({ "mkdir", "-p", state })
  local file = state .. "/" .. key
  local saved = io.open(file, "r")
  local previous
  if saved then
    previous = saved:read("*l")
    saved:close()
    for _, session in ipairs(call("session.list").sessions or {}) do
      if session.session_id == previous then
        if not read_session(previous) then
          save_session(previous, { dir = dir, key = key })
        end
        rex.client.queue("session.select", { session_id = previous })
        return
      end
    end
  end

  local label = basename(main) .. "/" .. tree.title
  if #label > 128 then label = folder(basename(main), main) .. "/" .. folder(tree.title, dir) end
  local created = call("session.create", {
    label = label,
    idempotency_key = key .. (previous or ""),
    initial_windows = {
      tab(dir, "Claude"),
      tab(dir, "Neovim"),
      tab(dir, "Shell"),
    },
  })
  local output = assert(io.open(file, "w"))
  assert(output:write(created.session_id, "\n"))
  assert(output:close())
  local windows = created.initial_windows
  save_session(created.session_id, { dir = dir, key = key, slots = {
    Claude = windows[1].block_ids[1], Neovim = windows[2].block_ids[1], Shell = windows[3].block_ids[1],
  } })
  rex.client.queue("session.select", {
    session_id = created.session_id,
    window_id = created.initial_windows[1].window_id,
  })
end

local function create_tree(repo, trees)
  local main = trees[1].path
  local branch = ask(rex.ui.input, { title = "New worktree in " .. basename(main), placeholder = "Branch name" })
  if not branch then return end
  if git(repo, "check-ref-format", "--branch", branch) ~= branch .. "\n" then
    error("Enter a literal branch name.", 0)
  end
  for _, tree in ipairs(trees) do
    if tree.branch == branch then return open_tree(main, tree) end
  end

  local bases = { { id = "HEAD", title = "Current commit", icon = "branch" } }
  local existing = false
  for name in git(repo, "for-each-ref", "--format=%(refname:strip=2)", "refs/heads"):gmatch("[^\n]+") do
    if name == branch then existing = true end
    bases[#bases + 1] = { id = "refs/heads/" .. name, title = name, icon = "branch" }
  end
  local dir = projects .. "/.worktrees/" .. folder(basename(main), main) .. "/" .. folder(branch, branch)
  if existing then
    git(repo, "worktree", "add", "--", dir, branch)
  else
    local base = ask(rex.ui.pick, { title = "Create " .. branch .. " from…", items = bases })
    if not base then return end
    git(repo, "worktree", "add", "-b", branch, "--", dir, base)
  end
  -- Use Git's canonical path, including when ~/projects is a symlink.
  for _, tree in ipairs(worktrees(repo)) do
    if tree.branch == branch then return open_tree(main, tree) end
  end
  error("Could not find the new checkout. Reopen the worktree picker.", 0)
end

local function open_picker(ctx, create)
  local repo = current_repo(ctx) or choose_repo()
  while repo do
    local trees = worktrees(repo)
    if create then return create_tree(repo, trees) end

    local items = {}
    for _, tree in ipairs(trees) do
      items[#items + 1] = { id = tree.path, title = tree.title, subtitle = tree.path, icon = "branch" }
    end
    items[#items + 1] = { id = "new", title = "New worktree…", icon = "plus" }
    items[#items + 1] = { id = "repo", title = "Switch repository…", icon = "folder" }
    local choice = ask(rex.ui.pick, { title = basename(trees[1].path) .. " worktrees", items = items })
    if not choice then return end
    if choice == "new" then return create_tree(repo, trees) end
    for _, tree in ipairs(trees) do
      if choice == tree.path then return open_tree(trees[1].path, tree) end
    end
    repo = choose_repo()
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
local function choose(title, complement, include_tools)
  local items = {}
  local function add(name) items[#items + 1] = { id = name, title = name } end
  if complement then add("Codex"); add("Claude")
  else add("Claude"); add("Codex") end
  if include_tools then add("Shell"); add("Neovim") end
  return ask(rex.ui.pick, { title = title, items = items })
end

local function local_pane(ctx)
  if ctx.server or not ctx.block_id then return end
  local host = call("server.status").host_id
  for _, b in ipairs(call("session.list_blocks", { session_id = ctx.session_id }).blocks) do
    if b.block_id == ctx.block_id and b.host_id == host and b.creator_name == "com.superlogical.terminal" then
      return b, process(b.block_id)
    end
  end
end

local function split(ctx, down)
  local b, p = local_pane(ctx)
  if not b then
    return rex.client.queue("pane.split", { direction = down and "down" or "right" })
  end
  local info = read_session(ctx.session_id)
  if info then load_slots(ctx.session_id, info) end
  local fg = p and p.foreground
  local dir = info and info.dir or (fg and fg.cwd)
  if not dir then error("No local working directory for this pane.", 0) end
  local program = fg and (fg.invoked_path or fg.path or fg.name) or ""
  local claude = b.label == "Claude" or (info and info.slots.Claude == ctx.block_id)
      or program:lower():find("claude", 1, true)
  local name = choose(down and "Split below" or "Split right", claude, true)
  if not name then return end
  if info then check_directory(info) end
  call("session.new_split", {
    session_id = ctx.session_id, anchor_id = ctx.block_id,
    direction = down and "vertical" or "horizontal", side = "after",
    layout = tab(dir, name).layout, focus = true,
  })
end

local function show_slot(ctx, number, pick)
  local id = ctx.session_id
  local info = not ctx.server and read_session(id)
  if not info then
    if not pick then return rex.client.queue("client.tab.goto", { index = number }) end
    local _, p = local_pane(ctx)
    if not p or not p.foreground then error("Choose a local terminal first.", 0) end
    local name = choose("Open agent")
    if not name then return end
    local args = tab(p.foreground.cwd, name)
    args.session_id = id
    call("session.new_window", args)
    return
  end
  load_slots(id, info)
  local name = ({ info.agent or "Claude", "Neovim", "Shell" })[number]
  if pick then
    name = choose("Choose worktree agent")
    if not name then return end
  end

  -- Check membership before focusing. A tab may have been renamed, split or closed.
  local placed = {}
  for _, b in ipairs(call("session.list_blocks", { session_id = id }).blocks) do
    if b.window_id then placed[b.block_id] = b.window_id end
  end
  local function running(role)
    local block = info.slots[role]
    if not placed[block] then return end
    local p = process(block)
    if p and (p.foreground or not p.last_exit) then return block end
  end
  local block = running(name)
  if number == 1 and name ~= "Claude" and not pick and not block then
    name = "Claude"
    block = running(name)
  end
  local window = placed[block]
  if block then
    call("session.focus_block", { session_id = id, block_id = block })
  else
    check_directory(info)
    local args = tab(info.dir, name)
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
  if changed then
    save_session(id, info)
    local windows = call("session.view", { session_id = id }).windows
    local before = windows[number]
    if before and before.window_id ~= window then
      call("session.move_window", { session_id = id, window_id = window, before_window_id = before.window_id })
    end
  end
  -- Server focus and the tab shown by the Mac client can differ. Select by
  -- stable ID even when a renamed or recreated tab has changed position.
  if ctx.client_id then
    rex.client.queue("session.select", { session_id = id, window_id = window })
  end
end

local function shortcut(key, name, title, fn)
  rex.action { name = name, title = title, category = "Worktree", run = fn }
  rex.bind(key, name)
end

local function switch_worktree()
  local active = {}
  for _, session in ipairs(call("session.list").sessions or {}) do
    local ok, info = pcall(read_session, session.session_id)
    if ok and type(info) == "table" and info.key and info.dir then
      active[info.key] = { id = session.session_id, info = info }
    end
  end

  -- Only the checkout index is written at open time. Pane assignments can
  -- change later, and Rex lets users rename and reorder sessions.
  local items, targets, titles = {}, {}, {}
  local files = next(active) and rex.exec({ "ls", "-1t" }, { cwd = state })
  for key in (files and files.stdout or ""):gmatch("[^\n]+") do
    local target = active[key]
    if target then
      local dir = target.info.dir
      if not titles[dir] then
        local found, trees = pcall(worktrees, dir)
        if found then
          for _, tree in ipairs(trees) do
            titles[tree.path] = basename(trees[1].path) .. "/" .. tree.title
          end
        end
      end
      if titles[dir] and not targets[dir] then
        targets[dir] = target
        items[#items + 1] = { id = dir, title = titles[dir], subtitle = dir, icon = "branch" }
      end
    end
  end
  if #items == 0 then error("No open worktrees. Use Open Worktree… first.", 0) end
  local dir = ask(rex.ui.pick, { title = "Switch Worktree", items = items })
  if not dir then return end
  local target = targets[dir]
  check_directory(target.info)
  rex.client.queue("session.select", { session_id = target.id })
end

shortcut("alt+w", "worktree_switch", "Switch Worktree…", switch_worktree)
shortcut("alt+[Digit1]", "worktree_agent", "Focus or Start Agent", function(ctx) show_slot(ctx, 1) end)
shortcut("alt+[Digit2]", "worktree_editor", "Focus or Start Neovim", function(ctx) show_slot(ctx, 2) end)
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
  if not id or ctx.server then error("Choose a local session first.", 0) end
  local view = call("session.view", { session_id = id })
  local choice = ask(rex.ui.pick, {
    title = "Close " .. view.label .. "?",
    items = {
      { id = "cancel", title = "Cancel" },
      { id = "close", title = "Close all tabs and programs", subtitle = "Keep the Git worktree and files on disk" },
    },
  })
  if choice == "close" then call("session.destroy", { session_id = id, undoable = true }) end
end)
