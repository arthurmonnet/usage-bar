# Local token activity

D is Today; W is Last 7 days (today plus the previous 6 local calendar days); M is Last 30 days (today plus the previous 29). All use local midnight in the Mac's current time zone, including daylight-saving transitions. The common selector changes provider rows and their combined total from the same snapshot. It does not read logs or call an API. Default is Today; selection persists. The chart opens on demand and shows hourly activity for D and daily activity for W/M. Its Tokens / $ control changes the chart metric. History navigation steps through blocks of 1, 7 or 30 days within the last 90 days.

Sources follow the four workspace profiles read from T3's settings. Defaults are Claude projects under `~/.claude` and `~/.claude-personal`, and Codex sessions plus archived_sessions under `~/.codex` and `~/.codex-obvious`. The table shows all four accounts and their combined total. When duplicate responses include one known identity and anonymous legacy copies, the known identity wins. At the user’s request, responses without a unique known owner are attributed to the Personal profile for their provider. This is a display fallback, not evidence of the original account. Response tokens and costs are counted once regardless of which copy supplies the identity. Codex creator_account_id metadata is matched against the account ID in each configured login's auth.json, without exposing or caching tokens. Claude records before the creation of the isolated Personal configuration use that same Personal fallback when no identified copy exists. Directory paths alone cannot identify which account produced older Claude requests. Counts cover local transcripts including subagents.

The first scan reads files modified within the last 90 local calendar days, including both active and archived Codex sessions. Older indexes are backfilled once from existing transcripts; cached records for deleted transcripts are preserved. Subsequent scans read only appended complete lines. File identity, length and a trailing-byte guard invalidate the resume offset on replacement/truncation. Incomplete final lines wait for completion. The bounded 90-day cache survives app restarts and retains recorded consumption when logs are archived/deleted. Scanning runs on a utility queue, independently of quota refresh. The UI uses the last completed snapshot while indexing. Refresh occurs with the regular 5-minute refresh, manually, or on opening if the last scan is at least 60 seconds old.

Only token metadata is stored in `~/.usage-bar/activity-index.bin` (owner-only permissions, compact binary, written atomically). Neither prompts nor responses are persisted in the index; the resume guard keeps a digest of a log's last bytes, not the bytes. The token-count parser does inspect matching JSON log records on this Mac; nothing is uploaded.

Responses from the last 48 hours are kept individually. Older responses are folded once into totals per UTC 15-minute slot, provider, model, speed, region, context tier and owner. Every time zone offset is a multiple of 15 minutes, so folded totals land in the same local hours and days as the responses they replace, in any time zone. A 64-bit digest of each folded response ID is kept for the 90-day window, so later copies, such as a resumed session, are not counted again. Once folded, a response is final: a later copy under another account does not change its owner, and a rewritten or truncated transcript no longer removes it. Folded totals keep token categories per model, so rate updates still reprice them. Each request's context tier (above 100K for Claude Haiku 5.5, above 272K for OpenAI long context) is kept, because those rates apply per request; a future per-request threshold would apply to folded history only at these tiers.

The previous JSON index (`activity-index.json`) is migrated once, including cached records for deleted transcripts, then removed. Unchanged transcripts are not re-read.

## Accounting

Claude: deduplicate by message ID + request ID across content blocks and copied files. Synthetic responses are excluded. Input, cache reads, 5m cache writes, 1h cache writes, and output are separate categories. Advisor iterations are attributed to their own model. Thinking tokens are already part of output.

Codex: prefer `token_usage_record` per-response usage, deduplicate by response ID across copied logs. The subsequent cumulative `token_count` snapshot is not counted again. Older sessions use `last_token_usage`, guarded by cumulative counters and event signatures. Copied fork-history bursts are suppressed. Cached input and cache writes are part of input and are subtracted before uncached input is priced. Reasoning is part of output.

API-equivalent USD estimates use current first-party published token rates checked on 2026-11-04, with Fable/Mythos 5 and 5.2 rates added and checked on 2026-11-09, not historical invoice rates or subscription spend. Known speed/geography premiums and OpenAI >272K request premiums apply. Claude Haiku 5.5 has a per-request 100K input threshold. Unspecified Claude cache-write TTL is estimated at 5 minutes; unspecified Codex TTL at 30 minutes. Tool charges, taxes, negotiated discounts and missing speed metadata are not included. Unknown models still contribute tokens; cost is explicitly unavailable or a lower bound (`≥`) when only part of the period is priced.

