<p align="center"><img src="docs/images/icon.png" alt="YACW icon" width="96"></p>

# YACW

**Yet Another Claude Watcher — a macOS menu bar meter for Claude usage limits**

[Português](README.pt-BR.md)

A macOS menu bar app that shows how much of your Claude usage limits you have used — the 5-hour and 7-day windows, when they reset, your prepaid balance — plus a panel with your most expensive, most recent and longest Claude Code sessions.

> **Unofficial.** YACW is an independent project, **not affiliated with, endorsed by or sponsored by Anthropic**. "Claude" is a trademark of Anthropic; this project uses no Anthropic or Claude logos. See [Disclaimers](#disclaimers).

![Menu bar](docs/images/menubar.png)

<p><img src="docs/images/popover.png" alt="Popover" width="340">

![Extended panel](docs/images/extended.png)

*Screenshots use demo mode (synthetic data).*

## Features
- Menu bar label such as `Claude S: 64% W: 23%`, colored by band (green < 70, yellow 70–89, red ≥ 90). The prefix can be "Claude" (default), "YACW" or hidden; the balance can be added.
- Popover: 5h and 7-day `LimitWindow` with reset time and countdown, pace projection ("exhausts ~17:21" only when it is actually likely), prepaid credit balance with configurable yellow/red thresholds, weekly share by product, cache hit rate, source status.
- Extended panel: rankings of Claude Code / Cowork sessions (cost, recency, active duration) with title, origin and project, daily cost chart, tokens by model and project, heat map, period and origin filters, an "off-Mac activity" heuristic.
- API source (opt-in): prepaid API credit balance of the Anthropic Console, burn rate and days-to-zero forecast computed from the app's own balance snapshots; the menu bar can alternate between the Claude view and the API view (`US$ 13,37 · ~8d`).
- Balance export (opt-in): writes the API balance, burn rate and forecast to a local JSON file in a folder you choose (e.g. for Obsidian Sync to carry to another machine).
- Consumption by agent and model (opt-in): reads daily consumption files that another system (OpenClaw) syncs into a folder you choose (read-only), with estimated cost, share of the day, messages and average prompt size per line (⚠ above 100k tokens for models with a pricier long-prompt tier: the cost is then shown as a min–max range), cache hit rate per agent and an informative calibration against the balance.
- Notifications at 50/75/90 % and when a window renews, CSV export, launch at login.
- Demo mode with synthetic data for screenshots (`--demo`).

## Requirements
macOS 14 (Sonoma) or later. Swift 5.9+ toolchain to build (Command Line Tools are enough; Xcode is not required).

## Install
**From a release:** download `yacw-<version>.zip` from the Releases page, unzip, and move `YACW.app` to Applications.

#### First launch
The app is signed ad hoc, so macOS blocks the first launch on other Macs. Right click `YACW.app`, choose **Open**, and confirm; or, in Terminal:

```
xattr -dr com.apple.quarantine YACW.app
```
YACW is not notarized by Apple (that requires a paid developer account). The source code is open, so you can audit it and build it yourself (`swift build` / `scripts/bundle.sh`).

**From source:**
```
git clone <this repository> && cd yacw
./scripts/bundle.sh          # builds YACW.app and dist/yacw-<version>.zip
open YACW.app
```
Preview with fake data: `open YACW.app --args --demo`.

## Data sources (details in [docs/DATA_SOURCES.md](docs/DATA_SOURCES.md))
Works out of the box from local Claude Code logs (sessions, cost estimate). For the real limit percentages you have two options:

1. **Source B — statusLine (no login).** Install the tiny script in [scripts/README.md](scripts/README.md); percentages update whenever Claude Code responds on this Mac.
2. **Source C — your account (opt-in, off by default).** Exact percentages for the whole account (chat, Cowork, other machines), spend and prepaid balance.

3. **API source — Anthropic Console credits (opt-in, off by default).** Balance, burn rate and forecast for API credits (separate from your claude.ai plan).

### Configuring the API source
1. Settings > turn on "Fonte API Anthropic", click **Entrar no Console** and sign in to `platform.claude.com` in the app's own window (this login is separate from claude.ai).
2. Type your organization id ("ID da organização"). To find it: open the Console, go to Billing, open your browser's developer tools (Network tab) and look at the requests to `https://platform.claude.com/api/organizations/<id>/…`; the id is the part after `organizations/`. It is stored only in this app's preferences; never paste it in public issues. The endpoint is undocumented and can change without notice.
3. Choose the read interval (default 5 min, minimum 1 min) and how the menu bar alternates (or pin one view). Details and caveats: [docs/DATA_SOURCES.md](docs/DATA_SOURCES.md).

### Balance export (optional, off by default)
Settings > "API Anthropic" > "SAÍDA · Exportar saldo da API": choose an **export folder** (empty = off; the app never creates folders) and a **file name** (default `yacw_balance.md`; a plain name ending in `.md`, no path separators or wildcards; if the folder is also the consumption folder, a name matching the consumption pattern is rejected). While the API source is on, the app writes one JSON file there (atomic write; at once when the balance or state changes or a setting changes, otherwise at most every 15 min). A failed read keeps the last known `balance` and its `balance_read_at`; `generated_at` is always the time of the write. Schema version 1, only these fields: `schema_version`, `generated_at`, `balance_read_at`, `state`, `currency`, `balance`, `burn_per_day_24h`, `burn_per_day_7d`, `days_to_zero` (`null` when unknown). `state` is one of `ok`, `no_consumption`, `insufficient_data`, `awaiting_first_read`, `stale`, `session_expired`, `endpoint_changed`, `offline`, `http_error`, `error`. Sample: [docs/samples/yacw-balance.example.md](docs/samples/yacw-balance.example.md). **Privacy:** the balance leaves the app as a local file and may be copied by any sync tool you put on that folder (Obsidian Sync, iCloud, Dropbox…). See [SECURITY.md](SECURITY.md).

### Consumption by agent (optional)
Settings > "Consumo por agente": choose the folder where the daily consumption files land and, if needed, change the file-name pattern (default `consumption_*.md`; the content must be JSON, `schema_version` 1). The app only reads. Costs are **estimates** from an unverified price table (`pricing-api.json`); the panel flags the days that are partial, stale or in an unknown format. The UTC day closes at 21:00 in Brasília time. Format and rules: [docs/DATA_SOURCES.md](docs/DATA_SOURCES.md).

### Configuring source C
1. Settings (in the popover) > turn on "Fonte C" and click **Entrar** to sign in to claude.ai in the app's own window.
2. In your browser, open `claude.ai/settings/usage`, open DevTools > Network > Fetch/XHR, reload, and copy the URL of the request ending in `/usage`. It has the form `https://claude.ai/api/organizations/<your-org-id>/usage`.
3. Paste it in "URL de uso". The credits URL is derived from it (`…/prepaid/credits`, a shape observed for one account — paste it explicitly if yours differs).

The URLs contain your organization id: they are stored only in this app's preferences, never bundled or committed. Don't paste them in public issues. The endpoints are undocumented and may change — see limitations.

## Privacy and security
Read-only, no telemetry. The app never reads browser cookies, never asks for your password or an API key, and never writes a token or cookie anywhere: the login lives in the app's own WebView and requests run inside it. Network traffic exists only for the sources you turn on: `claude.ai` (source C) and `platform.claude.com` (API source). Full details: [SECURITY.md](SECURITY.md).

## Known limitations
- Rankings cover **only sessions with a local log** (Claude Code and Cowork on this Mac). claude.ai chats, Projects, cloud scheduled tasks and other machines leave no local log; they show up only as a percentage of the account window.
- The API source reads an **undocumented** Console endpoint and derives the burn rate from its own balance snapshots (no official cost API is used); it needs a few hours of history before it can forecast.
- Percentages from source C depend on **undocumented endpoints** that can change or be restricted at any time; the app then shows an "endpoint changed" state and falls back to source B.
- **Costs are estimates** (tokens × public prices), typically a few percent below Claude Code's own accounting. On a subscription they are a relative ruler, not a bill.
- Source B only updates while Claude Code is responding.
- The UI is in Brazilian Portuguese.
- Tests: the full check list runs with `swift run yacw-cli selftest` (works with Command Line Tools). `swift test` runs the same checks through an XCTest wrapper, which needs Xcode / a CI runner; neither XCTest nor Swift Testing is available with Command Line Tools only, so no Swift Testing migration was done. CI runs both.

## Disclaimers
- Unofficial, not affiliated with Anthropic. No Anthropic or Claude logos are used.
- It relies on undocumented endpoints and local file formats that may change or be restricted by Anthropic; using source C may be against the terms of service that apply to you. **Use at your own risk**; the authors are not responsible for account restrictions or any other consequence.
- Read-only: it never changes your account, settings or logs (the optional statusLine script only edits a setting you add yourself).

## Documentation
[Architecture](docs/ARCHITECTURE.md) · [Data sources](docs/DATA_SOURCES.md) · [Decisions](docs/DECISIONS.md) · [Scripts](scripts/README.md) · [Contributing](CONTRIBUTING.md) · [Changelog](CHANGELOG.md)

## License
MIT — see [LICENSE](LICENSE). Copyright (c) 2026 Clovis Chedid.
