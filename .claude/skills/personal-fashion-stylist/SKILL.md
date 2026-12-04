---
name: personal-fashion-stylist
description: Analyze a user's current wardrobe photos/video and inspiration references, run natural-light color guidance, research matching lookbooks and local retailers with Firecrawl (sending only generic terms), build occasion-ready outfits, and generate a privacy-safe style profile JSON for RayBan Claude.
---

# Personal Fashion Stylist Skill (for RayBan Claude)

A reusable workflow for turning local wardrobe photos, inspiration folders, and public fashion research into a personal style profile, color palette, outfit playbook, and live smart-glasses stylist configuration — without ever leaking personal photos, videos, names, or private profiles to external searches or Git.

## Privacy & Git Guardrails (Mandatory)
1. **Never send personal data to web searches or Firecrawl:** Strip names, faces, photo paths, and personal profiles. Send only generic garment, color, fit, fabric, season, retailer, and occasion keywords.
2. **Never commit personal media or generated profiles to Git:** Keep `Data of me/`, `Inspired fashion/`, `my-colors.json`, `my-style-profile.json`, and `my-outfit-guide.md` outside the repository (or strictly git-ignored).
3. **Verify before citing:** Only quote prices, URLs, and fabric details verified by Firecrawl scrape/search on the current date. If a page is gated or unreachable, state so explicitly and leave price/availability unverified.

## Step 1: Visual Taste Extraction (Local Only)
1. Sample distinct frames from any user video (`ffmpeg -vf "fps=1,scale=720:-1"`) into a temporary scratch folder.
2. Inspect both the user's current-style folder and inspiration folder visually.
3. **Deduplicate outfits:** Group repeated angles/shots of the same outfit so ten photos of one outfit count as one example.
4. **Ambiguous group shots:** Exclude multi-person photos unless the user is unmistakably identifiable.
5. Extract concrete patterns across: silhouette, fit, trouser shape, layering, color contrast, fabric texture, footwear, accessories, and formality — citing filenames so the user can audit every conclusion.
6. **Natural-light color check:** Inspect the clearest outdoor/window-lit shots. Explain undertone, value, and contrast in plain English, honestly flag lighting limitations (e.g. absence of a white-balance paper card), and provide two 30-second side-by-side mirror comparisons using garments the user already owns. User preferences always override rules.

## Step 2: Public Fashion & Curation Research (Firecrawl)
Use the local `firecrawl-search` and `firecrawl-scrape` skills:
1. Build generic search queries from specific observed combinations (e.g. `"mens pleated relaxed wide leg trousers beige charcoal site:simons.ca OR site:uniqlo.com/ca"`).
2. Scrape the strongest product and lookbook pages to verify fabric, fit, local currency price, and date checked.
3. Define **three style directions**:
   - **Everyday elevated** (closest to current clothes)
   - **Bridge** (connects current wardrobe to inspiration references)
   - **Bolder / going out** (higher polish or statement proportion)
4. **Standout-piece curation eye (non-resale focus):** When thrifting or shopping with smart glasses, prioritize the human-touch signals that make a piece genuinely impressive rather than resale math:
   - Rich natural fabrics & drape (heavy wool, cashmere, alpaca, dense brushed felt, crisp linen, thick ribbed knit, full-grain leather/suede, selvedge denim)
   - Elevated silhouettes & proportions (cropped/boxy jackets, single/double-pleat high-rise trousers, Johnny-collar/ribbed knit polos, structured coats)
   - Craftsmanship details most shoppers miss (horn/shell buttons, heavy metal zippers like Talon/RiRi/Lampo/YKK Excella, clean stitching, vintage provenance labels, natural patina)
   - Personal harmony (flattering face color, closet compatibility, zero duplicate clutter)

## Step 3: Wearable Outfit Builder
1. Build occasion-specific outfits (e.g. 3 campus/workday outfits accounting for weather, walking, backpack, indoor/outdoor temp swings; 3 going-out outfits showing 1–2 swaps that convert a daytime look into evening).
2. Anchor around garments actually visible in the user's photos, labeling every item explicitly as:
   - *"I saw you wearing this"*
   - *"a similar piece would work"*
   - *"this would be a new purchase"*
3. Specify top, bottom, layer, shoes, 1 optional accessory, and a 1-sentence reason tied to their taste.
4. Finish with the **3 wardrobe additions** that unlock the highest number of outfit combinations. Leave size/budget open if unknown.

## Step 4: RayBan Claude Integration (No-PC Mode)
1. Export local JSON files outside Git:
   - `my-colors.json` → import via **Settings → Style profile → Import colors**
   - `my-style-profile.json` → import via **Settings → Style profile → Import style profile**
2. Keep live scanning fast and private: rely on the saved on-device style profile + My Closet without running web/Firecrawl searches per frame.
3. Spoken responses stay concise (1–2 natural sentences, Jarvis butler style): name whether the item fits their taste, cite the visible feature supporting that call, and suggest one owned item to wear it with.
