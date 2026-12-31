# Free AI Capability Registry (operator-maintained)

**Registry status:** research baseline, not a promise of live capacity.  
**Last reviewed:** 2026-12-31  
**Purpose:** inventory API-accessible free capabilities for the FreeLLMAPI operator. Keep recurring free allocations, trials, card-gated credits, keyless/community pools, and paid services separate. Never infer free API access from a free chat website or open model weights.

## Non-negotiable registry rules

1. A provider is routable only when its current official API terms, model eligibility, region, quota, authentication and payment requirements are known.
2. A free web UI is not an API entitlement. Open weights are not hosted API credits.
3. Classify every offer as one of: `recurring_free`, `trial_credit`, `subscription_included`, `keyless_shared`, `free_ui_only`, `paid`, or `unverified`.
4. Record quota units exactly as published (tokens, requests, characters, audio seconds, Neurons, credits). Never convert Neurons/credits to tokens without measured model-specific data.
5. A provider's free quota is not guaranteed availability or an SLA. Read live account limits and honour 429/Retry-After. Do not automatically upgrade or enable pay-as-you-go.
6. Do not store API secrets in this file, source control, model metadata, logs, or client code. Secrets belong only in the encrypted API-key store.
7. Record data-use/training terms and retention where documented. Do not send sensitive user data to free tiers unless the operator explicitly accepts the provider's terms.
8. A capability can be listed here while remaining disabled until a real API key is added and a smoke test succeeds.

## Capability map

| Capability | Existing gateway surface / subsystem | Notes |
|---|---|---|
| Text chat and coding | `POST /v1/chat/completions`, `/v1/responses` | OpenAI-compatible routing and fallback |
| Vision / image understanding | Chat image content blocks | Requires vision-capable chat model; not the same as image generation |
| Image generation / editing | `POST /v1/images/generations` | Edit support is provider-specific; current gateway docs describe Cloudflare FLUX.2 and AI Horde source-image paths |
| Video generation | `POST /v1/videos/generations` | Asynchronous/slow jobs; provider adapter required; do not assume custom OpenAI endpoint support |
| Text-to-speech | `POST /v1/audio/speech` | OpenAI-compatible media endpoint support exists |
| Speech-to-text | `POST /v1/audio/transcriptions` | Separate transcription model registry |
| Embeddings | `POST /v1/embeddings` | Separate embedding registry |
| Reranking | Provider-specific / search or retrieval adapter | Must preserve rerank schema; not chat completion |
| Web search | `POST /v1/search` | Existing search-engine registry |
| Scrape / extract / crawl | Provider-specific search/extract adapters | Search and page extraction are distinct capabilities |
| OCR / document parsing | Provider-specific document/OCR adapter | Do not silently treat PDF/image bytes as ordinary chat text |
| Translation | Chat model or dedicated translation endpoint | Label model-based translation vs dedicated translation API |
| Music / sound effects / audio generation | Provider-specific media adapter | TTS is not music generation; track separately |
| Real-time voice | Provider-specific realtime/WebSocket adapter | Not interchangeable with batch STT/TTS |

## Provider ledger

The classifications below are conservative and reflect public documentation checked on the review date. Account-specific eligibility and limits must still be checked in the provider console before enabling a key.

### Recurring free API access (documented)

