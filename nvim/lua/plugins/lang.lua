return {
  {
    "nvim-treesitter/nvim-treesitter",
    opts = function(_, opts)
      opts.ensure_installed = vim.tbl_filter(function(lang)
        return lang ~= "python"
      end, opts.ensure_installed or {})
    end,
  },
  {
    "neovim/nvim-lspconfig",
    opts = {
      diagnostics = {
        -- Keep signs and underlines everywhere, expand the message at the cursor.
        virtual_text = { current_line = true, spacing = 2 },
        float = { border = "rounded", source = "if_many" },
      },
      servers = {
        -- Use the project's Biome version to match its configuration format.
        biome = { mason = false },
        vtsls = {
          settings = {
            -- Large TypeScript projects can exceed the default memory limit.
            typescript = { tsserver = { maxTsServerMemory = 8192 } },
          },
        },
      },
    },
  },
}
