local generated = { "node_modules", "dist" }

local function file_dir()
  return vim.bo.buftype == "" and vim.fn.expand("%:p:h") or vim.fn.getcwd()
end

return {
  {
    "folke/snacks.nvim",
    opts = {
      picker = {
        sources = {
          explorer = { hidden = true, ignored = true },
          files = { hidden = true, ignored = true, exclude = { "node_modules", "dist", "*.test.ts" } },
          grep = { hidden = true, exclude = generated },
        },
      },
    },
    keys = {
      {
        "<leader>fd",
        function()
          Snacks.picker.files({ cwd = file_dir(), exclude = generated })
        end,
        desc = "Find Files in Current File's Directory",
      },
      {
        "<leader>sF",
        function()
          Snacks.picker.grep({ cwd = file_dir() })
        end,
        desc = "Grep Current File's Directory",
      },
      {
        "<leader>fS",
        function()
          Snacks.picker.files({
            title = "Tests & Specs",
            cwd = LazyVim.root(),
            exclude = generated,
            ft = { "test.ts", "test.tsx", "test.js", "test.jsx", "spec.ts", "spec.tsx", "spec.js", "spec.jsx" },
          })
        end,
        desc = "Find Tests & Specs",
      },
    },
  },

  {
    "lewis6991/gitsigns.nvim",
    keys = {
      { "<leader>uB", "<cmd>Gitsigns toggle_current_line_blame<cr>", desc = "Toggle Line Blame" },
    },
    opts = {
      current_line_blame = true,
      current_line_blame_opts = { virt_text_pos = "right_align", delay = 1000 },
      current_line_blame_formatter = "  <author> · <author_time:%R>",
    },
  },
}
