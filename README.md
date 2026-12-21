# MacCopy

**The Mac doesn't support copying photos from your Android phone.** Plug in a Samsung Galaxy,
a Google Pixel, or any other Android phone, and Finder shows nothing at all: macOS doesn't
speak MTP, the language Android uses for files over USB. Google's answer, Android File
Transfer, stopped being updated years ago. The alternative is your phone maker's own desktop
app — closed, heavy, and built around their account, not around your photos.

**MacCopy is the missing piece.** A small, free Mac app that speaks your phone's language
directly. Nothing is installed on the phone, no account is needed, and your photos, videos,
downloads, PDFs and everything else go from the cable to your disk — and nowhere else. It's
open source, if you're ever curious about how it works.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="Docs/Steps-dark.svg">
  <img src="Docs/Steps-light.svg" alt="Three cards: 1, plug the phone in — any USB cable that charges it will do; 2, choose File transfer — unlock the phone, pull down its notifications, tap File transfer; 3, copy with MacCopy — select, drag into Finder, or click Save. Photos come across intact.">
</picture>

## Get it

**[Download MacCopy from the latest release →](https://github.com/dparksports/mac-copy/releases/latest)**
(free, about 2 MB) and grab `MacCopy-…-macos-arm64.zip` — the releases also include the
`maccopy` command-line tool as its own zip. Unzip it and drag **MacCopy.app** into
Applications. The builds are **Apple silicon only** (arm64); Intel Macs are not supported.

<!-- When a release ships, point this link at the new zip, and read the "Not verified" list below before publishing. All releases: https://github.com/dparksports/mac-copy/releases -->

Because the app isn't signed with a paid Apple Developer certificate, macOS asks for one
extra confirmation the first time you open it — the price of a program you can inspect, and
you do it once:

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="Docs/FirstLaunch-dark.svg">
  <img src="Docs/FirstLaunch-light.svg" alt="Four cards: 1, download the zip from MacCopy's page on GitHub; 2, unzip it and drag MacCopy.app onto Applications; 3, right-click MacCopy.app and choose Open — not a double-click; 4, click Open in the dialog — macOS checks the app, remembers your choice, and doesn't ask again.">
</picture>

1. **Right-click MacCopy.app in Applications and choose "Open"** — don't double-click.
2. **Click "Open" in the dialog.** macOS checks the app, remembers your choice, and from the
   second launch on it behaves like any app.

If macOS still refuses — or you prefer the terminal — this one line does the same thing:

    xattr -d com.apple.quarantine /Applications/MacCopy.app

## What you can do

- **Photos and Downloads up front** — simple mode shows the folders people actually want,
  named for what's inside: Photos, Screenshots, Downloads, Documents, Music, Movies — only
  the ones your phone has. Any place can be pointed at a different folder if yours lives
  somewhere else.
- **Every folder, when you want it** — advanced mode browses the whole phone from its root,
  with sizes and dates, right in the app's window.
- **Copy to a folder you choose** — select what you want (or take a whole folder), pick the
  destination, and watch the queue work. Right-click a selection for "Save to Folder…".
- **Drag straight into Finder** — select photos and drag them onto a Finder folder or the
  desktop: the drag shows a little stack of the actual pictures, Finder only asks where they
  go, and the copies run through the queue. Folders can't be dragged out yet.
- **Send files to the phone** — drop files onto the window, into the folder you're viewing.
- **A queue that forgives** — progress for the whole batch and for each file, pause and
  resume, and if the phone is unplugged mid-copy, it waits and carries on when the phone is
  back.
- **Import new photos in one pass** — everything the Mac hasn't seen before, and nothing else.
- **Help in plain language** when the phone won't connect, and a diagnostics report with your
  serial numbers and folders redacted, if you ever need to ask for help.
- **Open at login, if you want it** — a switch in Settings registers the app as a login item
  (and can undo itself if macOS refuses).

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="Docs/Overview-dark.svg">
  <img src="Docs/Overview-light.svg" alt="A Mac and an Android phone joined by a USB cable: browsing and downloading one way, dropping files in to upload the other. Around them, four cards: a queue that waits for the phone, new-photos import, plain-language help when the phone won't connect, and a diagnostics report to send in.">
</picture>

## Status: what's verified, and what isn't

Working, and verified on one real phone: a Samsung SM-A426U1. Over a cable, against that
phone: a session opens, both of its storages are listed, `DCIM/Camera` browses, a 3.5 MB photo
comes across intact with its date preserved, a small file pushed to the phone reads back
byte-for-byte the same and is removed again, and unplugging it is noticed while it happens.

Everything else is tested against a simulated Android phone, not against hardware. **Other
phone models are unverified.** Not in this release yet:

- **A Finder volume.** The phone is browsed inside the app, not in Finder. Mounting it there
  takes an FSKit file-system extension whose entitlements need a Developer ID and Apple's
  approval to sign.
- **Dragging whole folders out** — folders copy with the save commands; only files drag out.
- **Adding imported photos to the Photos library** is written and compiles, but has never
  been run.
- **The app's windows** have been built and launched, but have not yet had a hands-on review.

Releases are marked pre-release until more than one phone has been tried — so for now, keep a
copy of anything important until you've checked what came across.

## Build it yourself (optional)

You never have to build anything to use MacCopy — the downloads above are enough. But it's
open source under the [Apache License 2.0](LICENSE), so if you'd like to see how it works or
build your own copy, it's plain Swift: macOS 14 or later, a **Swift 6 toolchain** (the package
is declared `swift-tools-version: 6.0`, so Xcode 16 or the matching open-source toolchain), no
paid account.

    git clone https://github.com/dparksports/mac-copy.git
    cd mac-copy
    Scripts/ci.sh                    # build and test, debug and release
    swift test                       # the tests on their own
    Scripts/make-app.sh              # MacCopy.app, in the repository's root folder

