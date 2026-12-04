window.JARVIS_CANDIDATES = {
  "dialogue": [
    {
      "id": "line1_diagnostic",
      "label": "Line 1 \u2014 Systems Diagnostic",
      "text": "Good evening, sir. I've taken the liberty of running a complete systems diagnostic. Everything appears to be functioning within acceptable parameters."
    },
    {
      "id": "line2_proposition",
      "label": "Line 2 \u2014 Dry Wit",
      "text": "An interesting proposition, sir. Though I suspect we may wish to reconsider the implications."
    },
    {
      "id": "line3_welcome",
      "label": "Line 3 \u2014 Warm Return",
      "text": "Welcome back, sir. Shall we pick up where we left off?"
    }
  ],
  "has_rubberband": true,
  "candidates": [
    {
      "id": "01-baseline-butler",
      "title": "01 \u00b7 Current App Butler (Baseline)",
      "tag": "Baseline",
      "recipe": "40% George + 30% Lewis + 30% Daniel \u00b7 \u221290\u00a2 raw pitch \u00b7 1.00\u00d7 flat",
      "notes": "Existing RayBanClaude Butler preset before upgrade. Heavy \u221290\u00a2 pitch shift on a brighter George-heavy base with flat pacing.",
      "recommended": false,
      "showcase_file": "01-baseline-butler.wav",
      "lines": [
        {
          "id": "line1_diagnostic",
          "label": "Line 1 \u2014 Systems Diagnostic",
          "text": "Good evening, sir. I've taken the liberty of running a complete systems diagnostic. Everything appears to be functioning within acceptable parameters.",
          "file": "lines/01-baseline-butler__line1_diagnostic.wav",
          "duration_s": 8.89,
          "synth_ms": 5153.8
        },
        {
          "id": "line2_proposition",
          "label": "Line 2 \u2014 Dry Wit",
          "text": "An interesting proposition, sir. Though I suspect we may wish to reconsider the implications.",
          "file": "lines/01-baseline-butler__line2_proposition.wav",
          "duration_s": 5.4,
          "synth_ms": 3085.8
        },
        {
          "id": "line3_welcome",
          "label": "Line 3 \u2014 Warm Return",
          "text": "Welcome back, sir. Shall we pick up where we left off?",
          "file": "lines/01-baseline-butler__line3_welcome.wav",
          "duration_s": 2.83,
          "synth_ms": 1634.1
        }
      ],
      "metrics": {
        "median_f0_hz": 115.4,
        "spectral_centroid_hz": 1815.0,
        "total_duration_s": 17.11,
        "cpu_synth_s": 9.87,
        "rtf_cpu": 0.577,
        "target_lufs": -16.0
      }
    },
    {
      "id": "02-jarvis-lvm-prime",
      "title": "02 \u00b7 Jarvis LVM Prime (broduer/Jarvis)",
      "tag": "Community Apache-2.0",
      "recipe": "55% Lewis + 30% Daniel + 15% George \u00b7 0\u00a2 pitch \u00b7 LVM clause pacing",
      "notes": "Verified Apache-2.0 broduer/Jarvis vector with natural ~105 Hz register and clause-based delivery planner.",
      "recommended": false,
      "showcase_file": "02-jarvis-lvm-prime.wav",
      "lines": [
        {
          "id": "line1_diagnostic",
          "label": "Line 1 \u2014 Systems Diagnostic",
          "text": "Good evening, sir. I've taken the liberty of running a complete systems diagnostic. Everything appears to be functioning within acceptable parameters.",
          "file": "lines/02-jarvis-lvm-prime__line1_diagnostic.wav",
          "duration_s": 10.07,
          "synth_ms": 4715.4
        },
        {
          "id": "line2_proposition",
          "label": "Line 2 \u2014 Dry Wit",
          "text": "An interesting proposition, sir. Though I suspect we may wish to reconsider the implications.",
          "file": "lines/02-jarvis-lvm-prime__line2_proposition.wav",
          "duration_s": 5.98,
          "synth_ms": 2874.4
        },
        {
          "id": "line3_welcome",
          "label": "Line 3 \u2014 Warm Return",
          "text": "Welcome back, sir. Shall we pick up where we left off?",
          "file": "lines/02-jarvis-lvm-prime__line3_welcome.wav",
          "duration_s": 3.71,
          "synth_ms": 2464.4
        }
      ],
      "metrics": {
        "median_f0_hz": 116.5,
        "spectral_centroid_hz": 1969.0,
        "total_duration_s": 19.75,
        "cpu_synth_s": 10.05,
        "rtf_cpu": 0.509,
        "target_lufs": -16.0
      }
    },
    {
      "id": "03-blend1-aristocratic-rp",
      "title": "03 \u00b7 Blend 1 \u2014 Aristocratic RP Precision",
      "tag": "Custom Blend 1",
      "recipe": "42% Daniel + 38% Lewis + 20% George \u00b7 \u221220\u00a2 formant-safe \u00b7 0.97\u00d7",
      "notes": "Daniel-led crisp Received Pronunciation articulation anchored by Lewis's low-mid floor and George's warmth.",
      "recommended": false,
      "showcase_file": "03-blend1-aristocratic-rp.wav",
      "lines": [
        {
          "id": "line1_diagnostic",
          "label": "Line 1 \u2014 Systems Diagnostic",
          "text": "Good evening, sir. I've taken the liberty of running a complete systems diagnostic. Everything appears to be functioning within acceptable parameters.",
          "file": "lines/03-blend1-aristocratic-rp__line1_diagnostic.wav",
          "duration_s": 8.8,
          "synth_ms": 4407.6
        },
        {
          "id": "line2_proposition",
          "label": "Line 2 \u2014 Dry Wit",
          "text": "An interesting proposition, sir. Though I suspect we may wish to reconsider the implications.",
          "file": "lines/03-blend1-aristocratic-rp__line2_proposition.wav",
          "duration_s": 5.4,
          "synth_ms": 2547.2
        },
        {
          "id": "line3_welcome",
          "label": "Line 3 \u2014 Warm Return",
          "text": "Welcome back, sir. Shall we pick up where we left off?",
          "file": "lines/03-blend1-aristocratic-rp__line3_welcome.wav",
          "duration_s": 2.92,
          "synth_ms": 1691.7
        }
      ],
      "metrics": {
        "median_f0_hz": 114.8,
        "spectral_centroid_hz": 1919.0,
        "total_duration_s": 17.12,
        "cpu_synth_s": 8.65,
        "rtf_cpu": 0.505,
        "target_lufs": -16.0
      }
    },
    {
      "id": "04-blend2-dry-wit-velvet",
      "title": "04 \u00b7 Blend 2 \u2014 Dry-Wit Velvet",
      "tag": "Custom Blend 2",
      "recipe": "46% Lewis + 28% Daniel + 16% George + 10% Fable \u00b7 \u221215\u00a2 \u00b7 0.97\u00d7",
      "notes": "Mature Lewis+Daniel backbone warmed by 10% Fable for understated dry wit and natural conversational rise-and-fall.",
      "recommended": false,
      "showcase_file": "04-blend2-dry-wit-velvet.wav",
      "lines": [
        {
          "id": "line1_diagnostic",
          "label": "Line 1 \u2014 Systems Diagnostic",
          "text": "Good evening, sir. I've taken the liberty of running a complete systems diagnostic. Everything appears to be functioning within acceptable parameters.",
          "file": "lines/04-blend2-dry-wit-velvet__line1_diagnostic.wav",
          "duration_s": 8.8,
          "synth_ms": 4903.6
        },
        {
          "id": "line2_proposition",
          "label": "Line 2 \u2014 Dry Wit",
          "text": "An interesting proposition, sir. Though I suspect we may wish to reconsider the implications.",
          "file": "lines/04-blend2-dry-wit-velvet__line2_proposition.wav",
          "duration_s": 5.48,
          "synth_ms": 3042.6
        },
        {
          "id": "line3_welcome",
          "label": "Line 3 \u2014 Warm Return",
          "text": "Welcome back, sir. Shall we pick up where we left off?",
          "file": "lines/04-blend2-dry-wit-velvet__line3_welcome.wav",
          "duration_s": 3.05,
          "synth_ms": 1817.8
        }
      ],
      "metrics": {
        "median_f0_hz": 113.7,
        "spectral_centroid_hz": 2025.0,
        "total_duration_s": 17.33,
        "cpu_synth_s": 9.76,
        "rtf_cpu": 0.563,
        "target_lufs": -16.0
      }
    },
    {
      "id": "05-blend3-stratified-authority",
      "title": "05 \u00b7 Blend 3 \u2014 Stratified Authority",
      "tag": "Custom Blend 3",
      "recipe": "Length-stratified (Short: Daniel/Lewis \u00b7 Mid/Long: Lewis/Daniel/George + 5\u20137% Fable) \u00b7 \u221225\u00a2 \u00b7 0.97\u00d7",
      "notes": "Adapts style vectors across Kokoro's 510 length tiers: crisp wit on short replies, poised low-mid authority on full briefings.",
      "recommended": false,
      "showcase_file": "05-blend3-stratified-authority.wav",
      "lines": [
        {
          "id": "line1_diagnostic",
          "label": "Line 1 \u2014 Systems Diagnostic",
          "text": "Good evening, sir. I've taken the liberty of running a complete systems diagnostic. Everything appears to be functioning within acceptable parameters.",
          "file": "lines/05-blend3-stratified-authority__line1_diagnostic.wav",
          "duration_s": 8.85,
          "synth_ms": 4913.8
        },
        {
          "id": "line2_proposition",
          "label": "Line 2 \u2014 Dry Wit",
          "text": "An interesting proposition, sir. Though I suspect we may wish to reconsider the implications.",
          "file": "lines/05-blend3-stratified-authority__line2_proposition.wav",
          "duration_s": 5.48,
          "synth_ms": 3066.3
        },
        {
          "id": "line3_welcome",
          "label": "Line 3 \u2014 Warm Return",
          "text": "Welcome back, sir. Shall we pick up where we left off?",
          "file": "lines/05-blend3-stratified-authority__line3_welcome.wav",
          "duration_s": 3.01,
          "synth_ms": 1679.8
        }
      ],
      "metrics": {
        "median_f0_hz": 112.7,
        "spectral_centroid_hz": 1987.0,
        "total_duration_s": 17.34,
        "cpu_synth_s": 9.66,
        "rtf_cpu": 0.557,
        "target_lufs": -16.0
      }
    },
    {
      "id": "06-cinematic-jarvis-master",
      "title": "06 \u00b7 Cinematic JARVIS (Recommended Default)",
      "tag": "Full Preset \u00b7 Recommended",
      "recipe": "Stratified Authority vector + Dynamic Butler Cadence + \u221225\u00a2 formant-safe + Warm-Editorial EQ & \u221216 LUFS",
      "notes": "Complete cinematic preset: length-stratified British vector, poised pauses after 'sir' & dry-wit pivots, gentle chest presence (+1.4 dB @ 165 Hz), RP clarity (+1.6 dB @ 3.1 kHz), de-ess, and light glue compression.",
      "recommended": true,
      "showcase_file": "06-cinematic-jarvis-master.wav",
      "lines": [
        {
          "id": "line1_diagnostic",
          "label": "Line 1 \u2014 Systems Diagnostic",
          "text": "Good evening, sir. I've taken the liberty of running a complete systems diagnostic. Everything appears to be functioning within acceptable parameters.",
          "file": "lines/06-cinematic-jarvis-master__line1_diagnostic.wav",
          "duration_s": 9.79,
          "synth_ms": 5081.6
        },
        {
          "id": "line2_proposition",
          "label": "Line 2 \u2014 Dry Wit",
          "text": "An interesting proposition, sir. Though I suspect we may wish to reconsider the implications.",
          "file": "lines/06-cinematic-jarvis-master__line2_proposition.wav",
          "duration_s": 5.77,
          "synth_ms": 3117.4
        },
        {
          "id": "line3_welcome",
          "label": "Line 3 \u2014 Warm Return",
          "text": "Welcome back, sir. Shall we pick up where we left off?",
          "file": "lines/06-cinematic-jarvis-master__line3_welcome.wav",
          "duration_s": 3.36,
          "synth_ms": 1808.9
        }
      ],
      "metrics": {
        "median_f0_hz": 118.2,
        "spectral_centroid_hz": 2028.0,
        "total_duration_s": 18.91,
        "cpu_synth_s": 10.01,
        "rtf_cpu": 0.529,
        "target_lufs": -16.0
      }
    },
    {
      "id": "07-cinematic-jarvis-velvet",
      "title": "07 \u00b7 Cinematic JARVIS \u2014 Velvet Wit",
      "tag": "Full Preset \u00b7 Alternate",
      "recipe": "Dry-Wit Velvet vector (10% Fable) + Dynamic Butler Cadence + \u221215\u00a2 formant-safe + Warm-Editorial EQ & \u221216 LUFS",
      "notes": "Slightly warmer, conversational alternative using the 4-voice Dry-Wit Velvet vector through the full cinematic cadence & mastering chain.",
      "recommended": false,
      "showcase_file": "07-cinematic-jarvis-velvet.wav",
      "lines": [
        {
          "id": "line1_diagnostic",
          "label": "Line 1 \u2014 Systems Diagnostic",
          "text": "Good evening, sir. I've taken the liberty of running a complete systems diagnostic. Everything appears to be functioning within acceptable parameters.",
          "file": "lines/07-cinematic-jarvis-velvet__line1_diagnostic.wav",
          "duration_s": 9.78,
          "synth_ms": 4941.0
        },
        {
          "id": "line2_proposition",
          "label": "Line 2 \u2014 Dry Wit",
          "text": "An interesting proposition, sir. Though I suspect we may wish to reconsider the implications.",
          "file": "lines/07-cinematic-jarvis-velvet__line2_proposition.wav",
          "duration_s": 5.78,
          "synth_ms": 3266.9
        },
        {
          "id": "line3_welcome",
          "label": "Line 3 \u2014 Warm Return",
          "text": "Welcome back, sir. Shall we pick up where we left off?",
          "file": "lines/07-cinematic-jarvis-velvet__line3_welcome.wav",
          "duration_s": 3.32,
          "synth_ms": 1962.1
        }
      ],
      "metrics": {
        "median_f0_hz": 117.6,
        "spectral_centroid_hz": 2092.0,
        "total_duration_s": 18.88,
        "cpu_synth_s": 10.17,
        "rtf_cpu": 0.539,
        "target_lufs": -16.0
      }
    }
  ]
};
