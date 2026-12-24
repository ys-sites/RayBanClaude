# Status: RayBan Claude (updated 2026-12-23)

## What it is
Turns Ray-Ban Meta (Gen 2) or the iPhone into Jarvis — Claude's eyes and ears in a calm butler persona ("Hey Jarvis", with "Hey Claude" kept as a fallback). The iPhone app talks over Wi-Fi or Tailscale to Claude Code (Claude subscription) on the Windows PC, or runs standalone in No PC mode directly via the Anthropic Messages API. Forked at `ys-sites/RayBanClaude` (originally adapted from `diegohosilver/RayBanClaude` / `mrdulasolutions/visionclaude`).

## Goal
- The glasses should feel like Meta AI, but with Claude.
- Camera only on request – no continuous filming; a photo only when the question needs one.
- The glasses take priority for camera, microphone and speakers; the iPhone only steps in.

## Current state
On `main` (version **2.1.0**, 24.10.; v2.0.0 from 19.10. is the latest published release):
- **iOS app** (SwiftUI, Meta DAT SDK 1.0.1, English UI): hands-free wake word even with the iPhone locked, camera only on request, glasses take priority over iPhone/other headsets, phone actions (timer, alarm, reminders, photos, location; call/message/navigation always with confirmation), memory, 11 expert modes, QR pairing, direct mode with API key only as a fallback. Builds in GitHub Actions; `.ipa` without a Mac via Sideloadly (`docs/IPHONE-OHNE-MAC.md`).
- **On the go via the Claude subscription:** the app reaches the PC via Tailscale over mobile data too.
- **Channel server** (`channel/`, Bun, MCP channel for Claude Code) with dashboard at `http://localhost:18790` (local only), conversation history and memory copy on the PC, bridge to the Claude desktop app (tool "glasses").
- **Gateway server** (`server/`, Node/TS) for operation without confirmations; by default only read-only MCP tools.
- **Windows installer** `RayBanClaude-Setup.exe` (Inno Setup, release with checksum): installs Bun + Claude Code, firewall only for home Wi-Fi and Tailscale, link with the Claude app; plus `setup.cmd`/`start.cmd`.
- **Project page** (GitHub Pages, `docs/index.html`, strict CSP) and dashboard in Jarvis look; 39 bugs fixed in `docs/BUGFIXES.md`.

