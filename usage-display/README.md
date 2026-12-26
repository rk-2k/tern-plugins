# Usage Display

Unified Tern plugin showing remaining subscription limits and API credit balances for ChatGPT Plus/Codex, Google AI Pro/Antigravity, and OpenRouter.

## Screenshots

### Usage Display block (dark & light)

| Dark | Light |
| --- | --- |
| ![Usage Display block in dark theme](screenshots/usage-block-dark.png) | ![Usage Display block in light theme](screenshots/usage-block-light.png) |

### Footer widgets and detail cards

| Codex | Gemini | OpenRouter |
| --- | --- | --- |
| ![Codex footer widget and detail card](screenshots/widget-codex-dark.png) | ![Gemini footer widget and detail card](screenshots/widget-gemini-dark.png) | ![OpenRouter footer widget and detail card](screenshots/widget-openrouter-dark.png) |

## Providers

- **ChatGPT Plus / Codex:** Reads 5-hour and 7-day remaining limits and reset credits via `omp usage --provider openai-codex --json` (falls back to `codex app-server --stdio`).
- **Google AI Pro / Antigravity:** Reads 5-hour and weekly limits for Gemini and Claude/GPT model groups via `agy usage --json`.
- **OpenRouter:** Reads credit balance, spend vs. BYOK analytics, and per-model breakdown using an OpenRouter management key stored in the system keychain (`tern.secrets`).

Each provider degrades independently on errors without hiding other providers' readings.

## Setup

Link the plugin into Tern:

```sh
tern plugin link ./usage-display
```

Add any of the footer widgets in your Tern `settings.json`:

```json
"widgets": [
  { "id": "usage-display/codex" },
  { "id": "usage-display/gemini" },
  { "id": "usage-display/openrouter" }
]
```

## Commands and shortcuts

- **Usage display** (`plugin.usage-display.open`): Open or focus the Usage Display block.
- **Refresh usage** (`plugin.usage-display.refresh`): Refresh all providers.
- **Set OpenRouter management key** (`plugin.usage-display.set-key`): Save the management key in the system keychain.
- Inside the block: `R` refreshes, `Q` closes.