The tests need no phone: they drive a simulated Android phone that behaves the way Android's
own MTP implementation does, down to packet boundaries. The app icon and the diagrams in this
file are drawn by scripts in `Scripts/` and `Docs/`, so even those are inspectable.

## How it fits together

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="Docs/Layers-dark.svg">
  <img src="Docs/Layers-light.svg" alt="A stack of layers, each talking only to the one below: the Android phone speaking MTP over USB; CUSBTransport, USB through IOKit in C; MTPKit, the engine, with a simulated phone for the tests; TransferKit, the connector and the resumable queue; SupportKit, help, diagnostics and the quirks table; and at the top MacCopy.app and the maccopy command-line tool.">
</picture>

- **MTPKit** — browsing, download, upload, folders, rename, move, delete, and the change
  events a phone sends while it's connected. A hook for per-model quirks (`DeviceQuirks`),
  and the simulated phone the tests use.
- **TransferKit** — keeps a session open to whichever phone is attached and runs the queue:
  staged downloads, collision policies, and transfers that wait out an unplugged phone.
- **SupportKit** — the help shown when connecting doesn't work, a diagnostics report with
  personal details redacted, a per-model quirks table that only accepts signed updates, and
  the photo index behind "New photos".
- **MacCopy.app and maccopy** — the app and the command-line tool, on those same layers.

## If it doesn't connect

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="Docs/Help-dark.svg">
  <img src="Docs/Help-light.svg" alt="Four cards: the phone shares nothing — unlock it and allow access; file transfer is switched off — choose File transfer in the phone's notifications; another app has it — the app names which one, quit it and replug; the phone isn't answering — skip hubs, try another cable or port.">
</picture>

One thing the advice helps with directly: Apple's own photo-import service can claim a phone
the moment it's plugged in, before MacCopy can reach it. When that happens, the app offers to
keep the importer from claiming phones automatically — and, if you ask it to, to keep the
importer from running at all. Both are undone from Settings.

`maccopy scan` gives the same advice from a terminal, and `maccopy diagnostics` writes a report
to send in. The report leaves out serial numbers, home and temporary folders, and the names
of mounted disks; file names stay in, because a problem is usually about them, so read it
before sending it to anyone.

## The command-line tool

    swift build -c release --product maccopy

    .build/release/maccopy scan                      What's on the USB bus, and what to do about it
    .build/release/maccopy list                      The top level of the phone
    .build/release/maccopy list DCIM/Camera          The camera's photos
    .build/release/maccopy list --storage "SD card"  The top level of the SD card
    .build/release/maccopy pull DCIM/Camera --to ~/Pictures
    .build/release/maccopy push holiday.mp4 DCIM/Camera
    .build/release/maccopy diagnostics               A report to send when something isn't working
    .build/release/maccopy demo list                 The same, against a simulated phone

`push` and `rm` are the only commands that write to the phone. The phone has to be unlocked
with file transfer switched on, and the first time Android asks whether to allow it.

## Layout

    Sources/CUSBTransport   USB access through IOKit, in C
    Sources/MTPKit          USB device discovery, the MTP engine, the phone session, the simulator
    Sources/TransferKit     Phone connector, transfer queue, saved queue
    Sources/SupportKit      Connection help, diagnostics report, signed quirks table, photo index
    Sources/maccopy-cli     The command-line tool
    Sources/MacCopyApp      The app
    Tests/                  Swift Testing suites for each of the above
    Scripts/                ci.sh, make-app.sh, make-icon.swift
    Docs/                   The diagrams above, light and dark
    Resources/              The app icon

## A note on safety

Only a device that offers a USB Still Image (PTP/MTP) interface is ever opened. Everything else
on the bus, such as keyboards and security keys, is only read from the I/O Registry, and some
of those share vendor IDs with phones, so a device that only offers a keyboard-style interface
is never treated as a phone.

---

Copyright © 2026 Dan Park.
Released under the [Apache License 2.0](LICENSE).
Made with ❤️ in California.