| Provider | Capabilities to evaluate | Access class | Published free allowance / condition | Integration status |
|---|---|---|---|---|
| Google Gemini API | Chat/coding, vision, selected image/audio understanding, selected TTS/STT, embeddings | `recurring_free` (model- and region-specific) | Selected models may be free in AI Studio Free tier; limits are project/model-specific and shown in AI Studio. Eligibility is account/project-dependent and some otherwise valid projects are explicitly ineligible for Free-tier inference. Free-tier content may be used to improve Google products. | Existing Google adapter; verify each model row and modality independently |
| Groq | Chat/coding, Whisper STT, Orpheus TTS | `recurring_free` | Free-plan limits are per model and organization. Current published examples include 10 RPM / 100 RPD for GPT-OSS models and Whisper limits of 1.8K audio seconds/hour and 7.2K/day. Check account limits. | Existing chat adapter; TTS/STT routes must be tested separately |
| Cloudflare Workers AI | Chat, vision, image, embeddings, reranking, audio/speech models where available | `recurring_free` | 10,000 Neurons/day on Workers Free, resets 00:00 UTC; shared compute budget across models. Some named frontier models require paid billing. | Existing Cloudflare adapter; model-level eligibility and modality coverage required |
| Tavily | AI web search, extract | `recurring_free` | 1,000 credits/month with free API key and no card; keyless mode is free but rate-limited. | Existing search adapter; already represented in search subsystem |
| Exa | Neural web search, contents, answers | `recurring_free` | Starter: $10 credits/month plus $10 bonus; no payment method required. | Existing search adapter; verify credit refresh and endpoint coverage |
| Cohere | Chat, vision, embeddings, rerank, transcription, parse | `trial_credit` (free trial key, limited) | Trial keys: 1,000 calls/month overall for many endpoints; endpoint-specific RPM limits apply. Production keys are paid. Do not treat as unlimited recurring production capacity. | Existing adapter(s) in code; keep clearly marked trial |
| NVIDIA NIM API Catalog | Chat, vision, embeddings and selected multimodal models | `unverified` / developer testing access | Free Developer Program prototyping access is advertised; fixed recurring quota is not published. Model and account restrictions apply. | Existing adapter may exist; do not assign a numeric monthly budget |
| Hugging Face Inference Providers | Text, image, video, audio, embeddings, classification and more | `paid` for Free users under current pricing docs | Current pricing documentation says Free users have no included Inference Provider credits; PRO/Team/Enterprise receive subscription-included credits. ZeroGPU Spaces are a separate shared community quota, not general Inference Providers API credits. | Do not count as a free general API pool; evaluate Spaces separately |

### Recurring/keyless or community pools (limited and variable)

| Provider / pool | Capabilities | Access class | Conditions | Integration status |
|---|---|---|---|---|
| AI Horde | Image generation, image-to-image; community inference | `keyless_shared` | Community volunteer capacity; queue and worker availability vary. No guaranteed throughput. | Existing adapter; keep low-priority and respect queue/status |
| Pollinations | Text, image, video, audio, embeddings and related model families | `keyless_shared` only when live catalog says generation price is zero and account has eligible Quest balance | Current docs require a secret key for generation. Zero-price models share 20 requests/minute and 2,000 requests per rolling 24h/account; some zero-priced rows can still be paid-only and safety checks can cost. Do not describe as anonymous unlimited/free. | Existing adapter; read live model catalog and reject paid-only/positive-price/safety-fee cases |
| Hugging Face ZeroGPU Spaces | Community-hosted model demos (various modalities) | `keyless_shared` / `unverified` per Space | Per-user daily compute quota and queue vary by Space; not equivalent to general Inference Providers API. | Existing HF Spaces adapter; require a live Space-specific test and quota metadata |
| Public/community inference endpoints | Varies | `unverified` | Capacity, terms, privacy, and uptime are not uniform. | Disabled until endpoint owner, licence, quota and data policy are verified |

### Free credits or free allowances that require a payment method / billing profile

| Provider | Capability | Access class | Free amount | Card / billing requirement | Decision |
|---|---|---|---|---|---|
| Brave Search API | Web/news/image/video search, AI answers | `recurring_free` credit | $5/month per plan | Card required to activate plan, even with $0 prepay | Exclude from no-card pool; optional only if operator accepts card requirement |
| Some Cloudflare frontier models | Chat/coding | `paid` | No free allocation for named restricted models | Paid billing or prepaid AI Gateway credits required | Never route from free-only pool |
| Any provider offering signup credit | Depends on product | `trial_credit` | Must be read from current account terms | Varies | Store expiry, card requirement and post-credit billing lock |

### One-time / expiring promotional credits (not recurring free)

These should never be included in a monthly free-budget total. Add a provider here only after confirming the current official offer and its expiry.

| Provider | Capability | Classification guidance |
|---|---|---|
| Deepgram | STT, TTS, voice agents, audio intelligence | Official pricing currently advertises $200 free credit to start, no card and no expiry; classify as finite promotional credit, not recurring monthly free |
| Cerebras (if offered to the account) | Chat/coding | Promotional credit may be time-limited and may require a payment method; verify account's current offer before recording |
| AssemblyAI | STT / audio intelligence | Treat any signup credit as finite trial credit; confirm current offer and expiry |
| Speechmatics / Gladia | STT / transcription | Treat promotional credits as finite trials unless official account page documents a recurring free allowance |
| Scaleway / Nebius / Novita / AI21 / Vercel AI Gateway | Model inference and/or media | Signup or promotional credits are not recurring; verify expiry, payment method and overage behavior |

