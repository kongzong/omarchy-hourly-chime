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
    // Persisted, because memory does not survive a shell reload. A package
    // upgrade at 21:00:12 replacing the shell left the fresh service with an
    // empty lastFiredHour, and it announced 21:00 a second time (see the tick
    // below). Reading the hour back means even a service created in the middle
    // of the hour knows it is already spoken for.
    lastFiredHour = typeof data.lastChimedHour === "string" ? data.lastChimedHour : ""
  }

  function saveState() {
    // Older versions also stored a reminder list under "alarms"; it is simply
    // dropped here, so the file is rewritten clean on the first save.
    stateFile.setText(JSON.stringify({
      enabled: root.chimeOn,
      dndStart: fmtTime(root.dndStartMin),
      dndEnd: fmtTime(root.dndEndMin),
      lastChimedHour: root.lastFiredHour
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
  // Aim a little AFTER the next minute boundary, not exactly at it. The Date
  // below is read a few ms later inside the handler, so targeting :00.000 puts
  // the tick at :59.99x — still minute 0. The 50 ms epsilon keeps it on the far
  // side. It is only a margin, not the guarantee: the real one is that the
  // timer runs as a PreciseTimer (below), because Qt's default CoarseTimer may
  // fire up to 5% early — three seconds on a one-minute interval — and that is
  // exactly what produced a second chime at 21:00:57 on 5 Dec, right after a
  // package upgrade reloaded the shell mid-hour. See hourKey()/lastFiredHour.
  // Regression replay: tools/repro-double-chime.mjs and repro-service.mjs.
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

  // Does this minute announce an hour? Minute 0, plus the first three seconds
  // of minute 1 so that a tick the event loop delayed (a package upgrade keeps
  // it busy for minutes) still lands. This is only the "looks like the top of
  // an hour" test — hourKey()/lastFiredHour is what refuses a second chime for
  // an hour that already rang, which is the part that has to hold.
  function isChimeTick(d) {
    var m = d.getMinutes()
    return m === 0 || (m === 1 && d.getSeconds() < 3)
  }

  // Wake every minute and fire at :00. If a tick was missed (e.g. after
  // sleep), realign silently — no catch-up.
  //
  // PreciseTimer, not the default CoarseTimer: Qt lets a coarse timer fire up
  // to 5% early, and 5% of 60 s is 3 s — enough for the tick to land at
  // 21:00:57, which still reads as minute 0 and so still counts as the top of
  // the hour. Combined with a reload that empties lastFiredHour, that is how
  // one hour gets announced twice. A precise timer removes the early side; the
  // 3 s late window in isChimeTick() absorbs the other side (a busy event loop
  // during an upgrade delays the tick instead of advancing it), and
  // lastFiredHour is what actually decides — one chime per wall-clock hour, no
  // matter who ticks.
  Timer {
    id: tickTimer
    repeat: true
    running: true
    triggeredOnStart: false
    timerType: Qt.PreciseTimer
    interval: 60000
    onTriggered: {
      var now = new Date()
      if (root.isChimeTick(now)) {
        var key = root.hourKey(now)
        if (key !== root.lastFiredHour) {
          root.lastFiredHour = key
          // Persist before playing, so the hour is claimed even if playback or
          // the notification is what fails. Also what a reloaded service reads.
          root.saveState()
          // Announce the hour that just passed, not the second we are in.
          root.fireChime(now.getHours() * 60)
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
