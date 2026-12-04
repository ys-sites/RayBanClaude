# Status: RayBan Claude (handover 2026-10-24)

## What it is
Turns Philip's Ray-Ban Meta (Gen 2) or the iPhone into Claude's eyes and ears – "like Meta AI, but with Claude". The iPhone app (wake word "Hey Claude"/"Claudi") talks over Wi-Fi or Tailscale to Claude Code (Claude subscription) on the Windows PC; without a PC, as a fallback, directly via the Claude API. A copy of `mrdulasolutions/visionclaude`, renamed to RayBan Claude and tailored to Ray-Ban Meta Gen 2.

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

## Done recently
- 2026-12-03: Personal stylist + Butler voice (branch `stylist`). Not tested on hardware.
- 2026-12-03: Thrift mode + live scan (branch `thrift-mode`). Not tested on hardware.
- 2026-12-03: Version 2.2.0 (branch `upgrade-voice-audio`): voice quality modes, Kokoro voice, lower API cost. Not tested on hardware.
- 2026-10-24: Version 2.1.0 on `main`: iPhone app in Jarvis look + glasses gestures (off by default); handover from the local chats (18.–20.10.) incorporated.
- 2026-10-24: Cloud start hook (Philip's skills in cloud sessions).
- 2026-10-20: Gestures (double-tap, Capture button) and iPhone app in Jarvis look built on separate branches, builds green.
- 2026-10-19: Release v2.0.0. Project page + dashboard in Jarvis look; installer fix; "like Meta AI" (camera on request, pocket mode); glasses take priority; link with the Claude app; on the go via the subscription (Tailscale) + memory; wake word, phone actions, direct mode; security check.
- 2026-10-18: Import as RayBan Claude, security holes fixed, Windows support, Meta DAT 1.0.1, German.

## Open / next steps
- Build and test `stylist` (contains 2.2.0 + Thrift + Stylist; none of the three branches has been built in CI yet). Real-store test of continuous mode: OCR hit rate at 7 fps medium resolution, remark timing, cost per 10 min, battery/heat of glasses and iPhone; listen to the Butler blend and tune weights/pitch.
- Test Thrift mode in a real store: does Motion attach (needs Motion enabled for the app in the Wearables Developer Center / developer mode)? Tune the pause, blur (minSharpness 25) and same-item (10) thresholds; check hit quality and cost per 10 min.
- Test 2.2.0 on hardware: the voice-quality modes with the glasses (does the camera still work in "High quality, iPhone mic"? does "while speaking" break the DAT session?), Kokoro download/latency/stability (FluidAudio warns of an Apple BNNS crash in long Kokoro sessions on iOS 26.4+, issue #889), small print at 1024 px. Then decide the defaults.
- **None of this has been tested on real hardware (glasses + iPhone)** – the most important open point; background listening is also untested.
- Test gestures on real glasses (Settings → Ray-Ban Meta → Gestures): Does the Capture button arrive while the camera is running? Do the glasses additionally take a photo of their own? Does the open session block Meta AI? Then decide whether they should be on by default.
- Publish release v2.1.0 on GitHub (not possible from the cloud session – `gh` has no login there); the workflows then attach Setup.exe and .ipa themselves.
- Add new screenshots in Jarvis look to the README (`docs/images/app-*.png`, 600 px wide) and the project page (embedded, 520 px): they are available as the artifact `ios-screenshots` in the workflow "iOS screenshots"; the download from the cloud failed because of the network allowlist (`*.blob.core.windows.net`).
- Delete the old branches `claude/reverent-moore-d93bfa` and `claude/zealous-pascal-dfcf80` (after Philip's OK).
- Issue #1 (VibeWorks): update dependencies, among others `@anthropic-ai/sdk` 0.135 → 1.3 (major).
- Idea: token protection on foreign Wi-Fi networks – mutual verification without a plain-text token (on Wi-Fi the app only sends the token to the stored home address).
- Known limits: memory leak in the Meta DAT SDK on Gen 2 (~4 MB/min, Meta issue #324) → restart the app in long sessions; Wi-Fi connection HTTP only (with token); prompt injection via camera images cannot be fully avoided.
- Not possible / not yet: tap and hold on the temple (Meta does not release the gesture), live translation, music, reading out notifications; Android app missing.
- The installer is not signed with a paid certificate (SmartScreen warning).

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
