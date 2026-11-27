import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons

// Headless singleton for the hourly chime.
//
// Bar widgets are instantiated once per monitor — shell.qml spells it out: "a
// fixed IPC target only ever routes to one of the per-monitor instances". A
// timer or a player living in the widget therefore runs once per display: three
// monitors meant three beeps and three notifications. The shell creates exactly
// one of these per enabled plugin that declares the "service" kind (see
// ensureService in shell.qml), so the minute tick, the state file and the
// playback all live here.
//
// It is created with a null QObject parent and is deliberately invisible: no
// window, no bar, no `bar` property. Nothing here may touch the scene graph;
// the bar widget owns every pixel and listens to `chimed` for its flash.
//
// It also owns the scripting surface (`omarchy-shell <id>.service …`), because
// this is the one instance a script can reach with a state change that sticks.
Item {
  id: root

  // Injected by the shell host (shell.qml ensureService).
  property QtObject shell: null

  // ------------------------------------------------------------- state
  // chimeOn instead of enabled: Item already has `enabled`, do not shadow it.
  property bool chimeOn: false
  property int dndStartMin: 23 * 60
  property int dndEndMin: 7 * 60
  // Wall-clock hour of the last chime we handled. Guarantees at most one
  // notification per hour regardless of how many ticks land in minute 0.
  property string lastFiredHour: ""

  // Emitted right after the beep and the notification actually went out. The
  // bar widget turns this into a 3-second highlight; it is a signal rather than
  // a property so that nothing about it can persist or accumulate state.
  signal chimed()

  readonly property string statePath: (Quickshell.env("XDG_STATE_HOME") || (Quickshell.env("HOME") + "/.local/state")) + "/hourly-chime.json"

  // -------------------------------------------------------------- i18n
  // The notification is assembled here, so the catalogs are read here too.
  // Same resolution rule as the widget: plugins load through the qs:// scheme,
  // so drop the scheme and the // authority separately and keep the absolute
  // path; a non-rooted result means "no catalog" and every call falls back to
  // its English text.
  readonly property string i18nDir: {
    var u = String(Qt.resolvedUrl("i18n")).replace(/^[A-Za-z][A-Za-z0-9+.-]*:/, "")
    u = u.replace(/^\/\//, "")
    return u.charAt(0) === "/" ? u.replace(/\/+$/, "") : ""
  }

  Translations {
    id: strings
    directory: root.i18nDir
  }

  function tr(key, fallback) {
    return strings.t(key, fallback)
  }

  // ------------------------------------------------------------ helpers
  // Kept in step with the copy in Chime.qml: the widget formats the DND row,
  // this one formats the notification body and the saved state. Both are four
  // pure lines, so sharing them through a .js import would cost more than it
  // saves.
  function fmtTime(min) {
    var h = Math.floor(min / 60) % 24
    var m = min % 60
    return (h < 10 ? "0" : "") + h + ":" + (m < 10 ? "0" : "") + m
  }

  function parseTime(str, fallbackMin) {
    var m = String(str || "").match(/^(\d{1,2}):(\d{2})$/)
    if (!m) return fallbackMin
    var v = Number(m[1]) * 60 + Number(m[2])
    return (v >= 0 && v < 1440) ? v : fallbackMin
  }

  // parseTime above is forgiving by design: it repairs whatever a hand-edited
  // state file contains. A caller over IPC gets no such repair — "-1" means
  // "you typed something that is not a time", so the caller can be told.
  function parseStrict(str) {
    var m = String(str || "").match(/^(\d{1,2}):(\d{2})$/)
    if (!m) return -1
    var h = Number(m[1])
    var mi = Number(m[2])
    if (!(h >= 0 && h <= 23 && mi >= 0 && mi <= 59)) return -1
    return h * 60 + mi
  }

  // Quiet-hours check, supports ranges across midnight (23:00–07:00).
  function inDnd(minOfDay) {
    if (dndStartMin === dndEndMin) return false
    if (dndStartMin < dndEndMin) return minOfDay >= dndStartMin && minOfDay < dndEndMin
    return minOfDay >= dndStartMin || minOfDay < dndEndMin
  }

  function loadState(text) {
    var data = {}
    try { data = JSON.parse(text) } catch (e) { data = {} }
    chimeOn = data.enabled === true
    dndStartMin = parseTime(data.dndStart, 23 * 60)
    dndEndMin = parseTime(data.dndEnd, 7 * 60)
  }

  function saveState() {
    // Older versions also stored a reminder list under "alarms"; it is simply
    // dropped here, so the file is rewritten clean on the first save.
    stateFile.setText(JSON.stringify({
      enabled: root.chimeOn,
      dndStart: fmtTime(root.dndStartMin),
      dndEnd: fmtTime(root.dndEndMin)
    }, null, 2) + "\n")
  }

  function setEnabled(value) {
    root.chimeOn = value === true
    root.saveState()
  }

  function shiftDndStart(delta) {
    root.dndStartMin = ((root.dndStartMin + delta) % 1440 + 1440) % 1440
    root.saveState()
  }

  function shiftDndEnd(delta) {
    root.dndEndMin = ((root.dndEndMin + delta) % 1440 + 1440) % 1440
    root.saveState()
  }

  // Absolute set, used by the IPC surface. Returns the window it now holds, or
  // "bad-time" and nothing written. start === end is kept as-is: inDnd() reads
  // that as "no quiet hours at all", which is a legitimate setting.
  function setDnd(start, end) {
    var s = root.parseStrict(start)
    var e = root.parseStrict(end)
    if (s < 0 || e < 0) return "bad-time"
    root.dndStartMin = s
    root.dndEndMin = e
    root.saveState()
    return root.fmtTime(s) + " " + root.fmtTime(e)
  }

  // One chime on demand, through the same gates as the hourly one: a muted or
  // switched-off chime stays silent, so a keybinding can never become a way
  // around the quiet window. It deliberately does not touch lastFiredHour —
  // an on-demand ring is not "this hour has been announced".
  function ringNow() {
    var now = new Date()
    return root.fireChime(now.getHours() * 60 + now.getMinutes())
  }

  // Everything a script needs to know, in one call.
  function statusJson() {
    var now = new Date()
    var nowMin = now.getHours() * 60 + now.getMinutes()
    return JSON.stringify({
      enabled: root.chimeOn,
      dndStart: root.fmtTime(root.dndStartMin),
      dndEnd: root.fmtTime(root.dndEndMin),
      inDnd: root.inDnd(nowMin),
      now: root.fmtTime(nowMin),
      lastChimedHour: root.lastFiredHour
    })
  }

  FileView {
    id: stateFile
    path: root.statePath
    watchChanges: true
    atomicWrites: true
    printErrors: false
    onLoaded: root.loadState(text())
    onLoadFailed: root.loadState("{}")
    onFileChanged: reload()
  }

  // -------------------------------------------------------------- fire
  readonly property string chimePath: Qt.resolvedUrl("chime.wav").toString().replace(/^file:\/\//, "")

  // Returns why it rang or why it stayed quiet: "ok", "off" or "dnd". The hourly
  // tick ignores the answer; the IPC ring() hands it back to the caller, so a
  // script can tell "muted by the quiet window" from "switched off".
  function fireChime(minOfDay) {
    if (!root.chimeOn) return "off"
    if (root.inDnd(minOfDay)) return "dnd"
    Quickshell.execDetached(["paplay", root.chimePath])
    Quickshell.execDetached([
      "notify-send", "-a", "hourly-chime",
      root.tr("hourlyChime.notificationTitle", "Hourly Chime"),
      root.tr("hourlyChime.notificationBody", "It's %1").arg(fmtTime(minOfDay))
    ])
    root.chimed()
    return "ok"
  }

  // ------------------------------------------------------- minute tick
  // Aim a little AFTER the next minute boundary, not exactly at it. QQmlTimer
  // schedules the next tick relative to the *previous tick timestamp*, but the
  // Date below is read a few ms later inside the handler; targeting :00.000
  // made the next tick land at :59.99x — still minute 0 — so the hour chimed
  // twice (:00.003 and :00.998). The 50 ms epsilon keeps ticks on the far
  // side of the boundary; hourKey() below is the hard guarantee if a slow
  // handler, a suspend or a clock step defeats it anyway.
  // See tools/repro-double-chime.mjs for the regression replay.
  function msToNextMinute() {
    var now = new Date()
    var next = new Date(now.getFullYear(), now.getMonth(), now.getDate(),
                        now.getHours(), now.getMinutes() + 1, 0, 50)
    // The clamp only guards a backwards clock step / DST normalisation.
    return Math.max(50, next.getTime() - now.getTime())
  }

  // Second line of defence: one chime per wall-clock hour, whatever the tick
  // timing. Deliberately conservative — if the clock steps or DST repeats an
  // hour, we would rather skip than chime twice. The hour is marked handled
  // even when the chime is off or inside the quiet window: no late catch-up.
  function hourKey(d) {
    return d.getFullYear() + "-" + d.getMonth() + "-" + d.getDate() + "-" + d.getHours()
  }

  // Wake every minute and fire at :00. If a tick was missed (e.g. after
  // sleep), realign silently — no catch-up.
  Timer {
    id: tickTimer
    repeat: true
    running: true
    triggeredOnStart: false
    interval: 60000
    onTriggered: {
      var now = new Date()
      if (now.getMinutes() === 0) {
        var key = root.hourKey(now)
        if (key !== root.lastFiredHour) {
          root.lastFiredHour = key
          root.fireChime(now.getHours() * 60 + now.getMinutes())
        }
      }
      tickTimer.interval = root.msToNextMinute()
    }
  }

  Component.onCompleted: {
    tickTimer.interval = root.msToNextMinute()
    // The catalogs are read silently (printErrors: false), so an unresolved
    // directory would just look like "no translation exists" — say so once.
    if (root.i18nDir === "")
      console.warn("hourly-chime service: i18n directory unresolved, falling back to English")
  }

  // --------------------------------------------------------------- IPC
  //
  // The widget's Panel already answers open/close/toggle on the bare plugin id,
  // but that target belongs to a per-monitor instance: a script reaching it can
  // only ever talk to one screen's popup, and it cannot read or move the state.
  // The state lives here, so this is where the scriptable surface goes.
  //
  // A separate target, not the same one: IPC targets are one namespace shared by
  // every plugin, the first live handler for a target wins, and the shell spells
  // out that a fixed target "only ever routes to one of the per-monitor
  // instances". ".service" is suffixed to the plugin id so two plugins that both
  // call themselves hourly-chime can never shadow each other.
  //
  //   omarchy-shell com.github.kongzong.hourly-chime.service status
  readonly property string ipcTarget: "com.github.kongzong.hourly-chime.service"

  ShellIpc {
    target: root.ipcTarget

    // Liveness probe: answers even when the chime is off.
    function ping(): string { return "ok" }

    function status(): string { return root.statusJson() }

    function isOn(): string { return root.chimeOn ? "on" : "off" }

    function enable(): string {
      root.setEnabled(true)
      return isOn()
    }

    function disable(): string {
      root.setEnabled(false)
      return isOn()
    }

    function toggle(): string {
      root.setEnabled(!root.chimeOn)
      return isOn()
    }

    // setDnd 21:30 06:45 → "21:30 06:45"; same start and end means "never quiet".
    function setDnd(start: string, end: string): string { return root.setDnd(start, end) }

    // ring → "ok" | "off" | "dnd"
    function ring(): string { return root.ringNow() }
  }
}
