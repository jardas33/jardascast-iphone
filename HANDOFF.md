# Jardascast for iPhone: handoff

Jardascast is a personal, ad-free app for browsing video sites, finding the videos on a page and casting them to a TV. This repo is the iPhone version. It is a SwiftUI port of the Android app (Kotlin, kept separately) with the same features and behaviour. It's a personal project, not for the App Store.

## Repositories
- **github.com/jardas33/jardascast-iphone** (PUBLIC). This is the live repo, and it builds the app.
- An older private repo exists. Its history contains personal content, so **never make it public**. Nothing new goes there.
- The owner's GitHub account has a billing problem, and GitHub Actions does not run in private repos. That is why the live repo is public.
- Rule: nothing personal goes in this repo (see "Private love mode").

## Build (no Mac needed)
- `.github/workflows/build.yml` runs on every push to `main` and on manual dispatch:
  - **test-core** (ubuntu, `swift:6.0-noble` container) runs `swift test` in `Core/`. 16 tests.
  - **build** (macos-15):
    1. Picks the newest Xcode.
    2. Runs `brew install xcodegen` and then `xcodegen generate` (from `project.yml`).
    3. Builds unsigned with `CODE_SIGNING_ALLOWED=NO`.
    4. Zips `Payload/Jardascast.app` into `Jardascast.ipa`.
    5. Uploads it as an artifact.
    6. Publishes it to the GitHub release with the tag **`latest`**: https://github.com/jardas33/jardascast-iphone/releases/download/latest/Jardascast.ipa
- The build is unsigned on purpose. SideStore signs it on the phone.
- Local logic testing on Linux: `cd Core && docker run --rm -v $PWD:/src -w /src swift:6.0-noble swift test`. The SwiftUI app itself can only be compiled in CI.
- Optional CI secret `LOVE_KEY`: if set, CI unpacks the private content and encrypts the IPA artifact. It is currently **not set**, which is the intended setup.

## Install route (free, no paid Apple account)
The full steps are in `INSTALL.md`. In short:
- **One-time setup from a PC.** Use iloader to install SideStore, turn on Developer Mode, and install the LocalDevVPN app.
- **Install the app.** Add `Jardascast.ipa` in SideStore with the + button.
- **Renewal.** Free Apple IDs sign apps for 7 days. SideStore re-signs on the phone, with no computer needed.
- **Renew reminder.** The app reads `embedded.mobileprovision` to know its expiry. It shows the days left and a Renew button that opens `sidestore://` (see `Services.swift`, `Signing`). The reminder appears on the home page when 2 days or fewer are left.
- **Recommendation.** Use a separate, throwaway Apple ID for SideStore.

## Architecture
- **`Core/`** is the SwiftPM package `JardasCore`. It is pure Foundation, so it compiles and tests on Linux.
  - `VideoDetector`: classify media, `junkReason` (ads, previews, clips under 45 s), `pickMain`.
  - `AdBlock`: domain list, compaction, and WebKit content-rule JSON in 50k-rule chunks.
  - `Hls`: playlist parse, variants, quality cap, AES-128, rewrite through the relay.
  - `Dlna` / `Roku`:
    - SOAP envelopes and description parsing.
    - DIDL metadata, plus extras for the Jardascast TV app (`jc:headers`, `jc:subtitles`, `jc:love`).
    - Roku ECP.
  - `CastV2`: Chromecast CASTV2 protocol written from scratch (protobuf framing, Default Media Receiver `CC1AD845`, heartbeat, media status).
  - `Players`: the `RemotePlayer` protocol plus `DlnaPlayer`, `RokuPlayer` and `Discovery`.
  - `Net`: BSD-socket HTTP server and UDP.
  - `Relay`: the local server on ports 8765 to 8767:
    - `/r/` is an HMAC-signed header proxy.
    - `/c/` serves phone files.
    - `/h/` turns HLS into one continuous TS stream for LG and other DLNA TVs.
    - `/s/` converts subtitles to VTT.
    - `/tv` serves the Android APK for Fire TV.
  - `Text`: episodes, M3U, subtitles.
  - `Crypto`: SHA256/HMAC.
