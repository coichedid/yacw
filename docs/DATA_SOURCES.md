# Data sources

None of these is an official, documented API except where stated. Each can change.

| | Source | Gives | Needs | Main fragility |
|---|---|---|---|---|
| A | Claude Code / Cowork JSONL logs | sessions, tokens, models, cost estimate, projects, heat map | read access to the log folders | undocumented format |
| B | Claude Code `statusLine` | % and reset of the 5h and 7-day windows | `scripts/statusline-writer.py` installed | only updates while Claude Code responds on this Mac |
| C | Account endpoints on `claude.ai` (opt-in) | exact %, resets for the whole account, spend, prepaid balance, weekly share by product | login in the app + the endpoint URLs pasted in Settings | undocumented, can change or be restricted |
| E | Anthropic Console credits, `platform.claude.com` (opt-in) | prepaid API credit balance, burn rate and days-to-zero from the app's own balance snapshots | separate login in the app + organization id typed in Settings | undocumented, can change or be restricted |
| F | OpenClaw daily consumption files (local folder, opt-in) | tokens by agent and model per UTC day, estimated cost, cache hit rate, calibration against the balance | a folder chosen in Settings (read-only) | format owned by another system; file arrives via sync and can be incomplete |
| D | Local estimate | estimated reset time of the current 5h window | A | no percentage |

## A — local logs
- Locations: `~/.claude/projects`, `$CLAUDE_CONFIG_DIR/projects`, and the Claude desktop app's Cowork sandboxes `~/Library/Application Support/Claude/local-agent-mode-sessions/**/.claude/projects` (same format; includes real sidechain/subagent logs).
- Used fields of `type: "assistant"` lines: `sessionId`, `timestamp`, `cwd`, `requestId`, `isSidechain`, `message.{id,model,usage}` (`input_tokens`, `output_tokens`, `cache_read_input_tokens`, `cache_creation_input_tokens`, `cache_creation.ephemeral_1h_input_tokens`).
- One response is written as several lines; `output_tokens` grows, so the last line per `(message.id, requestId)` wins.
- Not covered: claude.ai chats and Projects, cloud scheduled tasks, other machines. Cost is an estimate and sits ~9 % below Claude Code's own accounting.
- Session labels: the desktop app writes `local_*.json` next to its sessions (`Application Support/Claude/local-agent-mode-sessions/<id>/<id>/` for Cowork, `.../claude-code-sessions/<id>/<id>/` for the Code tab). `cliSessionId` equals the log `sessionId`; `title` is a short label. Nothing else is read.

## B — statusLine
Claude Code pipes a JSON document to the configured `statusLine` command (official docs: code.claude.com/docs/en/statusline). Fields used: `rate_limits.five_hour` and `rate_limits.seven_day` with `used_percentage` (0–100) and `resets_at` (epoch seconds). Present only for subscribers, after the first API response of a session; a window can be missing. The writer script keeps only `rate_limits` and a timestamp. See `scripts/README.md`.

## C — account endpoints (opt-in)
Two JSON calls on `https://claude.ai/api/organizations/<org-id>/…` (shape observed on one account; the organization id is personal, so you paste the URLs yourself):

- `…/usage` — `five_hour` and `seven_day` `{utilization, resets_at}` (`resets_at: null` = window not started); `spend.used {amount_minor, currency, exponent}`; `extra_usage`; `limits[]`; `seven_day_breakdown.rows[] {key, display_name, percent}`. Many other keys exist and are ignored. `seven_day_opus` / `seven_day_sonnet` were null in every sample.
- `…/prepaid/credits` — `balance.money {amount_minor, currency, exponent}`; `tranches[]` (purchase history) is not used.

Synthetic samples with the same shape: `docs/samples/*.example.json`. How to get the URLs: README, "Configuring source C". Requests run as same-origin `fetch` inside the app's WebView, at most one per 30 s per endpoint.

Fragilities: endpoints are undocumented and may change, be rate limited or restricted; a login session can expire (HTTP 401/403 → "sessão expirada"); the period of `spend.used` and the meaning of `seven_day_breakdown.percent` are not confirmed.

## E — API credits (Anthropic Console, opt-in)
One call, same-origin `fetch` inside a second hidden WebView whose origin is `https://platform.claude.com` (same persistent data store as source C; the login is separate because the site is a different origin):