New in 2.1.0 (from the branches of 20.10., merged into `main` on 24.10.):
- **iPhone app in Jarvis look** (from `claude/zealous-pascal-dfcf80`): HUD colors (midnight blue, cyan, gold) centrally in `HUDStyle.swift`, reactor rings around the microphone button (still with "Reduce Motion"). Visuals only, controls unchanged.
- **Glasses gestures** (from `claude/reverent-moore-d93bfa`, Meta's experimental module `MWDATInputs`): double-tap on the touchpad = Claude listens right away, Capture button short press = photo + "What do you see?", Back = cancel. With gestures the glasses session stays open, the camera is added per photo and turns off again 15 s later. Switch *Settings → Ray-Ban Meta → Gestures (experimental)*, **off by default** – then as before: session only for the photo.
- Both branches merged (conflict in `SettingsView.swift` resolved), iOS build green without warnings, simulator smoke test green.

New in 2.2.0 (branch `upgrade-voice-audio`, 03.12.):
- **Voice quality** (*Settings → Language & Voice*): Standard (default, unchanged: HFP call audio), "High quality, iPhone mic" (A2DP to the glasses, mode `.default`, iPhone mic listens), "High quality while speaking" (experimental: HFP for listening, A2DP only during playback; never while a glasses session is open; falls back to Standard for the app session on a setup error or a glasses error within 20 s of a switch). Logic in `AudioSessionManager` (`beginPlayback`/`endPlayback`).
- **Voice engine** (*Settings → Voice*): Kokoro-82M on-device via FluidAudio 0.18.5 (`KokoroSpeech.swift`; model ~100 MB downloaded on demand into Application Support, first sentence plays while the rest is synthesized, English only, falls back to the Apple voice), Apple voice, ElevenLabs. Users with a stored ElevenLabs key keep ElevenLabs. Microsoft edge-tts voices deliberately **not** built: the endpoint now needs an obfuscated client token (edge-tts `drm.py`), i.e. circumventing Microsoft's access control.
- **Cheaper direct mode**: default model Haiku 5.5, `max_tokens` 2048 (4096 after tool results; thinking counts against it), photos 1024 px / JPEG 0.7 (take_photo results too), fresh history after 4 questions or 2 with a photo, session cost line in *Settings → No PC* (reset by "New").

Thrift mode (branch `thrift-mode`, built on `upgrade-voice-audio`, 03.12.; build 14):
- **Thrift VisionMode** (green tag): one-line answers (brand, item, "about $X–Y", grab it / maybe / skip), price check via web search for sold listings, quick actions.
- **Live scan** (No PC + glasses only): "start thrift mode" / "start scanning" or the Start button; glasses camera stays on at 7 fps; a frame goes to Haiku 5.5 (768 px, JPEG 0.6, max 90 tokens, thinking off, cached cheat-sheet prompt, strict JSON) only when the head/picture is still ~0.8 s, the frame is bright and sharp enough, differs from the last one, and 2.5 s have passed. Speaks only for hits ≥ 0.7 confidence and ≥ the minimum resale, no repeat within 2 min, chime first. Auto-stop: 30 min, folded, taken off, cost limit, mode change.
- Head pause via Meta's experimental `MWDATMotion` (IMU) when available, always backed up by 32×32 picture comparison.
- "good call" / "bad call" / "save that" → finds log (thumbnails, CSV + photo export). Settings → Thrift: minimum resale, sizes, platform, cost limit, tick sound, editable flag/skip cheat sheet.

Personal stylist (branch `stylist`, built on `thrift-mode`, 03.12.; version 2.3.0, build 15):
- **Stylist mode** (gold, butler persona, "sir" / first name / nothing; 1–2 sentences). Speaks with its own Kokoro voice, default **Butler** = style vectors of bm_george 0.4 + bm_lewis 0.3 + bm_daniel 0.3 written as `bm_butler.bin` next to the FluidAudio voice packs, pitch −90 cents via `AVAudioUnitTimePitch` (offline). New Kokoro voices bm_lewis, bm_fable, bm_daniel.
- **Stylist scan** (`StylistScanner.swift`): scan speed Continuous (default) or On pause. Continuous: Apple Vision text recognition ~3/s on the iPhone (brand cheat sheet + loved brands, fuzzy; quality words), Claude Haiku at most ~1/s with up to 2 in flight on text hit / pause / scene change; every item in the frame as JSON (768 px, JPEG 0.6, max 220 tokens, thinking off, cached prompt with cheat sheet + profile summary); stale results dropped; one web search (sold prices, brand+item+color only) for items ≥ 0.75, max 15 per scan; "you walked past it" remarks, ≥ 20 s apart (quiet 40 / chatty 12, very high scores 6). Auto-stop 30 min, cost limit, glasses folded/off/camera gone, iPhone critical heat; falls back to On pause when the iPhone is hot or battery < 20 %.
- **Style profile** (`StyleProfile.swift`, Application Support, `.completeFileProtection`): sizes, fit, build, undertone, colors/brands/styles with counts (1 mention nudges, 2 or "never/always" sticks), budget. Voice setup ("set up my style profile", 8 questions), learning from comments via a Haiku JSON extraction checked against an allowlist and the user's own words; Settings with plain-English summary, delete buttons, Undo. Sizes now live here (Thrift uses them).
- Shortlist ("save it", "where was it", "what's on my shortlist", "clear shortlist"), "quiet" / "talk more". One-file backup (profile + shortlist + finds with photos) via share sheet, import via Files.
- Not done: style profile for the PC bridge (would touch `channel/`; skipped as risk).

Upgrade 4 — Real price data & reference matching (branch `price-data`, built on `stylist`, 04.12.; version **2.4.0**, build **16**, CI green):
- **Real market data (`PriceData.swift`, `PriceDataService.swift`, `PriceDataViews.swift`):** eBay Browse API (`EBAY_CA` Canada default, OAuth token cached, keyword + visual image search, 7-day disk cache per `marketplace|brand|item|size`, 4 s timeout) and SoldFetch REST API for actual sold prices, plus optional Google Cloud Vision Web Detection brand fallback when Claude confidence < 0.65. App runs smoothly without API keys (falls back cleanly to labeled estimates).
- **Programmatic `PriceVerdict`:** separates real sold comps, asking comps (discounted conservatively), and Claude estimates; factors in condition warnings, thrift tag price, minimum resale, and budget before returning `grabIt` / `maybe` / `skip`.
- **Visual taste memory (`LikedItemsStore.swift`):** on-device Apple Vision `VNFeaturePrintObservation` matching against items the user rated `"good call"`, `"save it"`, or `"I bought it"` (no cloud embedding cost).
- **Opt-in Calendar awareness (`CalendarContextProvider.swift`):** EventKit (off by default, today & tomorrow only) for subtle outfit context and time warnings while shopping.
- Research & attributions documented in `docs/THRIFT-RESEARCH.md` and `docs/CREDITS.md`.

Upgrades 6 & 7 — Jarvis persona, standout-piece Stylist, colors, My Closet, tag reading & fake check (branch `closet`, built on `price-data`, 04.12.; version **2.5.0**, build **17**, CI green):
- **Wake word & Jarvis butler persona (`WakeWord.swift`, `DirectClaudeClient.swift`, `StylistScanner.swift`):** `"Hey Jarvis"` primary wake word (`"Hey Claude"` kept as fallback), calm butler tone across all modes.
- **Standout-piece Stylist mode:** resale pricing is **off by default** in Stylist mode (toggleable in Settings) so live scanning surfaces genuinely impressive fabrics, tailoring, and palette/closet matches rather than resale flips; supports `"Read my style back to me"`, `"What should I wear to university today?"`, `"I'm going out with friends after class. What should I change?"`, `"Does this fit the style I'm trying to build?"`, and natural taste-learning comments.
- **Color & profile import (`StyleProfile.swift`, `StylistViews.swift`):** one-tap Files import for private local `my-colors.json` and `my-style-profile.json` (which also seeds My Closet staples); personal media and profiles stay strictly out of Git.
- **My Closet (`ClosetStore.swift`, `ClosetViews.swift`):** on-device wardrobe catalog with `"Add this to my closet"`, `"What does this go with?"` (free on-device compatibility + duplicate check before a compact text-only Haiku check), and inclusion in one-file style backups.
- **On-device tag reading (`TagReader.swift`):** free Apple Vision OCR extraction for RN/CA numbers, vintage Made-in origins (`USA`, `Canada`, `Japan`, `Italy`, `England`, `Scotland`, `Portugal`, `France`), union tags, premium fabrics, and size matching (`"Who made this?"` / `"Check the RN"`).
- **Guided fake check (`AuthenticityChecker.swift`):** 4-shot close-up inspection (`"Is this real?"` — logo, neck tag, care tag, hardware) with blur gate prompting the iPhone camera when glasses shots are too soft, editable risky-brand list, and cautious red-flag verdicts.
- **Privacy & listing drafts (`PrivacyImageProcessor.swift`, `ThriftSettings.swift`):** on-device face blurring ON by default for saved photos and external API crops; `"I bought it"` generates a copy-ready `ListingDraft` (never auto-posted).
- Reusable skills added under `.claude/skills/` (`personal-fashion-stylist`, `firecrawl-search`, `firecrawl-scrape`).

Upgrade 5 — Efficiency pass (branch `efficiency`, built on `closet`, 04.12.; version **2.6.0**, build **18**, CI green, 0 warnings):
- **More on-device for free:** Apple Vision OCR (`TextSpotter` + `BrandMatcher`) is now the first gate on EVERY scan path (`ThriftScanner` and `StylistScanner`, both On pause and Continuous) — confirmed skip-list brands skip Claude completely; frames crop to the **center 60%** (`ImageTools.cropCenter`) with a full-frame fallback only if the crop finds nothing; `RecentFrameMemory` skips near-duplicate frames for **20 seconds** per item.
- **Cheaper Claude calls:** `"thinking": ["type": "disabled"]` on all short-answer paths (scans, Thrift one-liners, Stylist remarks, profile extraction, closet/tag helpers), keeping low-effort thinking only for open user questions or `"think harder"`; tight `max_tokens` per path (scans 150–200, short chat 150, profile extraction 120) with automatic single retry only when `stop_reason == "max_tokens"`; two-block prompt caching (stable rules + cheat sheet first, profile summary frozen and refreshed at most every **10 minutes** or next session, changing context last); Haiku 5.5 everywhere by default, escalating to Sonnet 5.5 only on `"think harder"` or above-budget buying decisions.
- **Smarter price lookups:** skipped when Claude's estimate is below `minResale`; keyed on `marketplace|brand|item|size` using OCR-detected size; SoldFetch/eBay always preferred over Claude web search (web search used only when price APIs return nothing).
- **Battery defaults:** Stylist scan defaults to **On pause** (2 fps stream via `RayBanManager`; Continuous available on request via `"continuous mode"` and auto-drops to On pause after **10 minutes without a hit**); glasses camera stream auto-releases after **60 seconds without a scan or question**; live camera preview rendering is disabled whenever the app is not in the foreground.
- **Usage telemetry (`UsageTracker.swift`, `UsageViews.swift`):** *Settings → No PC → Usage* tracks per-session and daily scans, free on-device skips, Claude calls, price lookups + cache hits, web searches, prompt cache hit rate (`cache_read_input_tokens` vs `input_tokens`), estimated cost in **CAD**, and **cost per hour of scanning**.

Stage 4 — Audio polish (branch `audio-polish`, built on `efficiency`, 04.12.; version **2.7.0**, build **19**, CI green, 0 warnings):
- **On-device voice cleanup (`SpeechAudioChain.swift`, `KokoroSpeech.swift`, `SpeechManager.swift`):** both Kokoro and Apple TTS run through an offline `AVAudioEngine` chain (80 Hz high-pass filter, gentle de-ess at 6.5 kHz / 8.5 kHz, K-weighted loudness normalization to **−16 LUFS** with soft-knee −1 dBFS peak limiting, plus Butler pitch shift in the same pass).
- **Ear-friendly text rewriter (`SpeechTextFormatter.swift`):** pure in-code preprocessing before TTS (no extra Claude call) — strips markdown/URLs, speaks price ranges and currency naturally (`"$55–$70"` → `"about fifty-five to seventy dollars"`), spells numbers and percentages as words, and breaks long responses into one-idea sentences of **≤ 20 words**.
- **Synthesized chimes (`WakeWord.swift`):** three distinct procedural sounds under 300 ms calibrated to **−12 dBFS** (no licensed audio): **hit found** (bright rising shimmer, 240 ms), **saved** (soft warm two-note interval, 260 ms), and **scan sent** (tiny 28 ms micro-tick).

Upgrade 8 — Jarvis guide, prices by default & smart sizing (branch `jarvis-guide`, built on `audio-polish`, 04.12.; version **2.8.0**, build **20**):
- **Prices back ON by default (`StyleProfile.swift`, `StylistScanner.swift`, `StylistViews.swift`):** `PriceMentionPolicy` (`always` / `whenWorthIt` / `never`, defaulting to `whenWorthIt`) gives both standout style/craft AND honest labeled resale value (`sold for about…` / `listed around…` / `my estimate is about…`) plus tag comparisons (`"Tagged 15, worth about 120"`).
- **Pointing & multi-item disambiguation (`JarvisGuideService.swift`):** `CurrentViewResolver` remembers every item's screen position and color so `"Which one?"`, `"the other one"`, `"the green one"`, and `"further left"` resolve cleanly; `maybeSuggestVibe` quietly highlights nearby rack pieces that match the user's vibe (max once per 30 s).
- **`"Guide me, Jarvis"` (`GuideMeController`):** zero-API live homing back to a previously flagged item using IMU yaw (`MWDATMotion`) + Apple Vision `VNFeaturePrintObservation` + left/center/right color-strip matching (`"Turn slightly left"`, `"You're close — right in the center"`, `"There it is, sir"`), stopping on `"got it"` or 90 s timeout.
- **Smart sizing & 2-frame Rescan (`SizeAdvisor`, `SessionViewModel.swift`):** M = fitted / L = relaxed tops, learning-mode 32/L pants that confirm/nudge from fit comments (`"fits perfect"`, `"too tight"`), EU 46–54 & Quebec French (`P/M/G/TG`) equivalents, vintage/Japanese sizing hints, and `"Rescan"` 2-frame 1024 px sharp capture.

Upgrade 9 — Butler interactions, real-time Barge-in & Unified Data Store (branch `butler`, built on `jarvis-guide`, 04.12.; version **2.9.0**, build **21**):
- **Real-time Barge-in & natural human conversation (`SpeechManager.swift`):** while Jarvis speaks on the `.voiceChat` AEC session, a lightweight barge-in recognizer stays armed with an echo-guard word filter — if the user cuts in mid-sentence, Jarvis halts speech immediately, preserves what was said, and handles the interruption naturally; also suppresses scan remarks during active human conversations (`isHumanConversationActive`) and extends follow-up listening to 15 s during active store trips.
- **Unified single source of truth (`UnifiedItemStore.swift`):** consolidates seen, flagged, shortlisted, basket, bought, put-back, and closet items into one deduplicated store with safe one-time legacy migration (backing up legacy files first), one-file archive export/import, and weekly auto-backup to Files.
- **Store trips, basket, budget, fitting room & Montreal home butler (`ButlerServices.swift`, `ButlerViews.swift`, `TagReader.swift`):** voice commands for trips (`"Starting a trip at Renaissance"` / `"Done shopping"`), basket & budget (`"Add to basket"`, `"Put it back"`, `"How much so far?"`, `"What's it worth?"`, `"Set budget 60"`), priority remark queue (grab-it > walked-past > vibe > info), fitting room quiet mode (`"Fitting room"` / `"Compare the two"`), recall & decision (`"Repeat that"`, `"Should I buy it?"`, `"Tell me more"`), free Open-Meteo weather outfits (`"What should I wear today?"`), closet-gap scanner boost (`"What's missing from my closet?"`), Quebec French tag reading (`Fait au Canada`, `laine`, `coton`, `cachemire`, `taille`), and `NWPathMonitor` offline basement scan queue.

Upgrade 10 — Tailor Shop UI redesign (branch `ui-tailored`, built on `butler`, 04.12.; version **2.10.0**, build **22**):
- **Warm Editorial / Tailor Shop aesthetic (`HUDStyle.swift`, `ContentView.swift`, `SettingsView.swift`, `docs/DESIGN-NOTES.md`):** replaced sci-fi cyan glows, pulsing reactor rings, and HUD grid lines with adaptive warm dark (`#0D0C0A`) & light (`#FBF6EE`) surfaces, **Antique Brass** accent (`#B89352` dark / `#9B7436` light), New York serif display headers, flat 12 pt hairline panels, quiet live status bar, Current Find card, active Trip strip, clean circle mic button (pulse only while actively listening), 6 organized Settings sections, `CFBundleDisplayName = Jarvis`, and an original serif `"J"` monogram app icon. Live Activity / WidgetKit extension intentionally skipped to preserve free Apple ID 3-app Sideloadly capacity.

Upgrade 11 — Condition grading & value impact (branch `condition`, built on `ui-tailored`, 04.12.; version **2.11.0**, build **23**):
- **Quick & guided close-up condition grading (`ConditionGrader.swift`, `PriceData.swift`, `ThriftSettings.swift`):** adds a full garment condition checklist (shape/collar/shrinkage, good vintage fade vs sun/bleach damage, stains, moth holes, crotch wear, heel drag, shoe sole crumbling) to live scans; `"Check condition"` / `"Any flaws?"` (or saying `"yes"` to `"Shall I check it over, sir?"` on high-value finds) walks through garment-specific close-up views (Tops, Knitwear held to light, Pants crotch/hems, Shoes soles/heels/creases) at 1024 px with Haiku low-effort thinking (~CA$0.002–0.005 per inspection), enforcing blur gating, face blurring on saved inspection photos, and `"front only"` honesty when partial.
- **Price & verdict integration (`PriceData.swift`, `SettingsView.swift`):** editable A–F condition multipliers (default `1.0 / 0.85 / 0.65 / 0.40 / 0.20`, no double-discounting on condition-matched comps, good-fade protection for vintage denim/workwear); grade C downgrades GRAB IT → MAYBE and D/F → SKIP unless rare; saves grade, flaws, and honest marketplace wording onto `UnifiedItem` + `ListingDraft`, and learns personal flaw tolerances (`"I don't mind pilling"`, `"that stain comes out easy"`) on-device.
- **Local knowledge graph (`Graphify`):** installed `graphifyy` + repo skill `.claude/skills/graphify/SKILL.md` with local AST graph in `graphify-out/` (git-ignored) to reduce token usage across sessions.

Custom JARVIS Voice Upgrade (branch `jarvis-voice`, built on `condition`, 04.12.; version **2.12.0**, build **24**):
- **Reusable `JarvisVoicePreset` & `JarvisDeliveryPlanner` (`JarvisVoicePreset.swift`, `KokoroSpeech.swift`, `SpeechAudioChain.swift`, `VoiceSettings.swift`):** replaces the generic muffled −90¢ Butler fallback with dedicated, streaming-safe JARVIS voice presets built on Kokoro-82M (Apache-2.0, zero actor cloning):
  - **`JARVIS – UK, cinematic (recommended)` (`bm_jarvis`, new default):** length-stratified British style-vector blend across Kokoro's 510 length tiers (short replies: 40% Daniel / 35% Lewis / 20% George / 5% Fable; medium: 48% Lewis / 30% Daniel / 15% George / 7% Fable; long: 54% Lewis / 28% Daniel / 18% George), 0.97× speed, subtle −25¢ high-overlap (16.0) formant-preserving pitch, vocative-safe butler delivery cadence (never clips `", sir."`; 270 ms pause after `sir.`, 340 ms dry-wit pause before pivotal clauses, 0.98→0.99→0.95 terminal rate fall), and tailored 6-band warm-editorial EQ (+1.4 dB @ 165 Hz, −1.2 dB @ 380 Hz, +1.6 dB @ 3.1 kHz, de-ess @ 6.5/8.5 kHz) + gentle 1.8:1 vocal compression + −16 LUFS mastering (reusing `ys-sites/video` audio engineering targets).
  - **`JARVIS – Velvet Wit` (`bm_jarvis_velvet`):** 46% Lewis / 28% Daniel / 16% George / 10% Fable at −15¢ with full cinematic delivery & mastering.
  - **`Jarvis LVM Prime` (`bm_jarvis_lvm`):** verified Apache-2.0 `broduer/Jarvis` Prime recipe (55% Lewis / 30% Daniel / 15% George) with vocative-safe measured pacing.
  - **`Butler (Legacy)` (`bm_butler`):** preserved intact as fallback alongside all stock Kokoro voices; added live *"Preview selected voice"* button in *Settings → Voice*.
- **Audio comparison lab (`audio-tests/jarvis/`):** 7 rendered WAV candidates (full 3-line showcase + individual line clips) + offline interactive comparison UI (`index.html`).

## Done recently
- 2026-12-04: Custom JARVIS voice upgrade (`jarvis-voice`, 2.12.0 / build 24): `JarvisVoicePreset`, length-stratified British vectors, vocative-safe butler delivery planner, warm-editorial EQ/dynamics mastering, and 7-candidate audio comparison lab (`audio-tests/jarvis/`).
- 2026-12-04: Upgrades 8–11 (`jarvis-guide` 2.8.0, `butler` 2.9.0, `ui-tailored` 2.10.0, `condition` 2.11.0 / build 23) + Real-time Barge-in + Graphify skill setup + `STAND.md` updated.
- 2026-12-04: Stage 4 audio polish (branch `audio-polish`, 2.7.0 / build 19) — CI green, 0 warnings.
- 2026-12-04: Upgrade 5 efficiency pass (branch `efficiency`, 2.6.0 / build 18) — CI green, 0 warnings.
- 2026-12-04: Upgrades 6 & 7 + Jarvis persona + My Closet + TagReader + Fake Check (branch `closet`, 2.5.0 / build 17) — CI green.
- 2026-12-04: Upgrade 4 real price data + LikedItemsStore + EventKit calendar (branch `price-data`, 2.4.0 / build 16) — CI green.
- 2026-12-04: Thrift cost limit raised to `$1.00`, accidental upstream PR #6 closed, `stylist` CI green.
- 2026-12-03: Personal stylist + Butler voice (branch `stylist`). Not tested on hardware.
- 2026-12-03: Thrift mode + live scan (branch `thrift-mode`). Not tested on hardware.
- 2026-12-03: Version 2.2.0 (branch `upgrade-voice-audio`): voice quality modes, Kokoro voice, lower API cost. Not tested on hardware.
- 2026-10-24: Version 2.1.0 on `main`: iPhone app in Jarvis look + glasses gestures (off by default); handover from the local chats (18.–20.10.) incorporated.
- 2026-10-24: Cloud start hook (Philip's skills in cloud sessions).
- 2026-10-20: Gestures (double-tap, Capture button) and iPhone app in Jarvis look built on separate branches, builds green.
- 2026-10-19: Release v2.0.0. Project page + dashboard in Jarvis look; installer fix; "like Meta AI" (camera on request, pocket mode); glasses take priority; link with the Claude app; on the go via the subscription (Tailscale) + memory; wake word, phone actions, direct mode; security check.
- 2026-10-18: Import as RayBan Claude, security holes fixed, Windows support, Meta DAT 1.0.1, German.

## Open / next steps
- **Real hardware test (Ray-Ban Meta Gen 2 + iPhone via Sideloadly)** — highest priority; all CI builds (`stylist`, `price-data`, `closet`, `efficiency`, `audio-polish`) are untested on physical glasses:
  - Verify `"Hey Jarvis"` wake word in pocket/locked mode and Butler voice + new −16 LUFS audio cleanup chain (both Kokoro and Apple TTS) over glasses HFP/A2DP.
  - Test 2 fps `On pause` scanning vs 7 fps `Continuous` scanning in a real store: verify `PauseDetector` stillness at 2 fps (`pictureFreshWindow = 1.6 s`), 60% center crop hit rate, 20 s frame dedup, blur (`minSharpness = 25`), same-item (`10`) thresholds, remark timing, and 60 s idle camera release.
  - Verify `Settings → Usage` prompt cache hit rate (`cache_read_input_tokens`) and real CAD/hr spend after 15–30 minutes of browsing.
  - Verify eBay Browse (`EBAY_CA`) and SoldFetch API keys once developer approval completes; test `Import style profile (my-style-profile.json)` and `My Closet` on-device.
  - Test `MWDATMotion` IMU attachment and experimental glasses gestures (`Settings → Ray-Ban Meta → Gestures`).
- Merge `audio-polish` into `ys-sites/RayBanClaude` `main` once hardware testing passes (never touch upstream `diegohosilver/RayBanClaude`).
- Known limits: memory leak in the Meta DAT SDK on Gen 2 (~4 MB/min, Meta issue #324) → restart the app in long sessions; Wi-Fi connection HTTP only (with token); prompt injection via camera images cannot be fully avoided.
- Not possible / not yet: tap and hold on the temple (Meta does not release the gesture), live translation, music, reading out notifications; Android app missing; PC bridge does not read the iPhone style profile.
- The Windows installer is not signed with a paid certificate (SmartScreen warning).

## v2.13.0 — camera calibration (branch `camera-calibration`, Prompt 12, Dec 2026)
- Gaze camera calibration (QR samples, eye-level crop, wide 78% view by default), automatic glasses/iPhone camera selection, stale-photo guard, chat images (full frame + exact crop sent to Claude, source label, eye-level status), privacy fail-safe, keyboard coverage.
- Usage screen gains an All-time total (Settings → Usage); PC / Claude-subscription use is not counted, only direct API (No PC) calls on the iPhone.
- English-only UI: `CFBundleDevelopmentRegion` is `en` (was `de` from the German upstream, which made SDK errors appear in German); user-facing errors go through `UserFacingError` so a non-English system/SDK error text is replaced by a fixed English message.
- Chat captures only claim "eye level ✓" when the calibration is verified (`calibratedAt` set by a completed calibration run); the stored "Sent" image is the exact JPEG sent to Claude.
- Still to verify on real glasses: connected/disconnected/asleep camera, capture failure, reconnect during a request, wide/close-up cropping, QR calibration, keyboard layout. Pushes to this branch do not trigger the "Build iOS app" workflow — dispatch it manually (Actions → Build iOS app → Run workflow → `camera-calibration`).

## v3.0.0 — works out of the box, new look (branch `jarvis-simple`, Dec 2026, build 26)
- **Glasses picture:** the app streams HEVC (`.hvc1`), which the Meta SDK's `makeUIImage()` cannot decode, so live view, scanners and silent photos never received a frame. `VideoFrameDecoder.swift` decodes with VideoToolbox. Session errors are now read, a stream without pictures is restarted (max 3 times), Meta DAT SDK 1.2.0.
- **"Hey Jarvis, start thrifting":** natural start/stop wording, a failed privacy check no longer freezes the scan, 5 min idle limit, talk nearby only delays a find, API problems are spoken. Jarvis also points out good-looking pieces without resale value (switch in Settings). Finds: voice, haptic, home screen, lock-screen notification in the background. A live scan is not saved as a video; "record video" stays separate.
- **UI:** four tabs (Home, Finds, Chat, Settings), burgundy on pale pink, Outfit headings (OFL), light only. Tokens in `HUDStyle.swift`, building blocks in `Kit.swift`.
- **Guided glasses page** (`GlassesSetupView.swift`, logic in `GlassesSetup.swift`): Claude key (checked against `/v1/models`), microphone, link, wear, test picture. Settings cut to the essentials; everything else is under Advanced.
- **Only the user can do:** Meta developer verification (required for Developer Mode since 2026-12-09), Developer Mode in Meta AI V302+, glasses software V130+ (V129 ends the camera when the hands-free microphone opens).
- **To verify on real glasses:** test picture, a 10-minute thrift scan, whether Jarvis is audible while the camera streams (Meta issues #256, #358), pocket mode.
- Screenshots of every screen: Actions → iOS screenshots (`-demo…` arguments in `DemoMode.swift`).

## Important info
- Tests/build: `cd channel && bun test` · `cd server && npm run build` · iOS via `ios-build.yml` (XcodeGen from `ios/project.yml`).
- Other workflows: `server-tests.yml`, `windows-installer.yml`, `ios-screenshots.yml`, `vibeworks-check.yml`.
- Start: `start.cmd` (Claude Code with `--dangerously-load-development-channels`, NOT with `--dangerously-skip-permissions`).
- Port channel/dashboard: 18790. Data on the PC: `%USERPROFILE%\.claude\channels\raybanclaude` (history 30 days, `.env`).
- Keep the MCP SDK in the channel on `~1.32` (newer ones may negotiate protocol 2026-07-28 → no channel).
- TypeScript rules from the plugin *typescript-patterns-enforcer*; regexes in `channel/lib/patterns.ts`.
- Secrets only in `.env` / `ios/Secrets.xcconfig` (both ignored).
- Sideloadly: sign in with the Apple ID (= email address); a team ID is not needed.

## Philip's requirements
- Repo **public** (github.com/MoinMornhart/RayBanClaude), MIT license.
- **No update function** planned.
- Everything in English (replies, comments, app interface, docs).

This file is kept up to date while working: after every larger step adjust "Current state" and "Open".
