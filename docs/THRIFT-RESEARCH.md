# Thrift Research Notes (Upgrade 4)

Summary of open-source thrift/resale projects reviewed before implementing real price data, smarter verdicts, on-device visual matching, and capture improvements. Licenses were checked before adopting any idea.

## 1. `nerdwright/thrift-resale-scout`
- **License:** MIT
- **What we took:**
  - Strict price labeling: every price range clearly identifies whether it is **SOLD**, **ASKING**, or **est.** (spoken as "sold for about…", "listed around…", or "my estimate is…").
  - Wearables identification and value-killer rules folded concisely into our cached Thrift and Stylist system prompts: read brand/size/care/style-code/RN/CA tags; check construction cues (zipper brand, single-stitch hems, union tags, Made in USA/Canada/Japan/Italy/England); watch for youth sizing on adult-looking items (roughly halves value); flag condition killers (stains, holes, pilling, broken zippers, sweatband staining, crumbling midsoles, heel drag) and counterfeit risk on high-risk hype/luxury brands (require high confidence before BUY).
  - Sell-through rate (STR) bands (`sold90d / (sold90d + active)`): 60%+ fast, 50–59% healthy, 30–49% slower, under 30% slow (slow sellers downgrade to MAYBE unless profit clears double the threshold).
  - Tiered tagged-price buy math (under \$20 COGS needs ~3×; \$20–\$100 needs ~2× and healthy margin) implemented directly in Swift in `PriceVerdict.swift`.
- **What we skipped & why:**
  - Multi-category non-wearables packs (silver/melt, ceramics, books, art, furniture): out of scope for our menswear thrift/stylist focus and would bloat cached prompt tokens.
  - Batch haul boards and Chrome-extension scraping: we operate hands-free on smart glasses one item at a time over official/REST APIs, never browser scraping.

## 2. `thomasJudge2142/thrift-scout`
- **License:** None specified (all rights reserved by default). **No code or text was copied.**
- **What we took (concepts written from scratch in Swift):**
  - **Adaptive relative sharpness gate:** In addition to our fixed Laplacian variance floor (`minSharpness`), track a short rolling window of recent frame sharpness and require the candidate frame to be near the recent sharpness peak (`>= 75%` of recent max) so autofocus hunting or slight motion smear right after stopping is skipped in favor of a crisper frame.
  - **Optional Google Cloud Vision Web Detection fallback:** When the vision model cannot confidently identify an item's brand, send the image to Google Cloud Vision `WEB_DETECTION` and feed back best-guess labels and matching page titles as untrusted hints.
- **What we skipped & why:**
  - Cloudflare Worker backend + Gemini Search grounding: our app runs directly from the iPhone in No-PC mode with keys in the iOS Keychain and Claude Haiku 5.5.
  - Running Vision Web Detection on every captured frame: too expensive and slow for continuous glasses scanning; we run it only on demand / low-confidence brand fallbacks and keep it off by default with a per-session cap.

## 3. `manojmallick/resaleradar`
- **License:** Repository unavailable (GitHub API returned HTTP 404 at review time; no public mirror found).
- **What we took (concept from the upgrade brief, implemented from scratch):**
  - Factoring **time-to-sell / recency of sales** (median days since sale from 90-day sold comps alongside 90-day sell-through rate) into the programmatic BUY/MAYBE/SKIP verdict instead of relying on raw price alone.
- **What we skipped & why:**
  - Repository contents could not be inspected because the repo was not publicly accessible.

## 4. `wuisabel-gif/resell-agent`
- **License:** MIT
- **What we took:**
  - **Trimmed-outlier comp statistics:** Drop the extreme 10% on each tail before computing median and interquartile range (25th–75th percentile), preventing junk/lot/outlier listings from skewing resale ranges.
  - **Active-asking haircut:** When only active eBay asking prices are available (no sold data), apply a 15% discount (`× 0.85`) when scoring the resale anchor while clearly labeling the spoken/displayed range as **ASKING** ("listed around…").
  - **eBay Browse API client-credentials pattern:** Token caching until expiry and filtering used clothing (`conditionIds:{3000}`, category `11450`).
  - **Local reference library of your own liked/bought photos:** Adapted for iOS using Apple's built-in on-device `VNGenerateImageFeaturePrintRequest` instead of a desktop CLIP model — zero API cost, fast on Apple Neural Engine, stored locally and included in style backups.
- **What we skipped & why:**
  - Unofficial scrapers (Poshmark, ThredUp, The RealReal, Mercari): ToS risk and brittle HTML selectors.
  - eBay Sell API / automatic listing creation and desktop GUI: our glasses workflow is for in-store buying decisions, not publishing listings.
  - eBay Marketplace Insights API (`buy.marketplace.insights`): gated behind separate eBay partner approval; we use SoldFetch REST API for real sold comps today.
