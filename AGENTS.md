This is a Blood workspace (`workspace.blood` + `reader/workspace.blood` + `.blood` packages).
Keep application logic, UI, and updates in shared Blood packages (`reader/core`, `reader/viewstate`, `reader/updates`, and `reader/app`). Limit platform-specific native code to thin OS integration shims (`reader/app/macos_launch.m` on macOS; `reader/app/portal.c` and `reader/app/desktop.c` on Linux).
Run `blood guide` for syntax/laws, `blood guide std` for typed stdlib signatures, and `blood guide list` for all topics.
Run `blood check` and `blood test` after edits (both auto-sync disk); run `make test` to test the full `reader` workspace.
