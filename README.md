# MacCopy

**Copy photos and files from any Android phone to your Mac — straight over USB.**

macOS doesn't speak MTP, the USB protocol Android uses for files, and Google's Android File Transfer was abandoned years ago. **MacCopy** is a small (~4 MB), native macOS app that speaks your phone's protocol directly: no app to install on the phone, no account, and no cloud intermediary.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="Docs/Steps-dark.svg">
  <img src="Docs/Steps-light.svg" alt="Three cards on warm paper over a titanium backdrop: 1, Plug in USB — any charging cable works; 2, Tap File Transfer — in phone notifications; 3, Drag to Finder — photos keep their dates.">
</picture>

## Why MacCopy

- **Effortless to use** — Plug in your phone, pick **Photos**, **Screenshots**, **Downloads**, or **All Folders** from the native macOS sidebar, and drag items straight into Finder or click Save.
- **Smooth native rendering** — Built with **SwiftUI** and **CoreGraphics** (`NavigationSplitView`, thumbnail **Icon Grid**, sortable **Detail Table**, and a **Transfers** toolbar popover) with zero Electron or web-view overhead.
- **Fast & memory-efficient** — Streams files directly over **IOKit USB / MTP** to disk with a lean RAM footprint, resumable queue, and automatic recovery if the cable is unplugged mid-copy.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="Docs/Overview-dark.svg">
  <img src="Docs/Overview-light.svg" alt="A Mac and an Android phone joined by USB with Browse & Copy and Drop to Upload arrows, above three pillar cards: Easy to Use, Smooth Graphics, and Fast & Lean.">
</picture>

## Get it

