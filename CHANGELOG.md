# Changelog

## Unreleased

- Balance export (opt-in, off by default): writes the API balance, burn rates, days to zero and a stable `state` as a JSON `.md` file in a user-chosen folder (schema version 1, atomic, throttled to 15 min unless balance/state/settings change). Local file only; no new network calls. See SECURITY.md.

- API source (opt-in): prepaid credit balance from the Anthropic Console (`platform.claude.com`, undocumented endpoint), balance snapshots in `api/balance.jsonl` (90 days), recharge detection, 24 h / 7-day burn rate, days-to-zero forecast with expiry warning, "API" panel, menu bar alternation with alert pin, `yacw-cli api-balance`.
- Consumption by agent and model (opt-in): reads the OpenClaw daily consumption files from a user-chosen folder (read-only, pattern configurable), estimated cost with a separate price table (`pricing-api.json`, unverified, Sonnet cache read 0.10; Haiku cache prices from secondary sources, all unverified), cache hit rate per agent, informative calibration against the balance, `yacw-cli api-consumption`.

- API view: menu bar prefix "API", tone colors (ok / attention / critical / neutral) with their own thresholds, "sem arquivo do dia UTC atual" warning, scrolling popover with a collapsed "API Anthropic" settings group.
- "Por agente": lines with the ⚠ (average prompt above the model's tier threshold) show a cost range (normal tier – long-prompt tier on every call); totals sum both bounds; calibration reports below/within/above the range.
- "Por agente" table: new "Msgs" and "Prompt médio" columns (⚠ when the average prompt passes a model's size-based price tier; indication only, cost unchanged). Popover: "Acerto de cache (logs locais)"; the "API Anthropic" settings group opens expanded until the organization id is set.

## 0.1.0 — unreleased

First public version.

- Menu bar label (`Claude S: 64% W: 23%`, colored by band, optional balance) and popover with the 5h and 7-day limit windows, reset countdowns, pace projection and alerts.
- Sources: A (Claude Code / Cowork logs), B (statusLine), C (account endpoints, opt-in), D (local estimate).
- Prepaid credit balance with configurable yellow/red thresholds.
- Extended panel: rankings by cost / recency / duration with origin and title, daily cost chart, tokens by model and project, cache hit rate, heat map, off-Mac activity heuristic, weekly share by product.
- Notifications at 50/75/90 % and on renewal, CSV export, launch at login.
- Demo mode (`--demo`) with fully synthetic data.
- The support folder `~/Library/Application Support/YACW` replaces the pre-release folder name; existing files (state.json, history) are migrated on first launch.
- `scripts/bundle.sh` builds an ad-hoc signed `.app` and a release zip.
