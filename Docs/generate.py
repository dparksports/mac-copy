#!/usr/bin/env python3
"""Generates MacCopy's Docs/*.svg infographics in the Titanium Editorial theme."""

from pathlib import Path

DOCS_DIR = Path(__file__).resolve().parent

FONT_DISPLAY = "-apple-system, 'SF Pro Display', 'Helvetica Neue', Helvetica, Arial, sans-serif"
FONT_TEXT = "-apple-system, 'SF Pro Text', 'Helvetica Neue', Helvetica, Arial, sans-serif"


def defs_block(dark: bool) -> str:
    bg1, bg2, bg3 = ("#565B65", "#31353D", "#1A1D22") if dark else ("#666B75", "#3E424A", "#22252B")
    return f"""  <defs>
    <linearGradient id="titanium" x1="0%" y1="0%" x2="100%" y2="100%">
      <stop offset="0%" stop-color="{bg1}"/>
      <stop offset="52%" stop-color="{bg2}"/>
      <stop offset="100%" stop-color="{bg3}"/>
    </linearGradient>
    <linearGradient id="paper" x1="0%" y1="0%" x2="0%" y2="100%">
      <stop offset="0%" stop-color="#FCFBF7"/>
      <stop offset="100%" stop-color="#F2EFE7"/>
    </linearGradient>
    <linearGradient id="ribbon" x1="0%" y1="0%" x2="0%" y2="100%">
      <stop offset="0%" stop-color="#FF6750"/>
      <stop offset="100%" stop-color="#E3432D"/>
    </linearGradient>
    <filter id="cardShadow" x="-10%" y="-10%" width="120%" height="130%">
      <feDropShadow dx="0" dy="8" stdDeviation="10" flood-color="#0B0D12" flood-opacity="0.30"/>
    </filter>
    <filter id="ribbonShadow" x="-20%" y="-20%" width="140%" height="140%">
      <feDropShadow dx="0" dy="3" stdDeviation="3" flood-color="#0B0D12" flood-opacity="0.22"/>
    </filter>
  </defs>"""


def style_block() -> str:
    return f"""  <style>
    .h1 {{ font: 700 34px {FONT_DISPLAY}; fill: #FAF8F3; letter-spacing: -0.5px; }}
    .h2 {{ font: 400 18px {FONT_TEXT}; fill: #D4D7DF; }}
    .name {{ font: 700 22px {FONT_DISPLAY}; fill: #25282E; }}
    .sub {{ font: 500 17px {FONT_TEXT}; fill: #69665F; }}
    .pill {{ font: 700 15px {FONT_TEXT}; fill: #FAF8F3; }}
    .num {{ font: 700 18px {FONT_DISPLAY}; fill: #FFFFFF; }}
    .card {{ fill: url(#paper); filter: url(#cardShadow); }}
    .ink {{ stroke: #2B2E34; stroke-width: 4; stroke-linecap: round; stroke-linejoin: round; fill: none; }}
    .inkfill {{ fill: #2B2E34; }}
    .coral {{ stroke: #F04E37; stroke-width: 4; stroke-linecap: round; stroke-linejoin: round; fill: none; }}
    .coralfill {{ fill: #F04E37; }}
    .stone {{ fill: #E6E1D6; }}
    .rule {{ stroke: #DED9CC; stroke-width: 2; stroke-linecap: round; }}
  </style>"""


def svg_wrap(width: int, height: int, dark: bool, body: str) -> str:
    return f"""<svg xmlns="http://www.w3.org/2000/svg" width="{width}" height="{height}" viewBox="0 0 {width} {height}">
{defs_block(dark)}
{style_block()}
  <rect x="0" y="0" width="{width}" height="{height}" rx="28" fill="url(#titanium)"/>
  <rect x="1" y="1" width="{width - 2}" height="{height - 2}" rx="27" fill="none" stroke="#FFFFFF" stroke-opacity="0.14" stroke-width="2"/>
{body}
</svg>
"""