**[Download MacCopy from the latest release →](https://github.com/dparksports/mac-copy/releases/latest)**

Grab `MacCopy-…-macos-arm64.zip` (or `maccopy-cli-…-macos-arm64.zip` for the terminal tool), unzip it, and drag **MacCopy.app** into **Applications**. Builds are **Apple silicon (`arm64`)** for **macOS 14 or later**.

Because MacCopy is open source and not signed with a paid Apple Developer certificate, macOS asks for one confirmation the first time you open it:

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="Docs/FirstLaunch-dark.svg">
  <img src="Docs/FirstLaunch-light.svg" alt="Four cards: 1, Download Zip from GitHub Releases; 2, Move to Apps; 3, Right-Click and choose Open instead of double-clicking; 4, Click Open once and macOS remembers.">
</picture>

1. **Right-click `MacCopy.app` in Applications and choose "Open"** (don't double-click).
2. **Click "Open" in the dialog.** From the second launch on, it opens like any other app.

Or remove the quarantine attribute from Terminal:

    xattr -d com.apple.quarantine /Applications/MacCopy.app

## What you can do

- **Places & All Folders** — Jump straight to **Photos**, **Screenshots**, **Downloads**, **Documents**, **Music**, or **Movies** from the sidebar (and repoint any place to a custom folder), or browse the full device tree in **All Folders**.
- **Icon Grid & Detail Table** — View media in a thumbnail grid or switch to a sortable multi-column table (**Name**, **Kind**, **Size**, **Modified**) with live toolbar filtering (`⌘1` / `⌘2`).
- **Drag straight into Finder** — Drag selected photos onto any Finder folder or the desktop; copies run through the resumable **Transfers** popover queue.
- **Drop files onto the window** — Drop files from your Mac into the browser to upload them to the phone.
- **Import new photos in one pass (`⌘I`)** — Copies only the photos and videos your Mac hasn't seen before.
- **Screenshots from the Mac** — Take a picture of the phone's screen as it is, or a **Scrolling Screenshot** of a whole conversation: you get the chat on the screen and press **Start**, then MacCopy reads from the screen itself where its scrolling part sits — bars at the edges left out, panes split at their seams, so a chat in a half-screen window over a video is found as confidently as a full-screen one — and swipes back toward the first message, low inside the part that scrolls, watching for the end and joining the screens into one tall image. If nothing ever moves, it says so instead of handing over one screen as though that were everything. Or scroll the chat yourself and let MacCopy follow: in the **guided** mode it sends nothing but `screencap` — no swiping at all — joining what you scroll past and finishing when you stop. Nothing is tapped on the phone either way. It needs **USB debugging** switched on once (Developer options) and the phone's one-time **Allow** for your Mac. A phone that keeps asking to be allowed even with **Always allow** ticked is read through the stock **adb** command instead — MacCopy switches to it by itself, and it can be chosen in **Settings → Screenshots** or with `--adb` on the command line. MacCopy **carries its own adb** (Google's platform-tools, Apache 2.0), so the fallback works with nothing installed — Settings shows its version and release date, MacCopy checks quietly for a newer one, and one click downloads and starts using it. The diagnostics log shows the key fingerprint the phone's box displays, so a repeating prompt can be told apart at a glance: a Mac that keeps presenting new keys, or a phone that keeps forgetting one it was allowed to remember.
- **Open at login & collision policies** — Configure download/upload naming rules, Apple photo-importer handling, and login-item startup in **Settings**.

## If it doesn't connect

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="Docs/Help-dark.svg">
  <img src="Docs/Help-light.svg" alt="Four troubleshooting cards: Shares Nothing — unlock phone and tap Allow; Transfer Off — switch USB to File Transfer; Another App — quit Photos or Image Capture; No Response — skip hubs and try a direct port.">
</picture>

When a phone won't connect, MacCopy diagnoses the blocker in plain language and offers one-click actions—including asking Apple's photo importer to stand down when it grabs the phone at plug-in, or quitting a competing app. You can also export a redacted diagnostics report (serial numbers, home paths, and disk names removed).

## Architecture

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="Docs/Layers-dark.svg">
  <img src="Docs/Layers-light.svg" alt="Modular architecture: MacCopy.app and maccopy CLI at the top, over SupportKit; then TransferKit over MTPKit beside StitchKit over ADBKit; all over CUSBTransport.">
</picture>

- **CUSBTransport** — Direct C / IOKit USB transport for low-overhead, low-memory I/O.
- **MTPKit** — Streaming MTP engine, change events, per-model quirks, and a simulated Android phone for offline tests.
- **ADBKit** — Android's debug protocol over the same cable: the one-time handshake with a key of its own, `screencap`, and the one fixed `input swipe` a scrolling screenshot uses, plus a simulated debug service for tests and `demo`.
- **TransferKit** — Session connector, resumable queue, staged downloads, and collision policies.
- **StitchKit** — Joins the screens of a scrolling capture by their content, leaving out what stays put (toolbars, a pinned date, floating buttons), in constant memory however long the conversation is.
- **SupportKit** — Connection diagnostics, redacted report export, signed quirks table, and photo index.
- **MacCopy.app & `maccopy`** — Native SwiftUI app and CLI built on those same layers.

## The command-line tool

    swift build -c release --product maccopy

    .build/release/maccopy scan                      # inspect USB bus & connection advice
    .build/release/maccopy list                      # list phone root
    .build/release/maccopy list DCIM/Camera          # list camera photos
    .build/release/maccopy list --storage "SD card"  # list SD card root
    .build/release/maccopy pull DCIM/Camera --to ~/Pictures
    .build/release/maccopy push holiday.mp4 DCIM/Camera
    .build/release/maccopy screenshot               # the screen as it is, into ./Screenshot <time>.png
    .build/release/maccopy capture-scroll --to chat.png   # a whole conversation, by swiping back to its start
    .build/release/maccopy capture-scroll --watch      # you scroll the chat, MacCopy only watches
    .build/release/maccopy capture-scroll --now        # start at once, without the chat-ready pause
    .build/release/maccopy screenshot --adb        # read the screen through the adb command instead
    .build/release/maccopy diagnostics               # write redacted diagnostics report
    .build/release/maccopy demo list                 # run against simulated phone
    .build/release/maccopy demo capture-scroll       # screenshots against a simulated phone too

## Build it yourself

Requires macOS 14+ and a **Swift 6** toolchain (`swift-tools-version: 6.0`):

    git clone https://github.com/dparksports/mac-copy.git
    cd mac-copy
    Scripts/ci.sh        # build and test, debug and release
    swift test           # run test suites against the simulated phone
    Scripts/make-app.sh  # assemble MacCopy.app in the repo root

## Status & Safety

- **Hardware verification**: File transfer is verified end-to-end on a Samsung SM-A426U1 over USB. Screenshots and scrolling captures are exercised against the simulated debug service (`SimulatedAdbd`), the adb-command backend against a scripted runner, and the carried-adb download against fixture zips. The way a scrolling capture swipes was measured against a real Samsung S24-class phone in a half-screen chat window — a drag kept low inside the pane that scrolls, clear of the navigation bar, is what such a screen answers — but a full capture has **not yet** been run end-to-end on hardware, nor the first genuinely-downloaded-from-GitHub bundle opened — expect a first run to show what the simulation can't (vendor permission prompts, overscroll effects, fling speed). Other Android models are exercised against the simulated MTP phone (`SimulatedPhone`), so keep a backup until you've checked your first copies.
- **USB safety**: For files, only devices advertising a USB Still Image (PTP/MTP) interface are ever opened; keyboards, security keys, and other HID devices are never touched. For screenshots, the debug (ADB) interface of a phone with USB debugging switched on is opened as well, and exactly two commands ever go to it: `screencap` to read the screen, and `input swipe` — kept inside the part of the screen the first frame shows as scrolling, and sent only after you press Start — when you ask for a scrolling screenshot. In the guided mode (`--watch`, or "you scroll" in the app) not even the swipe is sent — the only command that ever reaches the phone is `screencap`. The adb-command backend asks the same two things of the same interface, through Google's own tool — the copy carried in the bundle or downloaded from Google's SDK repository (Apache 2.0, `NOTICE.txt` included), never anything else. Nothing is ever put on the phone this way, and the swiping stops the moment you say so or anything else comes up on the screen.
- **Layout**: `Sources/` (`CUSBTransport`, `MTPKit`, `ADBKit`, `TransferKit`, `StitchKit`, `SupportKit`, `maccopy-cli`, `MacCopyApp`), `Tests/`, `Scripts/` (`ci.sh`, `make-app.sh`, `make-icon.swift`), `Docs/` (`generate.py` + light/dark SVGs), `Resources/` (`MacCopy.icns`).

---

Copyright © 2026 Dan Park.
Released under the [Apache License 2.0](LICENSE).
Made with ❤️ in California.
