# tern-plugins

Luau plugins for [Tern](https://docs.stencil.so/tern).

## Blocks and Workspaces

### [usage-display](usage-display/README.md)

Tracks remaining quota and spend for ChatGPT Plus/Codex, Google AI Pro/Antigravity, and OpenRouter in a dedicated block and footer widgets (`usage-display/usage`, `usage-display/codex`, `usage-display/gemini`, `usage-display/openrouter`).

![usage-display block in dark theme](usage-display/screenshots/usage-block-dark.png)

### [tern-projects](tern-projects/README.md)

Multi-folder project workspaces, pinned chats, and session history search across Codex, Claude Code, OMP, Pi, OpenCode, and Cursor. Tracked here as a submodule of the fork [rk-2k/tern-projects](https://github.com/rk-2k/tern-projects) (upstream: [thegeneralist01/tern-projects](https://github.com/thegeneralist01/tern-projects)).

## Chrome and Styling

| Plugin | Behavior | Widget / Binding |
| --- | --- | --- |
| [pane-focus](pane-focus/) | Draws a 2 px border around the focused pane with a preset and HSL color picker. | Widget `pane-focus/color` |
| [sidebar-style](sidebar-style/) | Sets sidebar and horizontal tab widths and colors Git-dirty rows in the Files tree across themes. | Automatic |
| [tab-cwd](tab-cwd/) | Names each tab after its current directory unless manually renamed. | Automatic |

## Workflow and Commands

| Plugin | Behavior | Action ID |
| --- | --- | --- |
| [file-split](file-split/) | Opens single-clicked Files pane entries in a split instead of a glimpse card. | Automatic |
| [git-tab](git-tab/) | Opens the focused repo's Git graph in a new tab instead of a split. | `plugin.git-tab.open` |
| [open-editor](open-editor/) | Opens the focused pane's directory in Zed on Linux and Windows. | `plugin.open-editor.zed` |
| [task-manager](task-manager/) | Toggles a floating task-manager block in the current tab. | `plugin.task-manager.toggle` |
| [safe-ctrl-w](safe-ctrl-w/) | Stops `Ctrl+W` from closing the window in editors while keeping `^W` word-delete in terminals. | `plugin.safe-ctrl-w.guard` |

## Install

Install a plugin directly from GitHub:

```sh
tern plugin install github.com/rk-2k/tern-plugins/<plugin>
```

For `tern-projects` (submodule), install upstream or the fork directly:

```sh
tern plugin install github.com/thegeneralist01/tern-projects
```

To edit plugins locally, clone with submodules and live-link them:

```sh
git clone --recurse-submodules https://github.com/rk-2k/tern-plugins.git
tern plugin link ./tern-plugins/<plugin>
```

Remove an installed copy or unlink a local checkout:

```sh
tern plugin remove <id>
tern plugin unlink <id>
```