def bookmark_ribbon(x: int, y: int, label: str = "") -> str:
    # Classic notched bookmark ribbon from the Titanium Editorial icon
    w, h = 40, 52
    path = f"M{x},{y} h{w} v{h} l-{w // 2},-13 l-{w // 2},13 z"
    text = f'  <text class="num" x="{x + w // 2}" y="{y + 28}" text-anchor="middle">{label}</text>' if label else ""
    return f"""  <path d="{path}" fill="url(#ribbon)" filter="url(#ribbonShadow)"/>
{text}"""


def render_steps(dark: bool) -> str:
    body = f"""  <text class="h1" x="44" y="64">Copy from Android in 3 steps</text>
  <text class="h2" x="44" y="96">No phone app. No account. Just plug in and drag.</text>

  <!-- Step 1 -->
  <rect class="card" x="44" y="128" width="276" height="236" rx="20"/>
{bookmark_ribbon(262, 128, "1")}
  <circle class="stone" cx="182" cy="204" r="38"/>
  <rect class="ink" x="152" y="184" width="18" height="36" rx="4"/>
  <path class="coral" d="M170 202 c12 0, 14 14, 24 14"/>
  <rect class="ink" x="194" y="206" width="24" height="18" rx="4"/>
  <text class="name" x="182" y="286" text-anchor="middle">Plug in USB</text>
  <text class="sub" x="182" y="318" text-anchor="middle">Any charging cable works</text>

  <!-- Step 2 -->
  <rect class="card" x="342" y="128" width="276" height="236" rx="20"/>
{bookmark_ribbon(560, 128, "2")}
  <circle class="stone" cx="480" cy="204" r="38"/>
  <rect class="ink" x="466" y="178" width="28" height="48" rx="5"/>
  <rect class="coralfill" x="456" y="194" width="48" height="18" rx="5"/>
  <path d="M475 203 h10 m-3 -4 l4 4 -4 4" stroke="#FFFFFF" stroke-width="2.5" stroke-linecap="round" stroke-linejoin="round" fill="none"/>
  <text class="name" x="480" y="286" text-anchor="middle">Tap File Transfer</text>
  <text class="sub" x="480" y="318" text-anchor="middle">In phone notifications</text>

  <!-- Step 3 -->
  <rect class="card" x="640" y="128" width="276" height="236" rx="20"/>
{bookmark_ribbon(858, 128, "3")}
  <circle class="stone" cx="778" cy="204" r="38"/>
  <rect class="ink" x="752" y="186" width="32" height="26" rx="4"/>
  <path class="coral" d="M786 200 h18 m-6 -7 l7 7 -7 7"/>
  <rect class="ink" x="768" y="198" width="32" height="24" rx="4" fill="#FAF8F3"/>
  <text class="name" x="778" y="286" text-anchor="middle">Drag to Finder</text>
  <text class="sub" x="778" y="318" text-anchor="middle">Photos keep their dates</text>"""
    return svg_wrap(960, 404, dark, body)


def render_first_launch(dark: bool) -> str:
    cards = [
        ("1", 44, 128, "Download Zip", "From GitHub Releases",
         '<path class="coral" d="M98 180 v20 m-8 -8 l8 8 8 -8"/><path class="ink" d="M82 208 h32"/>'),
        ("2", 492, 128, "Move to Apps", "Unzip &amp; drag MacCopy.app",
         '<rect class="ink" x="80" y="182" width="36" height="28" rx="6"/><path class="coral" d="M90 196 h16 m-5 -5 l5 5 -5 5"/>'),
        ("3", 44, 286, "Right-Click → Open", "Don\'t double-click",
         '<rect class="ink" x="82" y="338" width="32" height="32" rx="6"/><circle class="coralfill" cx="102" cy="354" r="6"/>'),
        ("4", 492, 286, "Click Open", "Asked only once",
         '<circle class="coral" cx="98" cy="354" r="16"/><path class="coral" d="M91 354 l5 5 10 -10"/>'),
    ]
    items = []
    for num, x, y, title, sub, icon in cards:
        cy = y + 66
        items.append(f"""  <rect class="card" x="{x}" y="{y}" width="424" height="134" rx="20"/>
{bookmark_ribbon(x + 368, y, num)}
  <circle class="stone" cx="{x + 54}" cy="{cy}" r="32"/>
  {icon.replace('98', str(x + 54)).replace('80', str(x + 36)).replace('82', str(x + 38)).replace('90', str(x + 46)).replace('102', str(x + 58)).replace('91', str(x + 47))}
  <text class="name" x="{x + 104}" y="{y + 58}">{title}</text>
  <text class="sub" x="{x + 104}" y="{y + 90}">{sub}</text>""")

    body = f"""  <text class="h1" x="44" y="64">Open MacCopy once</text>
  <text class="h2" x="44" y="96">Unsigned open-source app · macOS remembers your choice.</text>
{chr(10).join(items)}"""
    return svg_wrap(960, 460, dark, body)


