# Neovim

This [LazyVim](https://www.lazyvim.org/) setup uses Rosé Pine Moon with a custom dark palette.
Use a true-color terminal and a Nerd Font for the icons. File search uses `fd` or `rg`, and text search uses `rg`.

Run `nvim` for the dashboard or `nvim .` for the explorer. Press `Space` and pause to see available shortcuts.

| Keys | Action |
| --- | --- |
| `Space Space` | Find project files, excluding `node_modules`, `dist` and `*.test.ts` |
| `Space fS` | Find JavaScript and TypeScript test and spec files, including JSX and TSX |
| `Space fd` | Find files under the current file’s directory, including tests |
| `Space /` / `Space sF` | Search text in the project or under the current file’s directory |
| `Space ,` | Switch buffers |
| `Space ss` | Jump to a symbol in the current file when an LSP is attached |
| `[d` / `]d` | Jump to the previous or next diagnostic |
| `Space cd` / `Space sd` | Read the full diagnostic on this line or browse diagnostics |
| `Space uB` / `Space ghb` | Toggle inline Git blame or open full blame for the current line |
| `Space gvd` / `Space gvh` / `Space gvq` | Review changes, view file history or close Diffview |
| `Space uz` | Toggle Zen mode |

Edit the palette and layout in [ui.lua](lua/plugins/ui.lua), search and Git blame in
[tools.lua](lua/plugins/tools.lua), and diagnostics and language servers in [lang.lua](lua/plugins/lang.lua).
