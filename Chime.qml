import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons as Commons
import qs.Ui

// Hourly chime — bar icon + popup panel (chime toggle + quiet hours).
//
// This file is only the view. The state file, the minute tick and the playback
// live in Service.qml, because a bar widget is instantiated once per monitor:
// keeping them here would ring once per display. Everything below reads the
// service and forwards user actions to it.
//
// Structure copied from the official agents plugin: Panel owns lifecycle/IPC,
// BarIconButton is the bar button, KeyboardPanel is the anchored popup panel.
Panel {
  id: root
  moduleName: "com.github.kongzong.hourly-chime"
  ipcTarget: "com.github.kongzong.hourly-chime"

  // The bar sizes each slot from the root's implicit size — must bind to the button
  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  // A vertical bar (left/right screen edge) turns the slot into a square:
  // BarIconButton already swaps its fixedWidth/fixedHeight on `bar.vertical`,
  // and KeyboardPanel derives its barPos from the host bar, so this widget
  // needs no separate layout branch. The flag is read for one real decision —
  // a popup hanging off a side edge has the whole screen width to grow into,
  // while one squeezed under a top/bottom bar sits between its neighbouring
  // widgets — so the card is allowed to be a little wider on a vertical bar.
  readonly property bool onVerticalBar: bar ? bar.vertical : false

  // Colour singletons are qualified through the alias: Qt 6.12 ships its own
  // QtQuick.Color type that shadows a bare `Color`, so the unqualified form is
  // flagged (`qt612-unqualified-color`) and may break once the shadowing lands.
  // `qs.Commons` exports the singleton `Color` (Commons/qmldir: `singleton Color
  // 1.0 Color.qml`), which is why `Commons.Color.accent` resolves — an earlier
  // note here claimed it threw a ReferenceError, and that was wrong.
  readonly property color foreground: bar ? bar.foreground : Commons.Color.foreground
  readonly property color dim: Qt.darker(foreground, 1.55)
  readonly property color accent: Commons.Color.accent

  // ----------------------------------------------------------- service
  // serviceFor() is the shell's own channel for a plugin to reach its own
  // service, and it is scoped: pluginServiceFor() returns null unless the
  // caller's id resolves to the requested one, so this can only ever see ours.
  // Bar widgets are recreated per monitor and this lookup is a map read, so
  // asking on every binding evaluation is cheap.
  //
  // svcProbe is the safety net. The shell reassigns its `services` map as each
  // service registers, which normally re-evaluates the binding on its own; the
  // probe covers a registration that lands after the bar, and gives up loudly
  // instead of leaving an icon that silently does nothing.
  property int svcProbe: 0
  property int probeTries: 0
  property bool svcGaveUp: false

  readonly property var svc: {
    root.svcProbe   // binding dependency — bumped by the probe below
    var sh = root.bar ? root.bar.shell : null
    if (!sh || typeof sh.serviceFor !== "function") return null
    return sh.serviceFor(root.moduleName)
  }

  Timer {
    running: root.svc === null && !root.svcGaveUp
    interval: 500
    repeat: true
    onTriggered: {
      if (root.svc !== null) return
      if (root.probeTries >= 20) {
        root.svcGaveUp = true
        console.warn("hourly-chime: service never registered — is the plugin enabled with kinds [\"service\", ...]?")
        return
      }
      root.probeTries++
      root.svcProbe++
    }
  }

  // Read-only mirrors of the service state, with the same defaults the service
  // uses, so the panel still renders sanely for the tick before it loads.
  readonly property bool chimeOn: root.svc ? root.svc.chimeOn === true : false
  readonly property int dndStartMin: root.svc ? root.svc.dndStartMin : 23 * 60
  readonly property int dndEndMin: root.svc ? root.svc.dndEndMin : 7 * 60

  // Three pulses right after a chime actually rings. The watch glyph only says
  // "time", so this is what says "it just rang": the icon goes to the bar's
  // active colour, off, on, off, on, off over three seconds.
  //
  // A single flat tint was tried first and is not enough — a still change in
  // peripheral vision reads as static, and it was reported as "I didn't notice
  // it". A continuous blink would be the other extreme: in a desktop UI an
  // indefinite blink reads as "something is wrong", and Omarchy's bar has no
  // blinking idiom at all (its only bar animations are scroll and layout).
  // Three pulses send exactly one signal, "it rang", and then stop.
  // Transient feedback only — it is NOT a third state, never persisted, never
  // survives a restart. Every bar pulses, which is right: they all show the
  // same event.
  readonly property int flashPhases: 6          // on/off pairs: 6 phases = 3 pulses

  property int flashTicks: 0

  // Pure so the replay in tools/repro-service.mjs can walk the whole sequence.
  function flashActive(ticks) {
    return ticks > 0 && ticks % 2 === 0
  }

  readonly property bool flashOn: root.flashActive(root.flashTicks)

  Connections {
    target: root.svc
    function onChimed() {
      // Re-arming during a pulse restarts the sequence; the first on phase is
      // immediate because 6 is even.
      root.flashTicks = root.flashPhases
    }
  }

  // Must sit at the root: a Timer nested inside KeyboardPanel would not run
  // predictably while the panel is closed, which is exactly when the chime fires.
  // `running` is a binding, never start()/stop(), so a tick storm cannot leave
  // it armed after the last phase.
  Timer {
    id: flashTimer
    interval: 500
    repeat: true
    running: root.flashTicks > 0
    onTriggered: root.flashTicks = Math.max(0, root.flashTicks - 1)
  }

  // -------------------------------------------------------------- i18n
  // Catalogs live in <plugin>/i18n/<language>.json beside the QML, following
  // the language Omarchy picks under Setup > Language (~/.config/omarchy/
  // language, owned by omarchy-language). qs.Commons.Translations merges
  // current language -> base language -> en.json -> the key itself, and
  // watches the files, so switching language re-renders without a restart.
  // Plugins load through the qs:// scheme, so Qt.resolvedUrl can hand back a
  // qs:// URL rather than file:// — strip whatever scheme it returns and keep
  // the absolute path. If the result is not rooted, the catalog simply misses
  // and every call falls back to its English text.
  readonly property string i18nDir: {
    var u = String(Qt.resolvedUrl("i18n")).replace(/^[A-Za-z][A-Za-z0-9+.-]*:/, "")
    u = u.replace(/^\/\//, "")   // drop the // authority separator of scheme:///
    return u.charAt(0) === "/" ? u.replace(/\/+$/, "") : ""
  }

  Commons.Translations {
    id: strings
    directory: root.i18nDir
  }

  // Every call site passes its English text as the fallback: if a catalog is
  // missing or unreadable the UI still reads in English, never as raw keys.
  function tr(key, fallback) {
    return strings.t(key, fallback)
  }

  // Display formatting for the quiet-hours row. The service keeps its own copy
  // for the notification body and the saved state — four pure lines each, and a
  // shared .js import would be more moving parts than it removes.
  function fmtTime(min) {
    var h = Math.floor(min / 60) % 24
    var m = min % 60
    return (h < 10 ? "0" : "") + h + ":" + (m < 10 ? "0" : "") + m
  }

  Component.onCompleted: {
    // The catalogs are read silently (printErrors: false), so an unresolved
    // directory would just look like "no translation exists" — say so once.
    if (root.i18nDir === "")
      console.warn("hourly-chime: i18n directory unresolved, falling back to English")
  }

  // Small −/+ stepper button used in the DND row
  component StepButton: Text {
    property string glyph: "-"
    signal stepped()
    text: glyph
    color: mouse.containsMouse ? root.accent : root.foreground
    font.family: root.bar ? root.bar.fontFamily : Commons.Style.font.family
    font.pixelSize: Commons.Style.font.body
    font.weight: Font.DemiBold

    MouseArea {
      id: mouse
      anchors.fill: parent
      anchors.margins: -Commons.Style.space(6)
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onClicked: parent.stepped()
    }
  }

  // --------------------------------------------------------- bar button
  // Wristwatch glyph (md-watch, U+F0589) reads as "a watch", not as an alarm.
  // MDI has no "off" variant for it, so the off state is the same glyph dimmed
  // instead of a slashed bell — the shape stays stable, only the weight changes.
  // `active` only recolours the glyph (WidgetButton: the text colour picks
  // activeColor when active), so the flash costs no extra layout. activeColor
  // is deliberately left alone: Omarchy's bar exposes `urgent` — which is
  // Color.bar.active, falling back to Color.urgent — and that is the exact
  // colour every other bar button uses when it lights up. Overriding it with
  // the theme accent made this one icon flash a colour nothing else on the
  // bar uses.
  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: "\uDB81\uDD89"
    active: root.flashOn
    opacity: root.chimeOn ? 1.0 : 0.42
    tooltipText: root.chimeOn
                 ? root.tr("hourlyChime.tooltipOn", "Hourly chime on · quiet %1–%2")
                     .arg(root.fmtTime(root.dndStartMin)).arg(root.fmtTime(root.dndEndMin))
                 : root.tr("hourlyChime.tooltipOff", "Hourly chime off")
    onPressed: function(buttonCode) {
      if (buttonCode === Qt.LeftButton) root.toggle()
    }
  }

  // -------------------------------------------------------- popup panel
  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    contentWidth: panel.fittedContentWidth(Commons.Style.space(root.onVerticalBar ? 320 : 300))
    contentHeight: panel.fittedContentHeight(column.implicitHeight, Commons.Style.space(520))

    Column {
      id: column
      width: parent.width
      spacing: Commons.Style.space(14)

      // ---- Chime toggle ----
      Item {
        width: parent.width
        height: Math.max(titleText.implicitHeight, switchControl.trackHeight)

        Text {
          id: titleText
          anchors.left: parent.left
          anchors.verticalCenter: parent.verticalCenter
          text: root.tr("hourlyChime.title", "Hourly Chime")
          color: root.foreground
          font.family: bar ? bar.fontFamily : Commons.Style.font.family
          font.pixelSize: Commons.Style.font.body
          font.weight: Font.DemiBold
        }

        ToggleSwitch {
          id: switchControl
          anchors.right: parent.right
          anchors.verticalCenter: parent.verticalCenter
          checked: root.chimeOn
          foreground: root.foreground
          onToggled: {
            // ToggleSwitch does not flip itself; the service owns the value and
            // writes it through, so every monitor bar follows the same file.
            if (root.svc) root.svc.setEnabled(!root.chimeOn)
          }
        }
      }

      // ---- DND window, visually part of the chime section ----
      Item {
        width: parent.width
        height: Commons.Style.space(28)

        // Left: label + start group [- 23:00 +]
        Text {
          id: dndLabel
          anchors.left: parent.left
          anchors.verticalCenter: parent.verticalCenter
          text: root.tr("hourlyChime.doNotDisturb", "Do not disturb")
          color: root.dim
          font.family: bar ? bar.fontFamily : Commons.Style.font.family
          font.pixelSize: Commons.Style.font.bodySmall
        }
        StepButton {
          id: dndMinusStart
          anchors.left: dndLabel.right
          anchors.leftMargin: Commons.Style.space(10)
          anchors.verticalCenter: parent.verticalCenter
          glyph: "-"
          onStepped: if (root.svc) root.svc.shiftDndStart(-15)
        }
        Text {
          id: dndTimeStart
          anchors.left: dndMinusStart.right
          anchors.leftMargin: Commons.Style.space(8)
          anchors.verticalCenter: parent.verticalCenter
          text: root.fmtTime(root.dndStartMin)
          color: root.foreground
          font.family: bar ? bar.fontFamily : Commons.Style.font.family
          font.pixelSize: Commons.Style.font.body
        }
        StepButton {
          id: dndPlusStart
          anchors.left: dndTimeStart.right
          anchors.leftMargin: Commons.Style.space(8)
          anchors.verticalCenter: parent.verticalCenter
          glyph: "+"
          onStepped: if (root.svc) root.svc.shiftDndStart(15)
        }

        // Range connector between the two groups, centered in the gap
        Text {
          anchors.left: dndPlusStart.right
          anchors.right: dndMinusEnd.left
          anchors.verticalCenter: parent.verticalCenter
          horizontalAlignment: Text.AlignHCenter
          text: root.tr("hourlyChime.rangeTo", "to")
          color: root.dim
          font.family: bar ? bar.fontFamily : Commons.Style.font.family
          font.pixelSize: Commons.Style.font.body
        }

        // Right: end group [- 07:00 +], flush right
        StepButton {
          id: dndMinusEnd
          anchors.right: dndTimeEnd.left
          anchors.rightMargin: Commons.Style.space(8)
          anchors.verticalCenter: parent.verticalCenter
          glyph: "-"
          onStepped: if (root.svc) root.svc.shiftDndEnd(-15)
        }
        Text {
          id: dndTimeEnd
          anchors.right: dndPlusEnd.left
          anchors.rightMargin: Commons.Style.space(8)
          anchors.verticalCenter: parent.verticalCenter
          text: root.fmtTime(root.dndEndMin)
          color: root.foreground
          font.family: bar ? bar.fontFamily : Commons.Style.font.family
          font.pixelSize: Commons.Style.font.body
        }
        StepButton {
          id: dndPlusEnd
          anchors.right: parent.right
          anchors.verticalCenter: parent.verticalCenter
          glyph: "+"
          onStepped: if (root.svc) root.svc.shiftDndEnd(15)
        }
      }
    }
  }
}
