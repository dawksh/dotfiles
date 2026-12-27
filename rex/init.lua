rex.bind("ctrl+a>ctrl+a", "pane.send_key", { key = "ctrl+a" })
rex.bind("ctrl+a>tab", "client.tab.next")
rex.bind("ctrl+a>shift+tab", "client.tab.previous")
rex.bind("alt+up", "pane.focus", { direction = "up" })
rex.bind("alt+down", "pane.focus", { direction = "down" })

require("worktrees")