- `GET https://platform.claude.com/api/organizations/<org-id>/prepaid/credits` — confirmed by one sanitized sample, `docs/samples/anthropic-prepaid-credits.sanitized.json` (shape of the claude.ai credits call, different fields filled). Used: `balance.credits {amount_minor, exponent}` (official app balance = `amount_minor / 10^exponent`); fallback `amount` with exponent 2 when `balance.credits` is absent or malformed; `currency`; `tranches[] {granted_at, granted_amount_minor_units}` (only to detect recharges, the tranche `id` is never kept); `next_expires_at`. Everything else is ignored; null / missing optional fields are tolerated. In the sample `amount` (1337) and the tranche's remaining amount (1336) differ by one cent: the balance is taken from `balance.credits`.
- An unexpected response (not a JSON object, no balance, no currency) is reported as "endpoint mudou" and the last known balance is kept, marked stale. HTTP 401/403 = "sessão expirada: Entrar".
- Hypotheses (not confirmed by any sample): that a claude.ai login does *not* carry over to `platform.claude.com` (hence the separate login window, opened on the site root, no login path is assumed); that `promo_tranches` has the same shape as `tranches` (it is not read; a promo grant still shows up as a balance rise).
- **Snapshots:** each good read appends one line to `~/Library/Application Support/YACW/api/balance.jsonl`: `ts` (UTC ISO 8601), `amount_minor`, `exponent`, `currency`, `tranches` (list of `granted_at|granted_amount_minor_units`), `next_expires_at`. No token, cookie, organization id or tranche id. Append-only; lines older than 90 days are removed when the app opens.
- **Recharge:** the balance rises between two snapshots, or a tranche signature appears that the previous snapshot did not have, or the currency changes → a new segment starts. The pace never crosses a recharge. A tranche disappearing (expiry) is not a recharge.
- **Pace:** in the current segment, `(first balance − last balance) / Δt` inside the 24 h and the 7-day window. Needs ≥ 2 snapshots at least 1 h apart, otherwise "dados insuficientes"; no drop = "sem consumo". The 7-day window is preferred when the 24 h window dropped less than US$ 0.03.
- **Forecast:** balance / pace (24 h, or 7 days as above) = days to zero, with the estimated date. If `next_expires_at` falls before that date the panel says the credits expire before running out.
- **Finding the organization id:** open the Console, go to Billing and open the browser's developer tools (Network tab, filter Fetch/XHR). The calls look like `https://platform.claude.com/api/organizations/<org-id>/…`; the part between `organizations/` and the next `/` is the id. Type it in Settings; it stays on this Mac. This endpoint is **undocumented** and may change or be restricted without notice.
- Read interval: default 5 min, minimum 1 min, never two calls less than 30 s apart.
- Not used: the Console Cost page (`/v1/organizations/analytics/cost` needs a credential injected by the page), the official Cost API (needs an Admin key, unavailable for an individual organization), monthly spend caps.

## F — consumption files (OpenClaw, local folder)
Another system (OpenClaw, on another machine) writes one daily file and syncs it to a local folder (Obsidian Sync). YACW **only reads** it; the consumption reader never writes there (the separate, optional balance export may use the same folder only under a file name the consumption pattern does not match). Folder and file-name pattern are Settings (no folder is built in; default pattern `consumption_*.md`). The extension is `.md` for Obsidian but the **content is JSON**: files are read by content, not by extension.

Format (`schema_version` 1; sample `docs/samples/openclaw-consumption.sanitized.json`): `generated_at`, `date_utc` (day in UTC), `status` (`"partial"` seen), `by_agent_model[] {agent, model, messages, input, output, cache_read, cache_write}`, `total`.

Reader rules:
- Only `schema_version` 1 is accepted; anything else is shown as "formato desconhecido", never guessed.
- Lines whose tokens are all zero, or whose `model` does not start with `claude-` (`automation-result`, `delivery-mirror`), are ignored. `total.messages` counts those lines, so totals are recomputed from the accepted rows (token totals in the sample match).
- The file is overwritten on every run and may arrive truncated: an unparseable file keeps the last valid copy of that file and is retried silently; only after more than 10 min of failures does the panel say so.
- If files match but none has today's UTC date and more than N hours (default 3, configurable) have passed since 00:00 UTC, the panel shows "sem arquivo do dia UTC atual" as an attention state (not an error). An empty folder keeps its own state.
- Day = `date_utc` (UTC; it closes at 21:00 in UTC-3, the panel says "dia UTC"). "Parcial" if `status` is `partial`. "Desatualizado" if `generated_at` is older than the configured limit (default 2 h) and the file can still change (partial, or the current UTC day).
- Folder missing, empty / no matching file, or unreadable: an explicit state, no crash. The folder is re-read at most once a minute; files whose modification time did not change are not parsed again; at most the 31 newest files are considered.

