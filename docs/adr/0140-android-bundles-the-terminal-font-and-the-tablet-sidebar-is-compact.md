# 0140: Android bundles the terminal font, and the tablet's sidebar gives its height to the list

## Status

Proposed (2026-12-28). Extends ADR 0080 to Android. Changes ADR 0109 §9 and ADR 0105 for the Android tablet's sidebar footer.

## Context

- The terminal used `Typeface.MONOSPACE`. A font theme of the device can replace it with a proportional font. On a Lenovo tablet with such a theme, the letters had different widths, and the cell had the width of its `W`. All text looked spread out, and Japanese most of all.
- On that tablet (1105 x 692 dp, landscape) the sidebar's list had about 275 dp, 40% of the height. The title, the segments, the message field, a card per host and the host menu took the rest. The message field's hint was cut.

## Decision

1. **The Android app bundles the same fonts as the Apple apps**: JetBrains Mono in four styles, then the Nerd Font symbols, then the system's fonts. The files and licenses stay in `apple/Muxa/Muxa/Fonts`, which is an asset folder of the Android app, as the Reader is. There is no font setting.
2. **Every monospace text uses it** (`MonoFont`), not only the terminal: the theme changes `FontFamily.Monospace` the same way.
3. **A character of a fallback font is centered in its cells**, and narrowed when it is wider than them. Japanese is 1 em wide in two cells of 1.2 em together.
4. **The tablet's sidebar has three fixed rows**, each with 48 dp targets:
   - The segments and the message button. There is no title, because the picked segment says the same. The Inbox's tools sit beside its categories, and New Bot is the phone's round button.
   - The message field. Send shows when there is something to send. The host that gets the message shows when the user writes.
   - One row for all hosts, with the host menu at its end. One host shows CPU, memory and free disk. Several show their dot and mark, and in words only what is wrong: "Offline", "Reconnecting…", or a value past its limit. Hosts with a problem come first.
5. **The phone's layout does not change.** The sidebar stays 360 dp wide, so the terminal keeps its columns.

## Consequences

- The list gets at least 60% of that screen in Projects and Bots. The Inbox has its capture field and categories above its list, and the Needs you banner takes 52 dp more while an agent waits.
- With several hosts, normal CPU and memory values are one tap away.
- The terminal has as many columns as with Android's own monospace font, and about a tenth fewer rows, because JetBrains Mono's lines are taller. This is also so on a phone.
- The app grows by about 3.6 MB before compression.
- Android 9 cannot chain bundled fonts, so it shows no Nerd Font icons.
- Alternatives not taken:
  - Measure the cell with an average letter: proportional letters still do not fit a grid.
  - Load `/system/fonts/DroidSansMono.ttf`: the path is not an API, and it has no bold.
  - A wider sidebar: it takes columns from the terminal and gives the list no height.
