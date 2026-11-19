-- Called by bootstrap.sh after lazy.nvim has discovered/installed the plugins.
local M = {}

function M.restore()
  local snapshot = assert(vim.env.DOTFILES_NVIM_LOCKFILE, "Missing source lockfile")
  local pins = vim.json.decode(table.concat(vim.fn.readfile(snapshot), "\n"))
  -- Initial plugin discovery can rewrite the working lockfile in several rounds.
  -- Restore from the untouched repo snapshot, including plugins discovered later.
  local lock = require("lazy.manage.lock")
  lock.lock = vim.deepcopy(pins)
  lock._loaded = true
  require("lazy").restore({ wait = true })

  local errors = {}
  local plugins = require("lazy.core.config").plugins
  for name, pin in pairs(pins) do
    local plugin = plugins[name]
    if plugin then
      local revision = vim.trim(vim.fn.system({ "git", "-C", plugin.dir, "rev-parse", "HEAD" }))
      if vim.v.shell_error ~= 0 or revision ~= pin.commit then
        errors[#errors + 1] = "Failed to restore " .. name .. " to " .. pin.commit
      end
    end
  end
  if #errors > 0 then
    vim.api.nvim_err_writeln(table.concat(errors, "\n"))
    vim.cmd("cquit 1")
  end
end

return M