### Not to count as free by default

- Mistral API Free mode: current official usage documentation says Free mode includes Vibe/Studio trial usage but **no API usage**; API requests with free-mode keys return 402 until paid API usage is enabled.
- Hugging Face Inference Providers for Free accounts: current pricing docs list no included credits. Do not count older $0.10 references without current confirmation.
- Puter: user-pays model / user-authorized account model; not a free server-side quota owned by this gateway.
- OpenRouter: free model variants are a limited model subset with request caps, not a broad guaranteed free inference allowance. Count only currently listed `:free` rows and observed account limits; never infer a fixed monthly token budget.
- Free chat websites, free app subscriptions, model weights, GitHub demos, and Spaces pages do not by themselves provide a production API quota.
- Brave Search: the recurring $5 monthly credits require a card and activated plan; it is not no-card.
- Paid-only/retired providers or models (including retired SambaNova rows) must be disabled, not silently kept in the free pool.


## What the current fork already implements (source-code allowlists)

This section is a code inventory, not a claim that every provider currently has a free model or working account key. The checked `main` branch already contains modality-specific registries in `server/src/services/media.ts`:

- **Generative media adapters** (`MEDIA_PLATFORMS`): `60db`, `cloudinary`, `blaze`, `aihorde`, `xkiro`, `nvidia`, `pollinations`, `cloudflare`, `siliconflow`, `google`, `speechify`, `electronhub`, `freeai`, `kenari`, `plugsky`, `ovh`, `mistral`, `novai`, `varosity`, `rime`, `groq`, `freetts`, `replicavox`, `typecast`, `cartesia`, `silvr`, `apify`, `hfspaces`.
- **Video adapters** (`VIDEO_PLATFORMS`): `pollinations`, `huggingface`, `novai`, `varosity`, `apify`, `hfspaces`.
- **Speech-to-text adapters** (`TRANSCRIPTION_PLATFORMS`): `60db`, `groq`, `cloudflare`, `typhoon`, `mistral`, `cohere`, `ovh`, `freeai`, `google`, `rime`, `electronhub`, `cartesia`, `silvr`, `speechflow`, `sttai`, `puter`.
- **Embeddings** are a separate model family and route; provider allowlists and model rows are maintained in `server/src/services/embeddings.ts` and the signed catalog.
- **Search** is a separate `search` modality. The code has dedicated adapters for Tavily, Exa, Firecrawl, Linkup, Parallel, Keenable, Outcrawl, TinyFish, SerpSearch and Brave.
- **Chat/coding and vision** use the chat provider registry and capability metadata; a model must explicitly advertise vision support to accept image input.

Important catalog behavior:
- Media, video, transcription, embeddings and search rows are not seeded from a bundled list of guessed models. They arrive through the published/signed catalog and are gated by the matching modality allowlist.
- The code documents a release gate: catalog rows are Premium first and become available on Free after 30 days. This is a product/catalog eligibility gate, separate from the provider's own free quota.
- Adding a provider class alone does not create an enabled model row. The signed catalog must contain a model entry, correct modality, free-tier eligibility and accurate quota metadata.
- The source tree already contains 117 provider registration calls in `server/src/providers/index.ts` (some are OpenAI-compatible gateways and some specialist adapters). This is not 117 verified free API providers.

## No-card free inventory versus integrations

Do not turn every adapter into a free provider. For each current catalog row, check all of:
1. Provider's official price and free allowance.
2. Whether a card, billing profile, phone verification, region, invitation, or paid subscription is required.
3. Whether the allowance is recurring, one-time, or shared across keys/models.
4. Whether the specific model is zero-priced and enabled for this account.
5. Whether the current provider API accepts the modality in the catalog row.
6. Whether a smoke test succeeds without enabling pay-as-you-go.

The operator-facing free inventory must be built from the intersection of (a) the signed model catalog, (b) the adapter allowlist for that modality, (c) provider's current official free-tier rules, and (d) the user's own enabled/healthy credentials. Never infer a free route from the provider registration list alone.

## Required machine-readable fields for every provider/model row

The live catalog should expose at least:

