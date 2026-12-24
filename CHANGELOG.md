# Changelog

All notable changes to Orbrisa. The format follows [Keep a Changelog](https://keepachangelog.com), versions follow [Semantic Versioning](https://semver.org).

## [1.4.7] – 2026-12-24

Fixes from a survey of 300 often-visited sites (visit, scroll, click) on the tvOS 16.4 simulator.

### Added
- **Pictures the system cannot decode (WebP)**: a failed picture is loaded again by the app, first asking the server for a JPEG or PNG; what still comes as WebP is decoded with libwebp. Large ones go in as blobs, not as long `data:` addresses. Adverts the blocker stops stay stopped. Switch: Settings > Compatibility > Repair Pictures That Fail (WebP). Log: `image-fallback`.
- **Sites whose video stops the page**: after the first page death the in-page media of that one site is switched off, a notice says so, and the page opens again. Log: `media-off-site`, `media-process`.
- **Videos start only when clicked**: until the first click a page's videos and sounds are held back, since fetching one is what ends the media process on tvOS 16 (some pages still get one through). Switch: Settings > Video Playback > Start Videos Only When Clicked.
- **Exceptions per site** in one list (video off, simpler colors, ads allowed), with Block Ads on This Site and Reset This Site's Exceptions: Settings > Compatibility. What the app learned by itself is tried again after an update. Log: `site-ads`, `site-reset`.
- A site whose page process dies three times within five minutes is no longer opened again by itself; the choice is offered. Log: `stopped`.
- The diagnostic log opens with the last 50 key events (loads with their number, process changes, deaths, memory warnings), which survive the end of the app.
- Stand-ins for `Notification`, `requestIdleCallback` and `checkVisibility()`, so scripts that read them no longer stop.
- `example.com` that has no address or only a certificate for `www`, or that shows nothing for 4 s while its `www` answers, is tried once as `www.example.com`. Log: `www-retry`.

- **Pop-ups on the page**: Back closes the pop-up on top first (Escape, then its "do not show again" and close buttons, or hidden when it has none; never agree, buy, install or sign in, and a layer with a password, code or payment is never hidden) and only then leaves the page. Log: `page-popup`.
- App-install layers and Google's sign-in bubble are hidden. New windows that lead to a blocked advert host are not opened.
- Refuse Optional Cookies Automatically (off by default). After three message boxes a page's further boxes can be turned off.
- Switches for these: Settings > Compatibility.

### Fixed
- A page being left that reloads itself by script no longer takes the place of the address just asked for (x.com). Log: `left-page-load`.
- A site that refuses the desktop page (403, 405 or 429) is asked once for its phone page; eBay, Macy's, adidas, H&M, Expedia and others then open. Log: `phone-page-retry`.
- Loads are told apart by WebKit's own navigation object instead of by address, so the end of a cancelled load never counts for the newest one.
- Back passes over a page that sends the viewer straight on again, and after a click on a page that changes its address by script it no longer leaves the site. Log: `back | bounced=`.
- A load error was dropped without a message whenever another page was still on screen; the message and the retry over http now come.
- Sites whose style sheets abort the engine (`color-mix()` with `currentcolor`, tvOS 16.4 to 16.6; techradar.com, vercel.com) are opened again without that feature. Log: `color-mix-off`.
- After a page death or a hang the address asked for is opened, not the page shown before it.
- A page that died a few seconds after finishing was reloaded for ever; it now has to stay up 20 s to count as recovered.
- The cancelled load of the previous page no longer switches off the watchdog of the next one, and a page process that stays silent is replaced after 8 s instead of 30 s.
- Back still leads to the page before when a page death, a hang or a setting put a new web view in the place of the old one.
- Fit Page Width takes the zoom back a little when the right edge of a page ends up off the screen (up to 15 %).
- A video file whose server does not say what it is no longer ends the app (vimeo.com). Log: `file-check`.
- `auth-challenge` is logged only for passwords and failures (it was 65 % of the log).

## [1.4.6] – 2026-12-19

Site compatibility for pages other than Naver and YouTube (review bundle A–D, B6 left out).

### Added
- **Pop-up windows** (`window.open`, `target=_blank`): opened as a tab around a web view made from WebKit's own configuration, so `window.opener` stays linked (Google / Kakao / Apple sign-in and payment windows). `window.close()` closes the tab and returns to the opener. Log: `popup-open`, `popup-tab`, `popup-close`.
- **Page dialogs**: `alert`, `confirm`, `prompt` shown as boxes (before: alert never appeared, confirm was always "cancel"). Log: `js-alert`, `js-confirm answer=`, `js-prompt`.
- **Server sign-in** (HTTP Basic / Digest: routers, NAS, printers): user name and password box; cancelled after 3 failures. Log: `auth-challenge method= prevFail=`.
- **Mouse hover**: when the pointer rests 0.3 s, the page receives over / enter / move and, on leaving, out / leave — hover menus open and close. Log every 25th change: `mouse hover element changes on this page=`.

### Fixed
- Text typed with the keyboard or the input box is now seen by React-style fields and rich editors (value set through the element's setter, `insertText` for editable areas).
- Submit uses `requestSubmit()` → the form's submit button → `submit()` on both paths, so the page's own checks run.
- App links (`intent:`, `kakaotalk:`, `tel:` …) are cancelled quietly instead of showing a load error. Log: `scheme-block`.
- Files the TV cannot show on the main page (attachments, zip …) show one box; frames are left alone. Log: `response-cancel`.
- Cancelled loads (−999), 204 and WebKit 102 no longer show an error box (the check compared +999).
- The spinner no longer keeps turning when an older load fails.
- Drag targets that fill the page (a wrapper with "slider" or "map" in its class) no longer take every drag.
- Fit Page Width stops at 160 % for narrow columns (< 800 px), so sites keep the desktop layout.
- Thicker text no longer outlines icon fonts.
- Cookie auto-accept clicks a matching button only inside a cookie / consent / gdpr / privacy box.
- `HTTPS://` typed in capitals is treated as an address.

## [1.4.5] – 2026-12-03

### Fixed
- **YouTube click depended on the "full screen video" setting**: the click path returned at once when that setting was off, before looking at the YouTube page, so a click on the player did nothing. On a YouTube video page the click now starts the extraction regardless of the setting (the page cannot play its own video on this WebKit). The click line also records the setting: `page click youtube watch … fullscreenSetting=on|off`.
- Leaving a YouTube video page and coming back to the same video asks "Full Screen?" again (before: once per video for the whole run).
- Extraction checks (manifest, variant, first piece) wait at most 8 s each instead of 20 s, so one stalled answer no longer holds the extraction for about a minute across clients.
- Launch log line `Media settings`: full screen video, Fit Page Width, Page Zoom, Thicker Text.
- **Keyboard skip in the video players** (1.4.4 on the device: YouTube plays, but arrow keys did not skip well). AVPlayerViewController answers arrow keys with its scrubbing bar, which waits for a Select press; and each skip started from the current time while the previous seek was still running, so quick presses were lost. Keyboard keys are now handled by the player first (the Siri Remote keeps its own behaviour):
  - ← / → and J / L: 10 s back / forward · ↑ / ↓: 1 minute forward / back · holding repeats (after 0.4 s, every 0.25 s)
  - Space, Return, K: play / pause · 0–9: jump to 0 %–90 % · Esc: close
  - Presses add up on the seek still running; seeks land on a nearby keyframe (±0.5 s) for speed; a label shows the step and "time / length" for 1.2 s. Same keys in the VLC player.

## [1.4.4] – 2026-12-03

### Fixed
- **YouTube never started playing** (diag 1.4.2, 22:47–22:48): no `play-path`, `yt-extract` or `youtube direct` line at all. Both ways in stayed shut — the page's own `<video>` failed with err=4 over and over, so the "Video Playing" question (which waits for a running video) never came, and the one click on the page was not recognised as a click on the video (the failing element was 0 px wide at moments). Meanwhile the page had already been handed a playable HLS manifest (`manifest.googlevideo.com/.../hls_variant`).
  - On a YouTube video page (watch / shorts, live address, so the mobile site's in-page video changes count) the "Full Screen / on the page" question now comes 1.5 s after the page settles, once per video. Log: `Media youtube offer`.
  - A click anywhere in the player area (`#movie_player`, `.html5-video-player`, `ytm-player`, …) starts the extraction. Each click on a YouTube video page is logged: `Input page click youtube watch (x,y) video= activation= playerArea=`.
  - If the extraction fails, the HLS manifest the page itself received is played instead of an error box. Log: `Media yt-fallback`.

### Known
- The YouTube watch page still takes the web content process down on first open (1.4.1 and 1.4.2 logs); the browser reloads it as m.youtube.com/watch and the question above follows.

## [1.4.3] – 2026-12-02

### Fixed
- **Mouse scrolling stuttered and stalled on pages that scroll inside a box or frame** (Naver cafe keeps the post in a frame). When the page itself cannot move, each wheel step and drag move went to a page script that ran synchronously and waited on the main thread (up to 2 s per call). It now runs without waiting: steps arriving meanwhile add up and go together, and the answer steers the next step.
- **Zoom dropped back on pages that fill the width** (diag 1.4.2: `fit page width … at 140% -> 100% (page fills the width)`): such pages fell to the Page Zoom setting, which left Naver cafe and news list pages small. A page that fills the width now keeps the zoom in use (up to 140 %, never below the setting), and within one page the zoom never shrinks after a reflow.
- The session is saved 0.5 s after the last clickpad swipe instead of after every one.

- **Two pointers on screen** (arrow and hand overlapping, 1.4.2): the pointer view that lines the picture's tip up with the click point also reported the picture from `-image`, and UIImageView draws whatever that getter returns — so the outer view painted the picture at its corner while the inner view painted it shifted by the hotspot. Only the inner view draws now.
- **Second pointer with a window open**: while the mouse worked a question window or menu, the page pointer stayed visible behind it next to the window's own pointer, and the window's pointer could stay on the page after the window closed without a mouse event (remote Menu). The page pointer now steps aside while a window has the mouse, and the window's pointer goes when the window does (checked every 0.25 s).

### Added
- **Thicker Text** (Display, default on): a thin outline the colour of the text on every glyph, so 13-16 px regular PC fonts stay readable from 3 m. All sites and frames, no per-site rules; switching it applies to the open page at once.

## [1.4.2] – 2026-12-01

### Fixed
- **Page Zoom had no effect** (device check on 1.4.1: 150 % looked like 100 %; photos measure a 1920-wide layout). `setPageZoom:` works like CSS zoom on the Mac but does not change the layout on iOS-family WebKit. Pages are now zoomed with `_setViewScale:`, the call Safari on iPhone/iPad uses for its page zoom (the page lays out narrower and is drawn full width). After applying, the page's layout width is read back; if it did not change, `setPageZoom:` and then CSS zoom are tried. Log: `UI page zoom applied= via= layoutWidth= expected= ok|NO EFFECT`.
- **Mouse froze while a question window was open** (favourites list, "Exit App?"): every move and left click was dropped while any window was shown, and right click went to the page behind it. Now a pointer is drawn above the window, the item under it gets focus, left click runs it (alert action, button, table/collection row, text field → keyboard), right click = Cancel/close, wheel steps through the items. New file `BrowserMouseModalNavigator`. Log: `Input mouse modal / mouse focus / mouse modal click`.
- **Whole app stalled 14-34 s with the mouse** (diag 1.4.1, YouTube watch pages): each mouse report asked the page "is there a link under the pointer" and waited up to 2 s for the answer. The check no longer waits, runs at most 10 times a second and one at a time. Bluetooth now runs on its own queue and movement is merged, so a busy main thread gets one move instead of hundreds queued, and no burst of delayed clicks.
- **YouTube: AVPlayer refused the stream** with CoreMediaErrorDomain -12881 "custom url not redirect" after the visionOS manifest was obtained (first successful extraction). YouTube's video pieces redirect to another server, which AVPlayer does not allow for playlists served through our custom-scheme loader. googlevideo/youtube HLS now goes to AVPlayer directly (no loader, no cookies, client user agent), as SmartTube does.

- **Mouse still waited on the page**: the hover check no longer waited, but turning the pointer into page coordinates asked the page for `window.innerWidth` synchronously on every move. The width is now cached (set when a zoom is applied, corrected by each check, refreshed after each load) and the pointer path never waits.
- **Pointer hotspot**: clicks used the picture's top-left corner. Right for the arrow (tip at 1, 0) but the hand's fingertip sits at about (10, 3), so on links the visible fingertip was ~10 pt right of the click point. The pointer view now shifts each picture so its tip (worked out from the image's top opaque pixels) is exactly on the click point.
- **Edge auto-scroll with the mouse**: a pointer resting in the top/bottom 8 % kept the page scrolling to its end (made for the clickpad, which stops when the finger lifts; a mouse never lifts). Off for the mouse; it has the wheel and drag.
- **Zoom check could give up a working method**: a page that fixes its own width (`<meta name=viewport content="width=…">`) keeps that width at any zoom and looked like "no effect"; one such page switched the whole run to CSS zoom. Fixed-viewport pages are no longer counted, a method that worked once is kept, and a method is dropped only after two different pages miss.
- **Fit Page Width on the Naver blog**: the post frame can still be filling at the first look; with too few blocks it measures twice more, 1.5 s apart.
- **Dark mode**: frames were inverted back like pictures, so a document frame (the Naver blog post) stayed glaring white on a dark page. Only video-player frames (youtube / player / video / vod in the address) are inverted back now.
- **Reader on Naver**: reads inside the same-origin post frame (blog `#mainFrame`, cafe `#cafe_main`, any frame covering most of the window); takes the known bodies first (`#dic_area`, `#newsct_article`, `.se-main-container`, `#postViewArea`); text kept in divs and `<br>` with few `<p>` is walked in order and cut into paragraphs; lazy images are read from `data-lazy-src` / `data-src` / `data-original` with the laid-out or declared width.

- **"Exit App?" lost the session**: answering Exit called `exit()` directly, which skips `applicationWillTerminate:`, so open tabs and cookies since the last background were not saved. Both ways out (question and exit button) now go through one `quitApp:` that saves tabs and cookies first and logs it.
- **Search words with dots or symbols**: '.' was turned into a space ("3.14", "node.js" searched as two words) and '+', '&', '#', '=' were left unencoded ("C++" lost its pluses, "A&B" was cut at '&'). Each word is now percent-encoded on its own.
- **History duplicates**: only the newest entry was compared, so a revisited page appeared again and again. It now moves to the top.
- **Video question on the wrong page**: the checks after a click (0.8-25 s) kept running after a newer click or a page change. They now stop when either happens.
- **Ad blocker**: the main thread no longer runs its loop for up to 1 s at launch waiting for the stored rule list. The list is looked up without waiting and added to already-open pages when it arrives; a freshly compiled list now works in the same session (before: "from next launch"). All its state is written on the main queue.
- **Keyboard dead after it slept or was re-paired** while a field was being typed into: the app kept listening on the old keyboard object, whose handler never fires again, and the UIKit route swallowed every key because "the Game Controller route has it". It now follows GCKeyboard connect/disconnect: on disconnect the UIKit route takes over at once, on reconnect it listens on the new keyboard. Log: `Input keyboard connected / disconnected`.
- **Right Alt switches 한/영** (Windows-layout keyboards send their 한/영 key as Right Alt); Latin letters while in Korean stay on the left Alt/Option.
- Menu/Play-Pause with any window shown closes that window without assuming it is a question window, and does nothing while it is already closing; all typing and load timers are stopped when the main screen goes away.
- Ad blocker: the list of elements hidden as adverts is one constant shared by the compiled rule and the JavaScript fallback (the two copies had drifted).
- **Tab overview loaded every tab at once**: opening it created a web view for each tab not opened since launch and loaded all of them just for a thumbnail (up to four pages together; the app ends at ~2 GB). Only pages already loaded give a picture now; the others show title, address and icon and load when chosen.
- **Scroll position restore**: right after a page with a saved position finished loading, its picture and the saved session were taken while it was still at the top (the restore runs a moment later). They are now taken by the restore itself.
- **Video stream waits** (after an advert, after starting the page's video; up to 15 s) and the 40 s full-screen permission of a YouTube extraction now stop when a newer play request starts, the tab changes or the page changes, so an old wait can no longer open a player later. Log: `Media stream wait stopped`.
- **Cookies**: the full cookie list is reused for 3 s (playback asks for it more than once per click and each ask waits on the main thread); a slow (>0.5 s) or timed-out answer is logged.
- Page scripts: one fetch wrapper instead of two stacked; the 2.5 s stream scan and the 0.4 s advert check skip hidden pages; the stream-capture message handler logs whether it bound (protocol, conformance, receiver) and any exception.
- Tab overview: every press in a set is looked at (not an arbitrary one), and Menu during the closing animation does nothing. Scrolling inside frames carries on outward when one frame cannot be scrolled.

### Added
- **Fit Page Width** (Display section, default on): pages that keep their text in a narrow fixed column (Naver news ~1300 px, Naver blog ~700 px) are zoomed further so the column fills ~88 % of the TV, up to 200 %. The text blocks of the first screens are measured (same-origin frames included); pages that already fill the width keep the Page Zoom setting, which is the minimum. Log: `UI fit page width <host> column= of= -> %`.
- **Mouse section** in Settings: on/off, speed (0.1-2.0, default **0.4** = Moonlight's divisor 2.5; was 1.0), connection status.
- Mouse drag with the left button, decided by what is under the pointer at the press: on a slider, seek bar, map, canvas or carousel the page gets the drag (pointer + mouse events; an `<input type=range>` gets its value from the pointer, with input/change), anywhere else the page is pulled along (scroll). A drag starts after 12 pt measured from the press point, so a trembling hand still clicks. No click on release after a drag.
- Mouse wheel: 120 pt per notch eased out over ~150 ms instead of one jump; notches during a scroll add up.
- Mouse pointer acceleration: the set speed when the hand moves slowly, up to 3x when it sweeps.
- In the video players: left = play/pause, right = close, wheel = ±10 s per notch.

### Changed
- The relay connection is released when the app goes to the background and taken back when it returns. The relay serves one Apple TV app at a time and stops advertising while connected, so Moonlight could not find it while the browser held it.
- After a disconnect a connect request for the same relay stays pending (as X1Kit does) instead of a rescan 2 s later.

## [1.4.1] – 2026-11-25

### Fixed
- **YouTube: ask the way SmartTubeIOS does on tvOS** (milika/SmartTubeIOS, the AVPlayer port of SmartTube):
  - every player request now carries `html5Preference: HTML5_PREF_WANTS`; without it YouTube answers with SABR only, which is why `web` and `web_safari` had "no playable hls or muxed format" in the 1.3.9 log;
  - new first client `visionos` (VISIONOS 1.02), asked after one ordinary watch-page visit (consent cookie, Safari identity): HLS, H.264 up to 1080p, no PO token;
  - new `web_embedded` (WEB_EMBEDDED_PLAYER) with the embedding page (`thirdParty.embedUrl`) it needs;
  - the page's visitor data is sent inside the client context too.
- Order: visionos → web_safari → mweb → web_embedded → android_vr → ios → tv.

### Added
- **Page Zoom** (Settings, Display section; 100-200 %, default **150 %**): magnifies the whole page like Ctrl + on a PC, text, images and layout together, in every tab at once. A 1920-wide desktop page seen from 3 m on a 55-inch set reads at about half the size it has on a PC monitor; at 150 % the page lays out 1280 wide, at 200 % 960. "Scale Pages to Fit" replaces it while that switch is on. Logged as `UI page zoom`.
- **Bluetooth mouse** through the ESP32-C3 relay (sojubada/rd4tvos, `firmware/x1bridge`), which re-sends a BLE mouse as a Citrix X1 mouse (service `2B080000-BDB5-F6EB-24AE-9D6AB282AB63`). The browser is the central and connects on its own; nothing is paired in tvOS Settings.
  - movement drives the same pointer as the clickpad; the bar is reached by pointing at it, no snapping;
  - left click = click at the pointer (bar buttons included), right = Back / close, middle = page menu, wheel = scroll (page or the box under the pointer);
  - settings: `BrowserX1MouseEnabled` (default on; off means no Bluetooth use at all), `BrowserX1MouseSpeed` (default 1.0);
  - diagnostics category `Input`: Bluetooth state, scan, found (name, RSSI), connect/disconnect with error, report references, first raw reports, button edges, 30 s counters (reports, clicks, travel).
  - `NSBluetoothAlwaysUsageDescription` added (required before any CoreBluetooth use).

## [1.4.0] – 2026-11-25

### Diagnostics (DiagLog)
- Structured log after the DiagLog guideline: categories Lifecycle / Network / Storage / UI / Media, levels INFO / WARN / ERR, a trace id per playback attempt, errors with `domain= code= msg=`. Each line goes to the unified system log (os_log, subsystem = bundle id) and to `orbrisa-diag.log`.
- Recorded without per-bug code: every alert the viewer sees (title, message, buttons); the page's own video lines (video elements, events, requests, streams found); the Apple TV player's events and a closing summary (position, watched time, stalls, bitrate, live/VOD, host); what YouTube returned to each client (HLS / DASH / SABR / formats / ciphered); when no video is found, an inventory of the page (video elements and their state, frames, recent media requests, player elements).
- System chatter in stderr (AVKit "Attachment range", CATransformLayer, nib images) is counted, not copied.

### Fixed
- **YouTube:** client identities brought up to date (yt-dlp, July 2026). `web_safari` and `mweb` come first because they return HLS, which needs no PO token at present and is what the Apple TV player plays; then `android_vr`, `ios` 21.26.4, `tv` 7.20260707. The dead `tv_embedded` is gone. App clients no longer get browser cookies; a stream is fetched with the identity of the client that asked for it.
- **YouTube:** one press started three or four extractions at once (four identical error boxes). One at a time per video now.
- **Naver news VOD (JTBC etc.):** the stream list arrives as JSON when the player starts and never appears in a `<video>`. JSON answers from player/VOD addresses are scanned for `.m3u8` / `.mp4`.

## [1.3.9] – 2026-11-24

### Fixed
- **Ad blocking and site storage now use `Caches`.** tvOS lets an app write only to `Caches` and `tmp`; the 1.3.8 log showed `Application Support` refused as well (`siteData=default (no folder set)`, `adblock own store unavailable`, WebKit compile error 6). Both now live in `Caches/BrowserContentRules` and `Caches/BrowserWebsiteData`. The log gives the reason when a folder cannot be made.
- **YouTube extractor actually asks YouTube.** It read the page settings from `ytcfg.data_`, which was empty (`apiKey=no clientVersion=`), and then skipped every player request because there was no key, without a word in the log. It now reads them through `ytcfg.get(…)` or the page source, and sends the request without a key when none is found.
- The log now records each player request, its answer, and the final failure shown to the viewer (`yt-extract FAILED …`).

## [1.3.8] – 2026-11-23

### Fixed
- **YouTube: every way into the player uses the extractor.** In 1.3.7 only *Full Screen* did; *Choose Video* and selecting the video handed the page's own stream over (log: `-1002` in the Apple TV player, VLC "missing avcC" with no picture). On a YouTube video page, *Full Screen*, *Choose Video*, selecting the video and *Play Active Video* now all ask YouTube for the video itself. The log names the path taken (`play-path`).
- **VLC no longer sits on a black screen.** It reported "playing" while it decoded nothing, so the 20 s check never fired. The check now looks at whether a picture exists, then shows the error and logs `vlc no picture after 20s`.
- **Ad blocking actually runs.** WebKit could not save the compiled list in `Library/WebKit` ("Moving file failed" on every launch). The list now lives in the app's own `Application Support/BrowserContentRules`; the log says `adblock compiled` / `rule list loaded`. The first launch compiles, blocking starts from the next launch.
- **Site storage works.** LocalStorage, IndexedDB, MediaKeys and the other site folders could not be created in `Library/WebKit/WebsiteData` (`Code=513`). All tabs now share one website data store in `Application Support/BrowserWebsiteData`; the log shows `storage siteData=own(n)`. Cookies stay where they were, so sign-ins are kept. Site data saved before this version (if any) is not carried over.

## [1.3.7] – 2026-11-23

### Fixed
- **YouTube video stopped at 0:00 (page shows only the thumbnail and "Skip ad")**: *Full Screen* handed the page's own stream (HTTP 404 in the Apple TV player, the player shows `-1011`) to the player. On a YouTube watch page it now asks YouTube for the video itself through the extractor, which does not carry the advert. If the page's manifest is refused, the extractor tries the other player clients instead of giving up.

## [1.3.6] – 2026-11-22

### Fixed
- The VLC player no longer spins at 0:00 for ever: after 20 s without picture it shows the error and writes `vlc` lines (state, host) to the diagnostics log.

## [1.3.5] – 2026-11-19

### Fixed
- **YouTube page went blank and the web process died every few seconds** (log: deaths=1..12 on youtube.com / m.youtube.com, none on Naver). YouTube pages now run without in-page media (AVFoundation); its videos are played by the native extractor as before. Other sites keep Play Media Inside Pages.

### Changed
- The diagnostics log now records the YouTube extractor steps (`yt-extract`) and why the Apple TV player handed a stream to VLC (`native-fail`), query strings removed.

## [1.3.4] – 2026-11-18

### Fixed
- **Videos did not play** (YouTube "Your browser can't play this video", Naver News "재생할 수 없는 영상입니다"): tvOS 16 WebKit cannot play page videos itself. *Fullscreen video playback*, which hands a selected video to the native player, was off by default; it is now on, and YouTube's native extraction is enabled. Select the video with the cursor to play it.

### Changed
- The exit button quits at once, without asking.

## [1.3.3] – 2026-11-18

### Fixed
- **YouTube showed text without thumbnails or layout**: youtube.com now always loads the phone page (built-in entry in the phone-page host list).

## [1.3.2] – 2026-11-18

### Changed
- **Housekeeping at launch**: WebKit's network cache (Caches/WebKit/NetworkCache) is emptied once it passes 40 MB, other cache folders and tmp once they pass 20 MB. Only cache files are removed; logins, cookies, favorites and the log are kept.

## [1.3.1] – 2026-11-17

### Fixed
- **Videos on YouTube and Naver News did not appear**: *Play Media Inside Pages* was off unless switched on by hand. It is now on by default (a stored choice is kept); Settings > Video Playback still turns it off.

## [1.3.0] – 2026-11-17

Safety release, guided by Google's Modern Web Guidance (privacy, security and performance parts; no UI changes except the exit button).

### Added
- **Exit button** at the left end of the top bar (asks for confirmation, then saves cookies and quits)

### Changed
- Addresses typed without a scheme use **HTTPS first**, with a single http retry if the secure connection fails
- Cookie banners are **no longer accepted automatically** by default (opt-in in Settings)
- Diagnostic log keeps scheme, host and path only: **no query strings or fragments**
- Video playback requests send only the **origin** as Referer
- Reader extraction is bounded (1500 paragraphs, 300 ms) so a huge page cannot stall the page thread

## [1.1.0-beta.1] – 2026-11-05

**Beta 1** – try the new Reader and RSS feeds. Things may still change; please report anything odd.

### Added
- **Reader mode** – only the article, no ads or menus. Calm, large text you scroll with the touch surface
  - *Reader* button right inside the address bar as soon as a page has an article (found while the page is still loading)
  - Appearance panel (Play/Pause): font size in five steps, background *Light*, *Sepia*, *Grey* or *Dark*, font *Serif* or *System*
  - *Always Open in Reader* per website – articles of that site open straight in the Reader
  - Images of the article are shown in the text
- **RSS feeds**
  - RSS button next to the address bar: orange when the page has a feed (subscribe in one click), grey otherwise (opens your feeds)
  - Feeds overview below the top bar, like the tab overview – the address bar reads *Feeds* and the number of new articles
  - Sidebar with all subscribed feeds and unread counts, *All* / *Unread* filter, article cards with picture
  - *Add Feed* finds the feed of the page you are on; Play/Pause on a feed unsubscribes
  - RSS and Atom supported
- New *Reader & Feeds* section in Settings and *Open in Reader* in the quick menu
- What's New shows the beta features; the version in Settings reads "1.1.0 Beta 1"
- `make-ipa.sh` puts the beta label into the file name (`Orbrisa-1.1.0-Beta-1-unsigned.ipa`)

## [1.0.0] – 2026-11-03

First release as **Orbrisa** (formerly tvOSBrowser).

### Added
- New name, app icon (layered for parallax) and Top Shelf image
- Video popup when a video starts: *Fullscreen*, *Choose video…*, *Stay on page*
- Fullscreen plays the page's real stream in the native Apple TV player (from the player's configuration, the video element or captured network requests)
- Stream capture for HLS, MP4 and DASH, with advert filter and stream picker
- Pre-roll advert detection and skipping on the page and in the player
- VLC player (VLCKit) as fallback for formats AVPlayer can't play
- Top Shelf extension with open tabs and favorites (in development, may not show up yet)
- Address bar and text fields open the keyboard directly
- Top bar hides while scrolling down, returns when scrolling up
- Usage guide with Siri Remote illustrations
- `scripts/make-ipa.sh` builds an unsigned IPA with one command
- Credits for Steven Troughton-Smith, Jip van Akker and Claude (Anthropic) in the README
- Ko-fi link to support Orbrisa (Sponsor button, README)
- Screenshots in the README
- English and German: the app follows the Apple TV language (German for German, English for everything else)
- Version number and studio logo in the menu
- Tab strip under the address bar with site logos, a large preview of the focused tab and optional site colours
- Settings redesigned like the tvOS Settings app: centred panel, section titles, Apple-style switches; the address bar reads "Einstellungen" while it is open
- Liquid Glass switch and intensity slider for the whole app
- Appearance for websites: Automatic (follows the Apple TV), Light or Dark
- Font size slider (50–200 %) instead of separate increase / decrease / reset entries
- *What's New* screen after each update, also under Settings → Help

### Changed
- Siri Remote input in the Apple TV player is handled by the system player (fixes play after scrubbing)
- Tab icon with two squares and the tab count

### Removed
- Developer leftovers: WKWebView proof of concept, two disabled fullscreen experiments, Top Shelf test tile
- Diagnostics menu in release builds (still available in Debug builds)
- Console logging in release builds
- YouTube quality selector (YouTube rejects the required client)
