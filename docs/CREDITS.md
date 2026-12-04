# Credits & Third-Party Acknowledgements

RayBan Claude is open source under the MIT License (fork of `mrdulasolutions/visionclaude`, original code © 2026 MR Dula Solutions).

## Thrift & Resale Research Credits

Ideas and rules incorporated into Upgrade 4 (`price-data`) were informed by the following MIT-licensed open-source projects:

- **Thrifting Assistant (`nerdwright/thrift-resale-scout`)** — MIT License, © Nerdwright.
  Informed our wearables value/flaw/fake prompt rules, SOLD / ASKING / estimate price labeling, sell-through rate (STR) bands, and tiered tagged-price buy rules.
- **resell-agent (`wuisabel-gif/resell-agent`)** — MIT License.
  Informed our 10%-trimmed median/IQR comp calculation, 15% active-asking discount when sold comps are unavailable, eBay Browse API used-clothing filtering, and local liked-items visual reference library architecture (implemented natively on iOS with Apple Vision feature prints).
- **TrueHue (`bankielewicz/TrueHue`)** — MIT License.
  Informed our natural-daylight color analysis protocol, curated neutrals, and side-by-side draping check workflow (`my-colors.json`).
- **CSA-Net (`owj0421/DeepFashion` → `bigohofone/csa-net`)** — Apache-2.0 License.
  Informed our category-conditioned on-device closet compatibility rules (no Polyvore dataset downloaded or shipped).
- **Marqo-FashionCLIP / FashionSigLIP (`marqo-ai/marqo-FashionCLIP`)** — Apache-2.0 License.
  Reviewed for on-device fashion embedding feasibility (research only; not bundled).
- **Firecrawl (`firecrawl/firecrawl`)** — Search and scrape skills used for public fashion research and retailer verification.

## Core SDKs & Models

- **Meta Wearables Device Access Toolkit (`facebook/meta-wearables-dat-ios`)** — Subject to the Meta Wearables Developer Terms.
- **FluidAudio (`FluidInference/FluidAudio`)** — On-device Kokoro-82M CoreML text-to-speech.


## Custom JARVIS Voice & Audio Mastering (v2.12.0)

- **Kokoro-82M** (`https://huggingface.co/hexgrad/Kokoro-82M`, Apache License 2.0) — base open-weight TTS model and British English voice embeddings (`bm_lewis`, `bm_daniel`, `bm_george`, `bm_fable`).
- **Jarvis LVM** (`https://huggingface.co/broduer/Jarvis`, Copyright 2026 StealthAI, Apache License 2.0) — reference `jarvis-prime` linear blend recipe (`55% bm_lewis + 30% bm_daniel + 15% bm_george`) and prosody-aware clause pacing concept (`delivery.py`, `audio.py`), adapted here with vocative-preserving rules and original length-stratified vectors.
- **ys-sites/video audio engineering skills** (`https://github.com/ys-sites/video`, `ffmpeg-skill` `audio.py` & `loudness.py`) — 80 Hz HPF, gentle de-essing, light vocal compression, and −16 LUFS / −1 dBTP mastering targets.
- **No actor voice cloning:** All JARVIS presets are original synthetic blends of permissively licensed Kokoro-82M British voice vectors. No Marvel, Disney, or Paul Bettany audio was used.