- `provider_id`, `display_name`, `model_id`
- `capabilities[]`: `chat`, `vision`, `image_generation`, `image_edit`, `video_generation`, `tts`, `stt`, `music_generation`, `realtime_voice`, `embeddings`, `rerank`, `search`, `scrape`, `ocr`, `translation`
- `access_class`: one of the seven classes above
- `requires_api_key`, `requires_card`, `requires_phone_verification`, `requires_paid_plan`
- `quota_value`, `quota_unit`, `quota_period`, `quota_scope` (account / organization / project / key / IP / model)
- `resets_at` or `expires_at`; `overage_behavior` (hard stop / paid overage / downgrade / unknown)
- `region_restrictions[]`, `data_training_policy`, `retention_policy`
- `official_pricing_url`, `official_api_docs_url`, `last_verified_at`
- `integration_status`: `implemented`, `catalog_only`, `adapter_needed`, `blocked`, `retired`
- `smoke_test_status`, `last_smoke_test_at`, `last_error_class`

Never store credentials in catalog rows. Keep the runtime model catalog authoritative for model IDs and current availability; this ledger is an operator-facing eligibility/verification layer, not a replacement for signed upstream catalog data.

## Integration and release checklist

- [ ] Compare this fork's adapter registry with upstream before adding any duplicate adapter.
- [ ] Inspect the exact provider adapter, modality registry, route, schema, and UI tab before claiming a capability works.
- [ ] For every new provider, add adapter tests with mocked upstream responses, timeout/429 handling, retry-after handling, malformed response handling, and secret-redaction checks.
- [ ] For image/video/audio, test binary response handling, MIME type, content size, async job polling, timeout, and provider/model response headers.
- [ ] For image editing, verify that the provider actually accepts source images; never send edit requests to text-to-image-only models.
- [ ] For STT, test supported MIME types, file size, language hints, timestamps/segments and empty-audio behavior.
- [ ] For music generation and realtime voice, implement their native request/response and streaming/WebSocket contracts; do not alias them to TTS.
- [ ] For search/scraping, normalize citations/URLs and isolate fetch failures; enforce SSRF protections on any URL-fetching endpoint.
- [ ] Keep free quotas as hard limits. Do not silently enable billing, paid overages, or a paid fallback.
- [ ] Add model rows only after official source review and a successful key-backed smoke test.
- [ ] Run server unit tests, migration tests, lint, full build, Docker build, and a deployment smoke test before changing the running Altare service.
- [ ] Preserve the current working deployment and data volume; deploy only an immutable tested image digest with a rollback path.

## Official sources reviewed

- Google Gemini API: https://ai.google.dev/gemini-api/docs/get-started and https://ai.google.dev/gemini-api/docs/pricing
- Groq rate limits: https://console.groq.com/docs/rate-limits
- Groq TTS: https://console.groq.com/docs/text-to-speech
- Cloudflare Workers AI pricing: https://developers.cloudflare.com/workers-ai/platform/pricing/
- Pollinations API docs and model/pricing rules: https://gen.pollinations.ai/docs
- Tavily keyless and monthly allowance: https://docs.tavily.com/documentation/keyless and https://docs.tavily.com/sdk/javascript/quick-start
- Exa Starter plan: https://exa.ai/pricing/
- Cohere trial-key limits: https://docs.cohere.com/docs/rate-limits
- Hugging Face Inference Providers pricing: https://huggingface.co/docs/inference-providers/pricing
- Brave Search API pricing and card requirement: https://api-dashboard.search.brave.com/documentation/pricing and https://api-dashboard.search.brave.com/documentation/quickstart
- Deepgram pricing: https://deepgram.com/pricing

## Source-backed cautions

- Google Gemini Free-tier eligibility is not universal; the provider says eligibility is evaluated automatically at account/project level. A valid API key or successful model-list call does not prove inference is free-tier enabled.
- Cloudflare's 10,000 Neurons/day is one shared compute allowance, not 10,000 calls or tokens; some models require paid billing.
- Groq limits are organization-level and vary by model. Use the live account Limits page, not a copied quota.
- Pollinations' zero-price models share account-level rolling limits; the presence of a zero-price model does not guarantee the entire request is free.
- Tavily offers a free keyless mode and 1,000 monthly credits with a free key; keyless access is rate-limited.
- Exa advertises $10/month Starter credits plus a bonus without a payment method.
- Brave's recurring $5 credit requires a card and activated plan.
- Hugging Face Inference Providers are pay-as-you-go for Free accounts under current docs; do not count a free UI/Space as general API credit.
- Cohere's free trial is rate-limited and 1,000 calls/month; production keys are paid.
- Deepgram's $200 is a finite starting credit, not recurring free quota.
