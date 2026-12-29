return {
  {
    "rose-pine/neovim",
    name = "rose-pine",
    lazy = false,
    priority = 1000,
    opts = {
      variant = "moon",
      styles = { italic = false },
      palette = {
        moon = {
          base = "#0b101b",
          surface = "#121b2b",
          overlay = "#22314a",
          highlight_low = "#162135",
          highlight_med = "#253652",
          highlight_high = "#354e78",
          muted = "#8293af",
          subtle = "#a5b5cd",
          text = "#edf3ff",
          love = "#ff8094",
          gold = "#ffce78",
          rose = "#63e6f2",
          pine = "#6eebb8",
          foam = "#85baff",
          iris = "#c6a4ff",
          leaf = "#a1ed97",
        },
      },
      groups = { git_add = "pine", git_change = "foam", git_delete = "love" },
      highlight_groups = {
        CursorLine = { bg = "highlight_low" },
        CursorLineNr = { fg = "rose", bold = true },
        Comment = { fg = "muted", italic = true },
        Visual = { bg = "highlight_high", inherit = false },
        Search = { fg = "text", bg = "#644622", inherit = false },
        CurSearch = { fg = "base", bg = "gold", bold = true },
        MatchParen = { fg = "gold", bg = "highlight_med", bold = true, inherit = false },
        WinSeparator = { fg = "highlight_high" },
        TabLineSel = { fg = "base", bg = "rose" },
        Pmenu = { fg = "text" },
        PmenuSel = { bg = "highlight_high", bold = true },
        SnacksPickerMatch = { fg = "gold" },
        SnacksDashboardHeader = { fg = "rose" },
        SnacksDashboardTitle = { fg = "iris", bold = true },
        SnacksDashboardDesc = { fg = "text" },
        SnacksDashboardFile = { fg = "text" },
        SnacksDashboardKey = { fg = "pine", bold = true },
        GitSignsCurrentLineBlame = { fg = "subtle" },
      },
    },
  },

  { "folke/tokyonight.nvim", enabled = false },
  { "catppuccin/nvim", name = "catppuccin", enabled = false },

  {
    "LazyVim/LazyVim",
    opts = { colorscheme = "rose-pine-moon" },
  },

  {
    "folke/noice.nvim",
    opts = {
      messages = { enabled = false },
      notify = { enabled = false },
      lsp = {
        progress = { enabled = false },
        hover = { enabled = false },
        signature = { enabled = false },
        message = { enabled = false },
      },
    },
    keys = {
      { "<leader>sn", false },
      { "<leader>snl", false },
      { "<leader>snh", false },
      { "<leader>sna", false },
      { "<leader>snd", false },
      { "<leader>snt", false },
    },
  },
  { "MeanderingProgrammer/render-markdown.nvim", enabled = false },

  {
    "akinsho/bufferline.nvim",
    opts = function(_, opts)
      opts.options.style_preset = require("bufferline").style_preset.no_italic
      opts.options.show_close_icon = false
      opts.options.show_buffer_close_icons = false
      opts.options.separator_style = "thin"
      opts.options.indicator = { style = "underline" }
    end,
  },

  {
    "saghen/blink.cmp",
    opts = {
      completion = {
        menu = { border = "rounded" },
        documentation = { window = { border = "rounded" } },
      },
    },
  },

  {
    "folke/snacks.nvim",
    opts = {
      notifier = { enabled = false },
      dashboard = {
        pane_gap = 6,
        preset = {
          header = [[
███╗   ██╗██╗   ██╗██╗███╗   ███╗
████╗  ██║██║   ██║██║████╗ ████║
██╔██╗ ██║██║   ██║██║██╔████╔██║
██║╚██╗██║╚██╗ ██╔╝██║██║╚██╔╝██║
██║ ╚████║ ╚████╔╝ ██║██║ ╚═╝ ██║
╚═╝  ╚═══╝  ╚═══╝  ╚═╝╚═╝     ╚═╝]],
        },
        sections = {
          function(dashboard)
            local size = dashboard:size()
            dashboard.opts.width = math.min(48, size.width)
            local wide = size.width >= 2 * dashboard.opts.width + dashboard.opts.pane_gap
            return {
              { section = "header", enabled = size.height >= 19 and size.width >= 34 },
              { section = "keys", padding = 1 },
              {
                pane = 2,
                enabled = wide or size.height >= 31,
                { title = "Recent Files", section = "recent_files", cwd = true, limit = 4, indent = 2, padding = 1 },
                { title = "Projects", section = "projects", limit = 3, indent = 2, padding = 1 },
                {
                  title = "Git Status",
                  section = "terminal",
                  enabled = wide and size.height >= 19 and Snacks.git.get_root() ~= nil,
                  cmd = "git status --short --branch --renames",
                  height = 5,
                  ttl = 30,
                  indent = 2,
                },
              },
            }
          end,
        },
      },
    },
    keys = {
      { "<leader>n", false },
      { "<leader>un", false },
    },
  },

  {
    "nvim-lualine/lualine.nvim",
    event = "VeryLazy",
    opts = function(_, opts)
      opts.options.theme = "rose-pine"
      opts.options.component_separators = { left = "", right = "" }
      opts.options.section_separators = { left = "", right = "" }
      opts.options.globalstatus = true
      opts.sections.lualine_b = {
        {
          "branch",
          fmt = function(name)
            return vim.fn.strcharlen(name) > 28 and vim.fn.strcharpart(name, 0, 27) .. "…" or name
          end,
        },
      }
      opts.sections.lualine_y = {}
      opts.sections.lualine_z = { "location" }
    end,
  },
}