Fable 5 and Mythos 5 use $10 input, $50 output, $1 cache read, $12.50 5-minute cache write and $20 1-hour cache write per million tokens. These are distinct from Fable/Mythos 5.1, whose cache reads cost $0.25/MTok.

Fable 5.2 and Mythos 5.2 use $8 input, $40 output, $0.20 cache read, $10 5-minute cache write and $16 1-hour cache write per million tokens. The same rates apply across the full 1M context window. Fast mode doubles all token rates; the existing US residency premium stacks with it. Explicit `-fast` model IDs carry the same premium, applied only once even when `speed: fast` is also present. Dated snapshots and `[1m]` annotations are normalized as for other supported models. Existing token-only cache records are repriced automatically without a transcript backfill.

GPT-6.2 Sol and Astra rates were checked on 2026-11-20. Standard short-context rates per million tokens for input, output, cache reads, 30-minute writes and 12-hour writes are $2/$10/$0.10/$2.50/$5 for Sol and $8/$40/$0.40/$10/$20 for Astra. Both use 2× input and cache rates and 1.5× output rates above 272K input tokens. Fast doubles the applicable rates. The Ultrafast estimate uses the current published multiplier, 3× before March 1, 2027, Pacific time, and 6× starting on that date. Cached token records pick up these rates on the next scan.

First-party pricing references:
- https://platform.claude.com/docs/en/about-claude/pricing
- https://platform.claude.com/docs/en/models/fable-5-2/overview
- https://platform.claude.com/docs/en/build-with-claude/fast-mode
- https://developers.openai.com/api/docs/pricing
- https://developers.openai.com/api/docs/models/gpt-6.2-sol
- https://developers.openai.com/api/docs/models/gpt-6.2-astra
- https://developers.openai.com/api/docs/models/gpt-6.1-sol
- https://developers.openai.com/api/docs/models/gpt-5.6-luna

Parser research cross-checked against T3 Code (MIT), commit `95e53a54dbd312fea7e8a2ef94514dc5f1c8ee3d`:
- https://github.com/pingdotgg/t3code/blob/95e53a54dbd312fea7e8a2ef94514dc5f1c8ee3d/apps/server/src/provider/Drivers/claudeUsage.ts
- https://github.com/pingdotgg/t3code/blob/95e53a54dbd312fea7e8a2ef94514dc5f1c8ee3d/apps/server/src/provider/Drivers/codexUsage.ts
- https://github.com/pingdotgg/t3code/blob/95e53a54dbd312fea7e8a2ef94514dc5f1c8ee3d/apps/server/src/usage/usagePricing.ts

Bundled rates come first. A model the bundled table doesn't list is priced from LiteLLM's community list (`model_prices_and_context_window.json` on GitHub), checked at most hourly with a conditional request and saved to `~/.usage-bar/model-prices.json`; offline, the last saved copy is used. Only first-party chat entries (no provider prefix) are kept. Their long-context tiers (`*_above_<N>k_tokens`) are used as published, without the bundled OpenAI premium on top; folded history resolves them at its stored tiers, so a 200K tier applies to folded totals only above 272K. Speed and US-residency premiums apply the same way as for bundled rates. Missing cache rates fall back to 0.1× input for reads and 1.25× for writes. A model in neither list is never mapped to a guessed price, and its name is listed in the cost tooltip.

## Model coverage audit — November 9, 2026

The 90-day local index contained 16 distinct model labels before repair. Fable 5 was missing a rate and is now priced. One Codex response labeled `unknown` had an earlier `thread_settings_applied.model` identifying GPT-6.1 Terra. The parser now reads this field, and affected existing files with unknown-model records are replayed once to repair them while respecting model switches. Missing transcripts retain their cached consumption.

`codex-auto-review` remains explicitly unpriced: no public API token rate was established from the official OpenAI pricing and Auto-review documentation or local model metadata. It is not mapped to an unrelated model or assumed free in an API-equivalent estimate. Its tokens remain counted and its cost is marked as incomplete. This is separate from whether subscription safety checks are billed. All other observed model identifiers have a bundled rate.
