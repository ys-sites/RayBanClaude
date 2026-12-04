# Design Notes (Upgrade 10 — Tailored UI)

- **Source & license:** Guided by the Open Design craft rules (`anti-ai-slop.md`, `color.md`, `typography.md`, `state-coverage.md`, `accessibility-baseline.md`, `laws-of-ux.md`) and direction from `warm-editorial`, `luxury`, and `apple` kits in `ys-sites/video` (Apache-2.0 / MIT upstream notices respected; zero proprietary assets copied).
- **Single accent — Antique Brass (`#B89352` dark / `#9B7436` light):** Fits a quiet tailor's shop and brass hanger/menswear hardware without sci-fi neon or default Tailwind indigo; capped at ≤ 2 visible uses per screen.
- **Surfaces & contrast:** Warm near-black lacquer (`#0D0C0A`) with cream ink (`#F7F1E5`) in Dark Mode and warm off-white (`#FBF6EE`) with espresso ink (`#201914`) in Light Mode; flat surfaces, 1 px warm hairlines, consistent 12 pt radius, zero glows/gradients/colored left borders.
- **Typography:** Apple New York (`.fontDesign(.serif)`) reserved for display moments (item names, Jarvis's last line, trip titles); SF Pro sentence case for all UI copy with Dynamic Type support; SF Symbols regular weight only, zero emoji icons.
- **Motion & states:** Removed all idle animations (`ReactorRings`, decorative grid); kept only a Reduce-Motion-aware listening pulse and explicit empty, loading, error, and offline states written in Jarvis's voice.