Estimated cost = tokens × `Sources/YACWCore/Resources/pricing-api.json` (separate from Claude Code's `pricing.json`; USD per 1M tokens; `verified: false`, secondary sources only, **not verified** against the official pricing page: OpenClaw documentation, aipricing.guru and launch coverage of 2026-10-07): Sonnet 2.00 / 10.00 / cache read 0.10 / cache write (5 min) 2.50; Haiku 0.10 / 0.50 / cache read 0.01 / cache write 0.125. Limitations: above 100k prompt tokens Haiku has a pricier tier (input 0.50, output 2.50, cache read 0.05, cache write 0.625) that the files cannot reveal (no per-call data), so the estimate uses the normal tier as the **lower bound**; for lines whose average prompt is above the threshold (the "⚠" lines) the long-prompt tier applied to *every* call is shown as the **upper bound** (`long_prompt` in `pricing-api.json`), displayed as a range "~US$ 0,40–2,01". The true value is somewhere in between and the file cannot say where; totals sum the minimums and the maximums; the "%" column uses the minimum; cache writes are priced at the 5-minute rate; an unknown model shows tokens only. Costs are always shown with "~". The "†" marker remains for any price field flagged `assumed` in the table (none at the moment).

"Msgs" is the `messages` of the accepted rows; "Prompt médio" = (input + cache read + cache write) / messages (message-weighted in totals, "—" with zero messages). A "⚠" marks an average above `tier_prompt_threshold_tokens` (100k for Haiku; Sonnet has no such field) in `pricing-api.json`; it turns the cost into a range (see above). The single-value estimate is never raised.

Cache hit rate per agent = `cache_read / (input + cache_read + cache_write)`. Calibration (informative): for a closed UTC day with a complete (non-partial) file, all models priced, and balance snapshots spanning the whole day (30 min tolerance) with no recharge, `factor = measured balance drop / estimated cost`, shown as "estimativa ×1,12 = queda do saldo". It is applied to the costs only when "calibrar pelo saldo" is on (default off). When the day has a price range there is no single factor: the panel says whether the balance drop is below / within / above the estimated range, and the costs are left uncalibrated. The balance also drops from any other API use of the organization, so the factor is an upper-bound indicator, not a correction guaranteed to be exact.

## Balance export (output, optional)
Not a data source: a local file the app writes so another machine (via Obsidian Sync) can show the API balance. Built only from values the API source already has; no new endpoint, no network call. Settings: export folder (empty = off, never created) and file name (default `yacw_balance.md`, plain name ending in `.md`).

Format (`schema_version` 1, JSON, sample `docs/samples/yacw-balance.example.md`):
- `generated_at`: UTC ISO-8601 time of this write. `balance_read_at`: UTC time of the last **successful** read (the newest snapshot), or `null`.
- `currency`: from the response (snapshot), or `null`. `balance`: last known balance in currency units (`amount_minor / 10^exponent`), or `null`; never 0 as a fallback.
- `burn_per_day_24h` / `burn_per_day_7d`: currency units per day from the pace of the current segment (same computation as the panel); `0` when the balance did not drop in the window, `null` when not computable (fewer than 2 snapshots ≥ 1 h apart). `days_to_zero`: the panel's forecast (balance / pace, 24 h unless it dropped under 0.03, then 7 days), or `null`.
- `state`: `ok` (read ok, forecast available) · `no_consumption` (read ok, no drop) · `insufficient_data` (read ok, no burn rate yet) · `awaiting_first_read` (source on, nothing read yet) · `stale` (no failure recorded, last read older than 3 read intervals) · `session_expired` · `endpoint_changed` · `offline` · `http_error` (other HTTP status) · `error` (anything else, e.g. organization id not set). A failure state keeps the last balance and its `balance_read_at`.

Write rules: evaluated after every fetch attempt; written at once when balance, currency or state changed or an export setting changed (also the first time after launch), otherwise at most every 15 min. Atomic; a symlink or directory as target is refused; the folder is never created; an old exported file is never deleted or renamed. Nothing is written with the API source off or in demo mode. The last balance and its read time survive a restart because they come from `api/balance.jsonl`.

## D — local estimate
Start of the current 5h window = first local response after the previous window ended; end = start + 5 h. Shown only when no percentage source is available, and labelled as an estimate.
