# Data sources

None of these is an official, documented API except where stated. Each can change.

| | Source | Gives | Needs | Main fragility |
|---|---|---|---|---|
| A | Claude Code / Cowork JSONL logs | sessions, tokens, models, cost estimate, projects, heat map | read access to the log folders | undocumented format |
| B | Claude Code `statusLine` | % and reset of the 5h and 7-day windows | `scripts/statusline-writer.py` installed | only updates while Claude Code responds on this Mac |
| C | Account endpoints on `claude.ai` (opt-in) | exact %, resets for the whole account, spend, prepaid balance, weekly share by product | login in the app + the endpoint URLs pasted in Settings | undocumented, can change or be restricted |
| E | Anthropic Console credits, `platform.claude.com` (opt-in) | prepaid API credit balance, burn rate and days-to-zero from the app's own balance snapshots | separate login in the app + organization id typed in Settings | undocumented, can change or be restricted |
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
- Read interval: default 5 min, minimum 1 min, never two calls less than 30 s apart.
- Not used: the Console Cost page (`/v1/organizations/analytics/cost` needs a credential injected by the page), the official Cost API (needs an Admin key, unavailable for an individual organization), monthly spend caps.

## D — local estimate
Start of the current 5h window = first local response after the previous window ended; end = start + 5 h. Shown only when no percentage source is available, and labelled as an estimate.