def render_overview(dark: bool) -> str:
    body = f"""  <text class="h1" x="44" y="64">Fast, native Android transfer</text>
  <text class="h2" x="44" y="96">Direct USB streaming · Smooth CoreGraphics previews · ~4 MB app</text>

  <!-- Mac Card -->
  <rect class="card" x="44" y="128" width="286" height="206" rx="20"/>
  <rect class="inkfill" x="134" y="156" width="106" height="72" rx="8"/>
  <rect x="144" y="166" width="86" height="52" rx="4" fill="#FAF8F3"/>
  <rect class="inkfill" x="118" y="232" width="138" height="10" rx="5"/>
  <text class="name" x="187" y="280" text-anchor="middle">Mac</text>
  <text class="sub" x="187" y="310" text-anchor="middle">macOS 14+ · App &amp; CLI</text>

  <!-- Phone Card -->
  <rect class="card" x="630" y="128" width="286" height="206" rx="20"/>
  <rect class="inkfill" x="750" y="154" width="46" height="88" rx="9"/>
  <rect x="756" y="164" width="34" height="68" rx="4" fill="#FAF8F3"/>
  <text class="name" x="773" y="280" text-anchor="middle">Android Phone</text>
  <text class="sub" x="773" y="310" text-anchor="middle">Unlocked · File Transfer</text>

  <!-- Flow Arrows -->
  <path d="M352 231 H608" stroke="#9EA4B0" stroke-width="4" stroke-linecap="round"/>
  <path d="M554 188 H386" stroke="#FF6750" stroke-width="5" stroke-linecap="round"/>
  <polygon fill="#FF6750" points="386,178 386,198 364,188"/>
  <text class="pill" x="480" y="172" text-anchor="middle">Browse &amp; Copy</text>

  <path d="M406 274 H574" stroke="#FF6750" stroke-width="5" stroke-linecap="round"/>
  <polygon fill="#FF6750" points="574,264 574,284 596,274"/>
  <text class="pill" x="480" y="302" text-anchor="middle">Drop to Upload</text>

  <!-- 3 Story Pillar Cards -->
  <rect class="card" x="44" y="362" width="276" height="134" rx="20"/>
{bookmark_ribbon(264, 362)}
  <text class="name" x="68" y="416">Easy to Use</text>
  <text class="sub" x="68" y="450">Drag to Finder · Resumes</text>

  <rect class="card" x="342" y="362" width="276" height="134" rx="20"/>
{bookmark_ribbon(562, 362)}
  <text class="name" x="366" y="416">Smooth Graphics</text>
  <text class="sub" x="366" y="450">Native SwiftUI &amp; CoreGraphics</text>

  <rect class="card" x="640" y="362" width="276" height="134" rx="20"/>
{bookmark_ribbon(860, 362)}
  <text class="name" x="664" y="416">Fast &amp; Lean</text>
  <text class="sub" x="664" y="450">Direct USB · Low memory</text>"""
    return svg_wrap(960, 536, dark, body)


