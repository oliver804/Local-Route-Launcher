"""Local fixtures, no system extension or external network."""
LOOP = "127.0.0.1"
TARGETS = {"probe": "local.route.TransparentLab.Control",
           "gemini": "com.google.GeminiMacOS;/Applications/Gemini.app/*",
           "muse": "com.meta.endo;/Applications/Muse.app/*"}
auth = {}
reply = b'\x05\x00\x00\x01\x7f\x00\x00\x01'
