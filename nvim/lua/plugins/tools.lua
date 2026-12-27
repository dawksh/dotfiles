return {
  {
    "folke/snacks.nvim",
    opts = {
      picker = {
        sources = {
          explorer = { hidden = true, ignored = true },
          files = { hidden = true, ignored = true, exclude = { "node_modules", "dist", "%.test%.ts$" } },
        },
      },
    },
  },

  {
    "lewis6991/gitsigns.nvim",
    opts = {
      current_line_blame = true,
      current_line_blame_opts = { virt_text_pos = "eol", delay = 1000 },
      current_line_blame_formatter = "<author>, <author_time:%R> - <summary>",
    },
  },
}
