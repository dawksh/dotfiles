-- One Rex session per local Git checkout. Nothing runs until a palette action.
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

local function choose_repo()
  local items = {}
  local found = rex.exec({ "find", projects, "-mindepth", "2", "-maxdepth", "2", "-name", ".git", "-print0" })
  if found then
    for path in found.stdout:gmatch("([^%z]+)/%.git%z") do
      items[#items + 1] = { id = path, title = basename(path), icon = "folder" }
    end
    table.sort(items, function(a, b) return a.title < b.title end)
  end
  items[#items + 1] = { id = "path", title = "Enter repository path…" }
  local dir = ask(rex.ui.pick, { title = "Choose repository", items = items })
  if dir ~= "path" then return dir end
  dir = ask(rex.ui.input, { title = "Repository path", value = projects .. "/" })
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

local function tab(dir, label, command)
  return {
    window_label = label,
    layout = rex.layout.block {
      flavor = "com.superlogical.terminal.shell",
      options = { cwd = dir, command = command },
    },
  }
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
      tab(dir, "Codex", { "codex", "--no-daemon" }),
      tab(dir, "Neovim", { "nvim" }),
      tab(dir, "Shell"),
    },
  })
  local output = assert(io.open(file, "w"))
  assert(output:write(created.session_id, "\n"))
  assert(output:close())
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
