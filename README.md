# Jardascast for iPhone

Personal, ad-free video casting app (browser with tabs, video finder, cast to Chromecast, LG and other DLNA TVs, Roku, and Fire TV with the Jardascast TV app). iPhone version of the Android app.

- `Core/` shared logic in plain Swift (tested on Linux and macOS: `cd Core && swift test`)
- `App/` the SwiftUI app
- `project.yml` XcodeGen project; GitHub Actions builds `Jardascast.ipa` on every push (Actions tab > latest run > Artifacts). Personal content in `App/Encrypted` is only unpacked when the `LOVE_KEY` secret is set, and then the IPA artifact is encrypted too. Pack it with `tools/encrypt-love.sh`; `tools/add-love.sh` adds it to a downloaded IPA instead.

Install for free with SideStore: see INSTALL.md.
