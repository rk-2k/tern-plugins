# Tern Plugins

Personal collection of Luau plugins for [Tern](https://docs.stencil.so/tern).

## Plugins

| Plugin | Description |
| --- | --- |
| [file-split](file-split/plugin.toml) | Opens single-clicked files from the Files pane in a split. |
| [git-tab](git-tab/plugin.toml) | Opens the focused pane's repository git graph in a new tab. |
| [open-editor](open-editor/plugin.toml) | Opens the focused pane's directory in Zed. |
| [pane-focus](pane-focus/plugin.toml) | Colored border around the focused pane, with preset and custom color picker. |
| [safe-ctrl-w](safe-ctrl-w/plugin.toml) | Prevents `Ctrl+W` from closing the window while preserving terminal input. |
| [sidebar-style](sidebar-style/plugin.toml) | Sidebar layout and Git-status colors for explorer names and icons. |
| [tab-cwd](tab-cwd/plugin.toml) | Titles each tab with its directory name unless the tab was renamed. |
| [task-manager](task-manager/plugin.toml) | Toggles a native floating task manager in the current tab. |
| [tern-projects](tern-projects/README.md) | Curated multi-folder projects, pinned chats, and history search (git submodule). |
| [usage-display](usage-display/README.md) | Unified ChatGPT Plus/Codex, Google AI Pro/Antigravity, and OpenRouter usage, limits, and credits. |

## Usage Display preview

![Usage Display block in dark theme](usage-display/screenshots/usage-block-dark.png)

See [usage-display/README.md](usage-display/README.md) for light theme, footer widget cards, and setup.

## Installation

Clone with submodules and link the plugins you want via the Tern CLI:

```sh
git clone --recurse-submodules https://github.com/rk-2k/tern-plugins.git
tern plugin link ./tern-plugins/usage-display
```

To unlink a plugin later:

```sh
tern plugin unlink usage-display
```
