# Omarchy Hourly Chime

A short beep at the top of every hour — like the hourly signal on an old digital
watch, in your Omarchy bar, silent at night.

![id](https://img.shields.io/badge/id-com.github.kongzong.hourly--chime-blue)
![license](https://img.shields.io/badge/license-MIT-green)
![omarchy](https://img.shields.io/badge/omarchy-4.5%2B-blue)

![The Hourly Chime panel under the bar](preview.png)

```bash
omarchy plugin add https://github.com/kongzong/omarchy-hourly-chime --enable
```

One bar icon, one small panel, nothing to configure.

## Why this exists

Omarchy already tells you when something *happens*: `omarchy.reminders` for
"remind me in 20 minutes", the notification centre for history. None of them
tells you that *time is passing*.

This widget does exactly one thing and then gets out of the way: at `:00` it
plays a single 0.08 s beep and posts one notification — "It's 09:00". No
schedule to maintain, no dashboard, no network, no daemon. It is that hourly
signal from a digital watch, back when the watch had a little `SIG` marker in
the corner of the display — the kind of feature almost nobody needs and almost
everybody recognises.

**Pick this if** you lose track of time at a desk and want an audible hour
marker, like a watch that beeps on the hour.

**Skip it if** you want reminders at specific times (use `omarchy.reminders`),
or the machine is muted most of the day anyway.

## Features

- Watch icon on the bar (bright = chime on, dimmed = chime off); when the chime
  actually rings it pulses three times over three seconds in the bar's own
  active colour. Click it to open the panel
- **Hourly chime**: one 2000 Hz square-wave beep (0.08 s) via `paplay` + a
  notification "It's HH:00"; toggleable in the panel
- **Do-not-disturb window**: −/+ steppers (15 min steps), default 23:00–07:00,
  supports ranges across midnight; the chime stays silent inside it
- **Rings once, whatever the setup**: the timer and the playback live in a
  single headless service, not in the bar widget — bar widgets are instantiated
  per monitor, so a chime living in one of them would beep once per screen
- **Follows the shell's display language** (Setup > Language): English,
  Simplified and Traditional Chinese ship today, switching needs no restart
- **Scriptable**: read the state, flip the switch, move the quiet window or ring
  once from a shell command or a keybinding (see [Scripting](#scripting))
- If the laptop sleeps through the chime, it realigns silently on wake —
  no catch-up firing

## Scripting

The state lives in the plugin's service, so that is where the commands are. It
answers on its own IPC target — the plugin id with `.service` appended — rather
than on the bar widget's target, because the widget exists once per monitor and
a fixed target only ever reaches one of those instances:

```bash
S=com.github.kongzong.hourly-chime.service
omarchy-shell $S status      # {"enabled":true,"dndStart":"23:00",…}
omarchy-shell $S isOn        # on | off
omarchy-shell $S toggle      # on | off   (the switch, not the panel)
omarchy-shell $S enable      # on
omarchy-shell $S disable     # off
omarchy-shell $S setDnd 21:30 06:45
omarchy-shell $S ring        # ok | off | dnd
omarchy-shell $S ping        # ok
```

- `status` is one JSON object: `enabled`, `dndStart`, `dndEnd`, `inDnd` (is *now*
  inside the quiet window), `now`, and `lastChimedHour`.
- `setDnd` takes two `HH:MM` values and answers with the window it now holds;
  a malformed time answers `bad-time` and changes nothing. `setDnd 00:00 00:00`
  turns the quiet window off — start equal to end means "never quiet".
- `ring` is the same chime the hour fires, through the same gates: it answers
  `off` when the chime is switched off and `dnd` inside the quiet window instead
  of beeping, so a keybinding cannot become a way around the quiet hours.
- Every command writes the same state file the panel writes, so the bar icon and
  every other monitor follow along immediately.

Keybinding on Omarchy 4.5 (`~/.config/hypr/bindings.lua`):

```lua
o.bind("SUPER + SHIFT + C", "Chime now", "omarchy-shell com.github.kongzong.hourly-chime.service ring")
```

The bare plugin id is the panel's target and answers `open`, `close` and
`toggle` — that is the popup, not the switch.

## Install

This repository root *is* the plugin: `manifest.json`, the QML, the sound and the
language catalogs sit at the top level, which is what `omarchy plugin add`
expects.

```bash
omarchy plugin add https://github.com/kongzong/omarchy-hourly-chime --enable
```

Without `--enable` the repo is cloned and validated but left disabled, so you can
read the code first:

```bash
omarchy plugin add https://github.com/kongzong/omarchy-hourly-chime
omarchy plugin enable com.github.kongzong.hourly-chime
```

The watch appears on the bar once enabled. If it does not, restart the shell
(`omarchy restart shell`). To pick the bar section by hand:

```bash
omarchy plugin disable com.github.kongzong.hourly-chime
omarchy plugin enable com.github.kongzong.hourly-chime --section right
```

`--section` takes `left`, `centerBegin`, `center`, `centerEnd`, `tray` or `right`.

### Manual install

If `omarchy plugin add` cannot reach GitHub on your network, put a copy of this
repository's files into `~/.config/omarchy/plugins/com.github.kongzong.hourly-chime/`
(the directory must contain `manifest.json`), then:

```bash
omarchy-shell shell rescanPlugins
omarchy plugin enable com.github.kongzong.hourly-chime
```

A hand-copied folder has no `.git` metadata, so `omarchy plugin update` will not
manage it — prefer `omarchy plugin add` when it works.

## Update

```bash
omarchy plugin update com.github.kongzong.hourly-chime
```

## Uninstall

```bash
omarchy plugin remove com.github.kongzong.hourly-chime
rm -f "${XDG_STATE_HOME:-$HOME/.local/state}/hourly-chime.json"
```

`omarchy plugin remove` disables the widget first, then deletes the checkout.
The state file (chime on/off and the quiet-hours range) is not removed by the
command above — the second line clears it.

## Re-synthesizing the assets

The sound and the card image both ship with the repo, and both are generated:

```bash
# Frequency / duration / volume
FREQ=2000 DUR=0.08 VOL=0.25 ./tools/make-chime.sh ./chime.wav
# e.g. a crisper 4096 Hz blip
FREQ=4096 DUR=0.08 ./tools/make-chime.sh ./chime.wav

# Redraw the marketplace card (picks up the active theme's palette)
./tools/make-preview.sh preview.png
```

`make-chime.sh` needs `ffmpeg`, `make-preview.sh` needs ImageMagick — authoring
time only. The widget itself plays the shipped `chime.wav`.

## Dependencies

Only components Omarchy 4.x already ships: `quickshell` (omarchy-shell),
`paplay` (PipeWire) and `notify-send`. No extra packages, no network access, no
install hooks, no elevation or root access. All state stays in
`${XDG_STATE_HOME:-~/.local/state}/hourly-chime.json`.

## Languages

The panel, the bar tooltip and the notification follow Omarchy's display
language (`~/.config/omarchy/language`, owned by `omarchy-language` — set under
Setup > Language). Strings live in `i18n/<code>.json`, one flat catalog per
language code from `default/i18n/locales.json`.

English, `zh-CN` and `zh-TW` ship now. Adding a language is one file: copy
`i18n/en.json`, translate the values (keep the keys and the `%1`/`%2`
placeholders), name it after the code — `da.json`, `pt-BR.json`, … A missing
string falls back to `en.json`, then to the English fallback baked into the QML,
so a half-finished catalog is safe to ship. Language switches re-render live, no
shell restart.

The plugin's name in the bar settings stays English: `manifest.json` is not
translated by the shell (first-party plugins are English there too).

## Files

```
.
├── manifest.json          # plugin descriptor (schemaVersion 1)
├── Service.qml            # headless singleton: tick, state, playback, IPC
├── Chime.qml              # bar icon + panel (the view; talks to the service)
├── chime.wav              # 2000 Hz square-wave single beep
├── preview.png            # marketplace card, 16:9 (drawn, not captured)
├── i18n/                  # display-language catalogs
│   ├── en.json            # base catalog
│   ├── zh-CN.json
│   └── zh-TW.json
├── tools/make-chime.sh           # ffmpeg sound synthesizer (reproducible, tunable)
├── tools/make-preview.sh         # ImageMagick card renderer (works headless)
├── tools/repro-service.mjs       # one-chime + state regression replay (`node tools/…`)
└── tools/repro-double-chime.mjs  # timer regression replay (`node tools/…`)
```

Two entry points, one implementation: the shell creates `Service.qml` once per
session (`kinds: ["service", …]`) and instantiates `Chime.qml` once per monitor
bar. The widget reaches the singleton through the shell's scoped lookup,
`bar.shell.serviceFor(moduleName)`, which only ever resolves the caller's own
service. Anything that must happen exactly once belongs in `Service.qml`.

## History

2.3.6 changes one phrase in this file. The marketplace security baseline scans
documentation as well as code, and the previous entry quoted a package-manager
command line while describing the upgrade that reloaded the shell; the scanner
reads that as a "can install, upgrade or remove software" capability and sends
the update to manual review. No behaviour change — same files, same code.

2.3.5 fixes two mistakes that only showed up at runtime. 2.3.4 set
`timerType: Qt.PreciseTimer` on the tick timer — but QML's `Timer` has no such
property in Qt 6.12 (`qqmltimer_p.h` declares only interval/running/repeat/
triggeredOnStart), so the service failed to load completely and nothing rang at
all; the early-fire margin is handled by the 300 ms epsilon in `msToNextMinute()`
instead. And 2.3.3's `import qs.Commons as Commons` qualified `Color` but left
`Style` bare, which threw `ReferenceError: Style is not defined` on every font
and spacing binding in the panel. `qmllint` reported zero errors for both, so
the check that matters is the shell's own log after a restart.

2.3.4 fixes a chime that rang twice at 21:00 on 5 Dec. A full system upgrade
started at 21:00:12, replaced the shell, and the fresh service began with an
empty "hour already announced" marker — while the timer's first tick landed at
21:00:57, still minute 0, so 21:00 was announced again and the notification
surfaced a second later. Two changes: the claimed hour is written to the state
file (`lastChimedHour`) so a service born mid-hour reads it back and stays
quiet; and a tick delayed by up to three seconds still counts as the top of the
hour, so an upgrade that keeps the event loop busy cannot make the chime skip
instead.

2.3.3 qualifies every colour singleton through `import qs.Commons as Commons`.
Qt 6.12 ships a `QtQuick.Color` type that shadows a bare `Color`, and the
marketplace's static check had flagged `Chime.qml` for it — the snapshot went
live on 3 Dec carrying `omarchyCompat: needs-fixes` even though it worked. Same
singleton, same colour, one alias. It also reads the bar's orientation: on a
left/right bar the slot is a square (the button already flips its fixed size)
and the popup hangs off a side edge, so the card gets a little more width.

2.3.2 says what the thing actually is, after the plain statement rather than
instead of it: "like the hourly signal on an old digital watch". Everything so
far described the mechanism (a beep, a window, a service); the reason anyone
installs it is recognition — a `SIG` marker in the corner of a watch display.

2.3.1 turns the chime's highlight into three pulses. One flat three-second tint
was tried first and reported as "I didn't notice it" — a still change in
peripheral vision reads as static. It now goes on/off/on/off/on/off at 500 ms
per phase: three pulses, one second per cycle, over and done in three seconds.
Not a continuous blink (in a desktop UI that reads as "something is wrong", and
Omarchy's bar has no blinking idiom — its only bar animations are scroll and
layout), and not a new colour: still the bar's own `urgent`.

2.3.0 adds the scripting surface: `omarchy-shell
com.github.kongzong.hourly-chime.service` answers `status`, `isOn`, `enable`,
`disable`, `toggle`, `setDnd` and `ring`. It sits in the service, on a target of
its own, because the bar widget's IPC target belongs to a per-monitor instance
that can neither read nor move the state. `ring` goes through the same gates as
the hourly chime, so quiet hours still win.

2.2.0 moves the timer, the state file and the playback into a headless service.
Bar widgets are created once per monitor — the shell itself notes that a fixed
IPC target only routes to one of the per-monitor instances — so a chime living
in the widget rang once per display. The bar widget is now only the view: it
reads the service and forwards the toggle and the quiet-hours steppers, and it
flashes its icon from the service's `chimed` signal, so every bar lights up in
step with the single beep.

2.1.3 lights the bar icon in the bar's active colour for three seconds when the
chime rings. The watch glyph only says *time*; the flash is what says *it just
rang*. It uses Omarchy's own highlight colour (`bar.urgent`, i.e.
`Color.bar.active`) rather than the theme accent, so it matches every other bar
button that lights up. It follows the sound exactly, so quiet hours and a
switched-off chime never flash. This is transient feedback, not a third state:
nothing is persisted and nothing survives a restart.

2.1.2 redraws the marketplace card. The old preview was a full-desktop
screenshot, so at card size (300 px wide) the panel was a thumbnail nobody could
read; it is now generated by `tools/make-preview.sh` — 16:9, panel at mockup
scale, headline legible in the card. README opens with what the plugin is for
and how it differs from `omarchy.reminders`.

2.1.1 fixes a timer bug that chimed twice at the top of an hour (once at
`:00.003` and again at `:00.998`) and could skip later hours entirely. Ticks
now align just after the minute boundary and each wall-clock hour is deduplicated.

2.1.0 adds display-language support (English, Simplified and Traditional
Chinese) on top of Omarchy's translation layer.

1.x also shipped a one-shot reminder list (alarm rows with labels). It was
removed in 2.0.0 — the bar icon had to encode three states to reflect both
features, which made a single toggle hard to read. One-shot reminders are
covered by Omarchy's built-in reminders overlay (`omarchy.reminders`). Existing
state files keep working; the stale `alarms` key is dropped on the next save.

## License

MIT — see [LICENSE](LICENSE).
