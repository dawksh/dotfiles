-- In Rex for Mac, Lua and rex.exec run on the Mac. Session calls follow
-- the focused host. Use an unplaced block for short commands on that host.
-- No files or shell startup output are needed for the transport. JSON keeps
-- Git's NUL delimiters and paths with whitespace intact through the terminal.
local worker = [=[
import json, os, shutil, subprocess, sys
home = os.path.expanduser("~")
env = os.environ.copy()
env["PATH"] = os.path.join(home, ".local/bin") + os.pathsep + (env.get("PATH") or os.defpath)
if len(sys.argv) == 1:
    result = dict(home=home, roots=env.get("REX_REPO_ROOTS", ""),
                  programs={n: shutil.which(n, path=env["PATH"]) for n in ("claude", "codex")})
else:
    try:
        p = subprocess.run(sys.argv[1:], env=env, stdin=subprocess.DEVNULL,
                           capture_output=True, timeout=60)
        result = dict(ok=p.returncode == 0, stdout=p.stdout.decode(),
                      stderr=p.stderr.decode(errors="replace"))
    except (OSError, UnicodeError, subprocess.TimeoutExpired) as e:
        result = dict(ok=False, stdout="", stderr=str(e))
print("rex-worktree=" + json.dumps(result, ensure_ascii=True))
]=]

local function remote_exec(sid, argv)
  local command = { "python3", "-I", "-c", worker }
  for _, arg in ipairs(argv) do command[#command + 1] = arg end
  local block, err = rex.call("session.new_block", {
    session_id = sid, flavor = "com.superlogical.terminal.shell",
    options = { shell = "none", command = command, exit = { on_completion = false } },
  })
  if not block then error(tostring(err), 0) end
  local function terminal(method, opts)
    opts = opts or {}
    opts.block_id = block.block_id
    local result, failure = rex.block.call("com.superlogical.terminal", method, opts)
    if not result then error(tostring(failure), 0) end
    return result
  end
  local ok, output = pcall(function()
    local deadline = os.time() + 65
    repeat
      local p = terminal("process")
      if p.last_exit then
        if p.last_exit.exit_code ~= 0 then
          error("Remote worktree helper failed. Check Python 3 on the selected host.", 0)
        end
        local data = terminal("format", { trim = true, unwrap = true })
        if data.id then error("Remote worktree result is too large.", 0) end
        -- Some hosts print a last-login banner even with shell = "none".
        local payload = data.content:match("rex%-worktree=({[^\r\n]*})%s*$")
        if not payload then error("Incomplete result from the remote worktree command.", 0) end
        return assert(rex.json.decode(payload))
      end
      -- rex.sleep is available to scripts only, not configuration actions.
      rex.exec({ "/bin/sleep", "0.1" })
    until os.time() >= deadline
    error("Timed out waiting for the remote worktree command.", 0)
  end)
  local _, close_err = rex.call("block.close", { session_id = sid, block_id = block.block_id })
  if not ok then error(output, 0) end
  if close_err then error(tostring(close_err), 0) end
  return output
end

-- Each action gets its own context. A failed remote command must never
-- retry on the Mac, even if the same directory exists on both machines.
return function(ctx)
  if not ctx.server then
    return { home = os.getenv("HOME"), roots = os.getenv("REX_REPO_ROOTS") or "",
      exec = rex.exec, session_id = ctx.session_id }
  end
  local sid = assert(ctx.session_id, "Select a Rex session on the remote host first.")
  local status, err = rex.call("server.status")
  if not status then error(tostring(err), 0) end
  local host = { id = assert(status.host_id), remote = true, server = ctx.server, session_id = sid }
  function host.exec(argv) return remote_exec(sid, argv) end
  return setmetatable(host, { __index = function(self, key)
    if key == "home" or key == "roots" or key == "programs" then
      local config = self.exec({})
      self.home, self.roots, self.programs = config.home, config.roots, config.programs
      return rawget(self, key)
    end
  end })
end
