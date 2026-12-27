This is a Blood package (`package.blood` + `.blood` files).
Keep application logic in shared Blood packages (`reader/core` and `reader/viewstate`). Limit platform-specific code to native UI and OS integration (`mac.m` + `reader.blood` + `updates/` on macOS; `reader/app` on Linux).
Run `blood guide` for syntax/laws, `blood guide std` for typed stdlib signatures, and `blood guide list` for all topics.
Run `blood check` and `blood test` after edits (both auto-sync disk).