- **`App/Sources/`** is the SwiftUI app.
  - `BrowserTab` (WKWebView, popup and redirect blocking, script injection) and `AdBlockManager` (compiles the rule lists and updates the ad list weekly).
  - `CastManager`: connect, send, fallbacks, autoplay of the next episode, playlist, sleep timer. `CastNet` handles the Chromecast TLS connection and Bonjour.
  - `AppModel` / `RootView` / `MainViews` / `RemoteView` / `ListViews` / `SettingsView` are the UI. `Store` holds settings and lists as JSON in Library.
  - `Services` (EpisodeFinder, KeepAlive silent audio, NowPlaying, Signing) and `Media` (phone player with picture-in-picture, downloads, phone files).
  - `LoveMode.swift` holds the hidden love mode.
- **`App/Resources/`**:
  - `js/*.js` are the injected scripts, extracted from the Android Kotlin sources.
  - `adhosts.txt` holds about 253k ad domains (HaGeZi Pro + StevenBlack).
  - `jardascast-tv.apk` is the Android app 0.15.0, served to Fire TV.
- **`project.yml`**:
  - Bundle id `dev.jardascast.app`, iOS 16+.
  - Background audio, local network and Bonjour services `_googlecast._tcp` and `_jardascast._tcp`.
  - URL schemes `jardascast://` and query schemes `sidestore` / `altstore`.

## iOS limits and the workarounds used
- **WKWebView cannot intercept network requests.**
  - Video detection is JavaScript only. It hooks fetch/XHR and players, and reads PerformanceObserver resource entries.
  - Ads are blocked with WKContentRuleList, never on media.
- **Multicast SSDP needs Apple's multicast entitlement**, which free accounts can't get. Discovery therefore uses:
  - a unicast M-SEARCH sweep of the /24 subnet;
  - Bonjour;
  - "Add TV by address".
- **Background.** The app keeps running while casting by playing silent audio (`.playback` category).
- **Chromecast remote D-pad seeking** would need a custom receiver, which means paid Google Cast registration.

## Private love mode
It's hidden and off by default. Five quick taps on the home logo unlock it (each tap at most 1.2 s after the last).
- **The code is generic.** It reads `love/love.json` and its pictures from the app bundle. If they're missing, the feature stays completely hidden.
- **The content is never on GitHub.** It's added to the downloaded IPA with `tools/add-love.sh` (unzip, copy `love/` into `Payload/*.app/`, re-zip). SideStore signs whatever is inside.
- Android builds from 0.16 on contain the private pictures, so the repo keeps the 0.15 APK. `add-love.sh` swaps in `Private/jardascast-tv.apk` (the current Android APK) when that file exists.
- **Encrypted copy.** `App/Encrypted/love.tar.enc` (AES-256-CBC, pbkdf2) is made with `tools/encrypt-love.sh`. The key is kept outside the repo.

## Status (2026-12-13)
- Up to date with Android 0.19. Since 0.15 the port added:
  - in-page episode lists (`current.js`, `epclick.js`, `#lumaclick=N` in `EpisodeFinder`);
  - "Ep N · Show" titles (`Episodes.niceTitle`);
  - dropping stale videos when a site switches episodes in place;
  - skip intro (phone button, OK twice on the TV remote, site intro times from `onIntro`/`onOutro`, auto skip, `jc:intro` for the TV app);
  - skip end credits;
  - a TV going idle in the last 10 s counts as finished.
- CI is green and 18 Core tests pass.
- **Not yet tested on a real iPhone.** Every UI flow, casting to real TVs, the content blockers on device, double-OK timing and the renew reminder are unverified.
- Next:
  1. Get on-device feedback.
  2. Keep in step with Android. To port its page scripts, regenerate `App/Resources/js` from the Kotlin sources, keep the iOS PerformanceObserver block in `detect.js`, and add any new `LumaBridge` methods to `bridge.js`.