def render_layers(dark: bool) -> str:
    def slab(x: int, y: int, width: int, name: str, desc: str) -> str:
        return f"""  <rect class="card" x="{x}" y="{y}" width="{width}" height="72" rx="16"/>
  <rect x="{x}" y="{y}" width="12" height="72" rx="6" fill="url(#ribbon)"/>
  <text class="name" x="{x + 34}" y="{y + 32}">{name}</text>
  <text class="sub" x="{x + 34}" y="{y + 56}">{desc}</text>"""

    # Files on the left, the screen on the right; both ride the same cable.
    slabs = [
        slab(120, 228, 720, "SupportKit", "Plain-language help · Redacted diagnostics · Device quirks"),
        slab(120, 318, 350, "TransferKit", "Resumable queue · Collision naming"),
        slab(490, 318, 350, "StitchKit", "Scrolling screenshots · Stitching"),
        slab(120, 404, 350, "MTPKit", "MTP engine · Simulated phone"),
        slab(490, 404, 350, "ADBKit", "Debug service · Screencap · Swipe"),
        slab(120, 490, 720, "CUSBTransport", "Direct C / IOKit USB · Zero-copy, low memory"),
    ]

    body = f"""  <text class="h1" x="44" y="64">Clean, modular layers</text>
  <text class="h2" x="44" y="96">Files and the screen share one cable · Simulated phones run tests offline</text>

  <!-- Top Front Ends -->
  <rect class="card" x="120" y="128" width="350" height="84" rx="18"/>
{bookmark_ribbon(414, 128)}
  <text class="name" x="148" y="166">MacCopy.app</text>
  <text class="sub" x="148" y="194">Native SwiftUI · Grid &amp; Table</text>

  <rect class="card" x="490" y="128" width="350" height="84" rx="18"/>
{bookmark_ribbon(784, 128)}
  <text class="name" x="518" y="166">maccopy CLI</text>
  <text class="sub" x="518" y="194">Same engine in Terminal</text>

{chr(10).join(slabs)}"""
    return svg_wrap(960, 606, dark, body)


def render_help(dark: bool) -> str:
    cards = [
        (44, 128, "Shares Nothing", "Unlock phone &amp; tap Allow",
         lambda x, y: f'<rect class="ink" x="{x+38}" y="{y+58}" width="32" height="24" rx="4"/><path class="coral" d="M{x+45} {y+58} v-7 a9 9 0 0 1 18 0 v7"/>'),
        (492, 128, "Transfer Off", "Switch USB to File Transfer",
         lambda x, y: f'<path class="coral" d="M{x+54} {y+48} v32 m-10 -10 l10 10 10 -10"/>'),
        (44, 286, "Another App", "Quit Photos or Image Capture",
         lambda x, y: f'<circle class="ink" cx="{x+54}" cy="{y+66}" r="16"/><path class="coral" d="M{x+46} {y+58} l16 16 m0 -16 l-16 16"/>'),
        (492, 286, "No Response", "Skip hubs · Try direct port",
         lambda x, y: f'<path class="ink" d="M{x+42} {y+66} h24"/><circle class="coralfill" cx="{x+54}" cy="{y+66}" r="6"/>'),
    ]
    items = []
    for x, y, title, sub, icon_fn in cards:
        items.append(f"""  <rect class="card" x="{x}" y="{y}" width="424" height="134" rx="20"/>
{bookmark_ribbon(x + 368, y)}
  <circle class="stone" cx="{x + 54}" cy="{y + 66}" r="32"/>
  {icon_fn(x, y)}
  <text class="name" x="{x + 104}" y="{y + 58}">{title}</text>
  <text class="sub" x="{x + 104}" y="{y + 90}">{sub}</text>""")

    body = f"""  <text class="h1" x="44" y="64">Clear help when USB stalls</text>
  <text class="h2" x="44" y="96">MacCopy diagnoses the blocker and offers a one-click fix.</text>
{chr(10).join(items)}"""
    return svg_wrap(960, 460, dark, body)


def main() -> None:
    generators = {
        "Steps": render_steps,
        "FirstLaunch": render_first_launch,
        "Overview": render_overview,
        "Layers": render_layers,
        "Help": render_help,
    }
    for name, fn in generators.items():
        for dark, suffix in ((False, "light"), (True, "dark")):
            out = DOCS_DIR / f"{name}-{suffix}.svg"
            out.write_text(fn(dark), encoding="utf-8")
            print(f"Wrote {out.name}")


if __name__ == "__main__":
    main()
