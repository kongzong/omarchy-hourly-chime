// Replays the real JS out of Service.qml / Chime.qml and asserts the one-chime
// invariant that motivated 2.2.0: bar widgets are per-monitor, so nothing that
// rings may live in the widget. Run: node tools/repro-service.mjs
import fs from "node:fs";
import vm from "node:vm";
import path from "node:path";
import { fileURLToPath } from "node:url";

const __dirname = path.dirname(fileURLToPath(import.meta.url));

const DIR = path.join(__dirname, "..");   // run from tools/ as well as the repo root
const serviceSrc = fs.readFileSync(path.join(DIR, "Service.qml"), "utf8");
const widgetSrc = fs.readFileSync(path.join(DIR, "Chime.qml"), "utf8");
const manifest = JSON.parse(fs.readFileSync(path.join(DIR, "manifest.json"), "utf8"));

function grab(src, name) {
  const i = src.indexOf("function " + name + "(");
  if (i < 0) throw new Error("no function " + name);
  const s = src.indexOf("{", i);
  let d = 0, j = s;
  for (; j < src.length; j++) {
    if (src[j] === "{") d++;
    else if (src[j] === "}") { d--; if (d === 0) { j++; break; } }
  }
  return src.slice(i, j);
}

// ---------------------------------------------------------------- sandbox
const calls = [];
const stateWrites = [];
let chimeCount = 0;

const root = {
  chimeOn: false,
  dndStartMin: 23 * 60,
  dndEndMin: 7 * 60,
  lastFiredHour: "",
  chimed: function() { chimeCount++; },
  tr: function(k, f) { return { arg: function(v) { return f.replace("%1", v); } , toString: function(){ return f; } }; },
  stateFile: { setText: function(t) { stateWrites.push(t); } },
};
root.root = root;

const ctx = vm.createContext({
  console,
  Date,
  Math,
  Number,
  String,
  JSON,
  Quickshell: { execDetached: function(a) { calls.push(a); } },
});
Object.assign(ctx, { root });
ctx.Quickshell.execDetached = function(a) { calls.push(a); };

const names = ["fmtTime", "parseTime", "inDnd", "loadState", "saveState",
               "setEnabled", "shiftDndStart", "shiftDndEnd", "fireChime",
               "msToNextMinute", "hourKey", "isChimeTick",
               "parseStrict", "setDnd", "ringNow", "statusJson"];
const body = names.map(n => grab(serviceSrc, n)).join("\n\n");
const expose = names.map(n => "this." + n + " = " + n + ";").join("\n");
vm.runInContext("with (root) {\n" + body + "\n" + expose + "\n}", ctx);
const S = {};
for (const n of names) { S[n] = ctx[n]; root[n] = ctx[n]; }   // root.* for cross-calls

let pass = 0, fail = 0;
function check(label, cond, extra) {
  if (cond) { pass++; console.log("  ok   " + label); }
  else { fail++; console.log("  FAIL " + label + (extra !== undefined ? "  [" + extra + "]" : "")); }
}
function reset() { calls.length = 0; chimeCount = 0; stateWrites.length = 0; }

// ------------------------------------------------- state (round trip)
reset();
S.loadState('{"enabled":true,"dndStart":"22:30","dndEnd":"06:15"}');
check("loadState restores enabled", root.chimeOn === true);
check("loadState restores dnd window", root.dndStartMin === 1350 && root.dndEndMin === 375,
      root.dndStartMin + "/" + root.dndEndMin);

reset();
S.loadState('{"enabled":false,"dndStart":"garbage","dndEnd":"25:99"}');
check("bad dnd values fall back to 23:00/07:00",
      root.dndStartMin === 1380 && root.dndEndMin === 420, root.dndStartMin + "/" + root.dndEndMin);

reset();
S.loadState('{"enabled":true,"alarms":[{"time":"11:00"}]}');
check("a 1.x state file with alarms loads and ignores them", root.chimeOn === true);

reset();
S.loadState("not json at all");
check("corrupt state falls back to off + defaults",
      root.chimeOn === false && root.dndStartMin === 1380 && root.dndEndMin === 420);

// --------------------------------------------------------- fire gates
root.chimeOn = true; root.dndStartMin = 1380; root.dndEndMin = 420;
reset(); S.fireChime(9 * 60);
check("enabled, 09:00 -> beep + notify + chimed()",
      calls.length === 2 && chimeCount === 1, calls.length + "/" + chimeCount);
check("09:00 sends paplay then notify-send",
      calls[0][0] === "paplay" && calls[1][0] === "notify-send");
check("notification body carries the time",
      String(calls[1][4]).indexOf("09:00") !== -1, String(calls[1][4]));
check("notification still tagged as hourly-chime",
      calls[1][2] === "hourly-chime" && String(calls[1][3]).length > 0, calls[1].join(" | "));

root.chimeOn = false;
reset(); S.fireChime(9 * 60);
check("switched off -> nothing, no chimed()", calls.length === 0 && chimeCount === 0);

root.chimeOn = true;
reset(); S.fireChime(2 * 60);
check("quiet 02:00 -> nothing, no chimed()", calls.length === 0 && chimeCount === 0);

reset(); S.fireChime(7 * 60);
check("07:00 (DND end) -> audible", calls.length === 2 && chimeCount === 1);
reset(); S.fireChime(23 * 60);
check("23:00 (DND start) -> silent", calls.length === 0 && chimeCount === 0);

// ------------------------------------------- one chime per wall-clock hour
// Simulate a bar tick storm: five ticks all inside the chime window of the
// same hour.
root.chimeOn = true; root.dndStartMin = 1380; root.dndEndMin = 420;
root.lastFiredHour = "";
reset();
const hourDate = new Date(2026, 10, 27, 9, 0, 3);
for (let i = 0; i < 5; i++) {
  if (S.isChimeTick(hourDate)) {
    const key = S.hourKey(hourDate);
    if (key !== root.lastFiredHour) {
      root.lastFiredHour = key;
      S.fireChime(hourDate.getHours() * 60);
    }
  }
}
check("five ticks inside 09:0x -> exactly one chime", chimeCount === 1, chimeCount);
check("...and exactly one paplay+notify pair", calls.length === 2, calls.length);

// The chime window itself.
check("09:00:00 is a chime tick", S.isChimeTick(new Date(2026, 10, 27, 9, 0, 0)) === true);
check("09:00:57 is a chime tick (still minute 0)",
      S.isChimeTick(new Date(2026, 10, 27, 9, 0, 57)) === true);
check("09:01:02 is a chime tick (late tick tolerated)",
      S.isChimeTick(new Date(2026, 10, 27, 9, 1, 2)) === true);
check("09:01:03 is not a chime tick",
      S.isChimeTick(new Date(2026, 10, 27, 9, 1, 3)) === false);
check("09:02:00 is not a chime tick",
      S.isChimeTick(new Date(2026, 10, 27, 9, 2, 0)) === false);

// The 5 Dec 21:00 bug: a package upgrade reloaded the shell at 21:00:12, the
// new service had an empty lastFiredHour, and its first tick landed at
// 21:00:57 (a coarse timer fires up to 5% early) — minute 0 again, so it
// announced 21:00 twice. A reloaded service must read the hour back from disk.
reset();
S.loadState('{"enabled":true,"dndStart":"23:00","dndEnd":"07:00","lastChimedHour":"2026-11-5-21"}');
check("loadState restores the claimed hour",
      root.lastFiredHour === "2026-11-5-21", root.lastFiredHour);
const reloadTick = new Date(2026, 11, 5, 21, 0, 57);
check("reloaded service still sees 21:00:57 as a tick", S.isChimeTick(reloadTick) === true);
check("...but the hour key matches, so it stays quiet",
      S.hourKey(reloadTick) === root.lastFiredHour);
reset();
if (S.isChimeTick(reloadTick) && S.hourKey(reloadTick) !== root.lastFiredHour)
  S.fireChime(reloadTick.getHours() * 60);
check("=> no second chime after a reload mid-hour", chimeCount === 0 && calls.length === 0);

// Next hour is a new key, so it rings again.
reset();
const nextHour = new Date(2026, 10, 27, 10, 0, 2);
const k2 = S.hourKey(nextHour);
check("10:00 is a fresh hour key", k2 !== root.lastFiredHour);
if (S.isChimeTick(nextHour) && k2 !== root.lastFiredHour) { root.lastFiredHour = k2; S.fireChime(600); }
check("10:00 rings again", chimeCount === 1);

// A skipped hour (sleep) must not catch up: the key is marked, nothing fires.
reset();
const wake = new Date(2026, 10, 27, 14, 26, 0);
check("waking at :26 is not a chime tick", S.isChimeTick(wake) === false);

// ----------------------------------------------------------- state write
root.chimeOn = false; root.dndStartMin = 1380; root.dndEndMin = 420;
reset(); S.saveState();
const saved = JSON.parse(stateWrites[0]);
check("saveState writes enabled/dndStart/dndEnd/lastChimedHour",
      Object.keys(saved).sort().join(",") === "dndEnd,dndStart,enabled,lastChimedHour",
      Object.keys(saved).join(","));
check("saveState drops the legacy alarms key", !("alarms" in saved));

reset();
S.setEnabled(true);
check("setEnabled(true) flips and persists", root.chimeOn === true && stateWrites.length === 1);

reset();
S.shiftDndStart(-15);
check("shiftDndStart(-15) moves the window and persists",
      root.dndStartMin === 1365 && stateWrites.length === 1, root.dndStartMin);
root.dndStartMin = 0;
reset(); S.shiftDndStart(-15);
check("shifting below zero wraps to 23:45", root.dndStartMin === 1425, root.dndStartMin);

// --------------------------------------------------------- fire verdicts
// The same gates, now reporting *why* they stayed quiet — this is what the IPC
// ring() returns to a script.
root.chimeOn = true; root.dndStartMin = 1380; root.dndEndMin = 420;
check("fireChime 09:00 reports ok", S.fireChime(9 * 60) === "ok");
root.chimeOn = false;
check("fireChime reports off when switched off", S.fireChime(9 * 60) === "off");
root.chimeOn = true;
check("fireChime reports dnd inside the quiet window", S.fireChime(2 * 60) === "dnd");

// ------------------------------------------------------------- IPC surface
check("parseStrict accepts 23:00", S.parseStrict("23:00") === 1380);
check("parseStrict accepts 7:05", S.parseStrict("7:05") === 425, S.parseStrict("7:05"));
check("parseStrict rejects 24:00 / 07:60 / 0750 / junk",
      S.parseStrict("24:00") === -1 && S.parseStrict("07:60") === -1
      && S.parseStrict("0750") === -1 && S.parseStrict("garbage") === -1
      && S.parseStrict(undefined) === -1);

reset();
const setOk = S.setDnd("21:30", "06:45");
check("setDnd writes the window and echoes it", setOk === "21:30 06:45", setOk);
check("setDnd persists through saveState", stateWrites.length === 1
      && JSON.parse(stateWrites[0]).dndStart === "21:30", stateWrites[0]);
check("setDnd moved the properties", root.dndStartMin === 1290 && root.dndEndMin === 405);

reset();
const setBad = S.setDnd("21:30", "7am");
check("setDnd rejects a bad time", setBad === "bad-time", setBad);
check("setDnd writes nothing when it rejects",
      stateWrites.length === 0 && root.dndStartMin === 1290 && root.dndEndMin === 405);

reset();
check("setDnd start === end is allowed (no quiet hours)",
      S.setDnd("00:00", "00:00") === "00:00 00:00" && root.inDnd(0) === false);

root.dndStartMin = 1380; root.dndEndMin = 420;

// statusJson and ringNow are clock-dependent: pin the clock at 02:15 first.
class FakeDate extends Date {
  constructor(...args) {
    if (args.length === 0) super(2026, 10, 27, 2, 15, 0, 0);
    else super(...args);
  }
  static now() { return new Date(2026, 10, 27, 2, 15, 0, 0).getTime() }
}
ctx.Date = FakeDate;

root.chimeOn = true; root.dndStartMin = 1380; root.dndEndMin = 420;
root.lastFiredHour = "2026-10-27-2";
const st = JSON.parse(S.statusJson());
check("status reports the switch", st.enabled === true);
check("status reports the window", st.dndStart === "23:00" && st.dndEnd === "07:00", st.dndStart + "-" + st.dndEnd);
check("status reports 02:15 as inside quiet hours", st.now === "02:15" && st.inDnd === true, st.now + "/" + st.inDnd);
check("status reports the last hour it rang", st.lastChimedHour === "2026-10-27-2");
check("status keys are stable", Object.keys(st).join(",")
      === "enabled,dndStart,dndEnd,inDnd,now,lastChimedHour", Object.keys(st).join(","));

// With the clock pinned at 02:15, ringNow must be muted by the window.
reset();
check("ringNow inside quiet hours returns dnd", S.ringNow() === "dnd");
check("...and stays silent", calls.length === 0 && chimeCount === 0);
root.chimeOn = false;
check("ringNow when switched off returns off", S.ringNow() === "off");
root.chimeOn = true; root.dndStartMin = 0; root.dndEndMin = 0;   // no quiet hours
reset();
check("ringNow with no quiet hours rings", S.ringNow() === "ok" && chimeCount === 1);
check("ringNow does not consume the hourly dedupe key", root.lastFiredHour === "2026-10-27-2");

// ------------------------------------------------- timer alignment maths
const now = new Date(2026, 10, 27, 9, 47, 13, 400);
const ms = S.msToNextMinute.call ? S.msToNextMinute() : 0;
check("msToNextMinute is positive and under 61s", ms > 0 && ms <= 61000, ms);

// ---------------------------------------- structural: one instance only
function countTimers(src) {
  return (src.match(/\bTimer\s*\{/g) || []).length;
}
check("Service.qml owns the repeating tick timer", /id:\s*tickTimer[\s\S]{0,200}?repeat:\s*true/.test(serviceSrc));
// Qt 6.12's QML Timer has no timerType property (qqmltimer_p.h declares only
// interval/running/repeat/triggeredOnStart), and assigning it is a hard load
// error that takes the whole service down. Pin its absence, not its presence.
check("the tick timer does not set timerType — Qt 6.12's QML Timer lacks it",
      !/timerType\s*:/.test(serviceSrc));
// Comments are stripped first: prose may legitimately mention `Color.bar.active`.
const widgetCode = widgetSrc.split("\n").map(l => l.replace(/\/\/.*$/, "")).join("\n");
check("a bare Style./Color. reference is impossible with an aliased qs.Commons import",
      !/(?<![.\w$])(Style|Color)\./.test(widgetCode));
check("the tick goes through isChimeTick(), not an inline minute test",
      /onTriggered[\s\S]{0,120}?root\.isChimeTick\(now\)/.test(serviceSrc));
check("the hour is claimed and persisted before every chime",
      /lastFiredHour = key[\s\S]{0,220}?root\.saveState\(\)[\s\S]{0,220}?root\.fireChime/.test(serviceSrc));
check("Service.qml owns playback", /"paplay"/.test(serviceSrc) && /"notify-send"/.test(serviceSrc));
check("Chime.qml no longer plays or notifies",
      !/"paplay"/.test(widgetSrc) && !/"notify-send"/.test(widgetSrc));
check("Chime.qml no longer schedules the minute tick",
      !/msToNextMinute/.test(widgetSrc) && !/tickTimer/.test(widgetSrc));
check("Chime.qml keeps only the flash timer + the service probe",
      countTimers(widgetSrc) === 2, countTimers(widgetSrc));
check("widget reaches the service through the scoped lookup",
      /serviceFor\(root\.moduleName\)/.test(widgetSrc));
check("widget never writes the state file itself",
      !/saveState|stateFile|FileView/.test(widgetSrc));

// ------------------------------------------------------ flash pulse shape
// The flash used to be one flat 3 s tint; it was reported as "I didn't notice
// it". It is now three on/off pulses, so the sequence itself is worth pinning.
vm.runInContext("this.flashActive = " + grab(widgetSrc, "flashActive") + ";", ctx);
const seq = [];
for (let t = 6; t >= 0; t--) seq.push(ctx.flashActive(t) ? "1" : "0");
check("six phases are three pulses then stop", seq.join("") === "1010100", seq.join(""));
check("the sequence ends dark, so the icon cannot stay lit", seq[seq.length - 1] === "0");
check("pulses are 500 ms apart, i.e. 1 Hz — no photosensitivity risk",
      /interval:\s*500/.test(widgetSrc));
check("the pulse is re-armed by the service signal",
      /function onChimed\(\)[\s\S]{0,200}?flashTicks = root\.flashPhases/.test(widgetSrc));
check("the timer runs off a binding, never start()/stop()",
      /running:\s*root\.flashTicks > 0/.test(widgetSrc)
      && !/flashTimer\.(start|stop|restart)\(/.test(widgetSrc));

// ----------------------------------------------------------- IPC structure
// One handler, in the singleton, on a target of its own: two handlers on one
// target and the loser is whichever registers second, with no warning.
const serviceTargets = [...serviceSrc.matchAll(/ipcTarget:\s*"([^"]+)"/g)].map(m => m[1]);
const widgetTargets = [...widgetSrc.matchAll(/ipcTarget:\s*"([^"]+)"/g)].map(m => m[1]);
check("the service declares exactly one IPC target", serviceTargets.length === 1, serviceTargets.join(","));
check("the handler binds to it", /ShellIpc\s*\{[\s\S]{0,200}?target:\s*root\.ipcTarget/.test(serviceSrc));
check("its target is namespaced under the plugin id",
      serviceTargets[0] === "com.github.kongzong.hourly-chime.service", serviceTargets[0]);
check("the widget's panel keeps the bare plugin id", widgetTargets[0] === "com.github.kongzong.hourly-chime", widgetTargets[0]);
check("the two targets can never collide", serviceTargets[0] !== widgetTargets[0]);
check("the widget adds no second IPC handler", !/ShellIpc\s*\{/.test(widgetSrc));
check("No 'on' handler: QML reserves the on-prefix for signal handlers",
      !/\bfunction on\s*\(/.test(serviceSrc) && !/\bfunction on[A-Z]/.test(serviceSrc));

const ipcNames = [...serviceSrc.slice(serviceSrc.indexOf("ShellIpc {")).matchAll(/function\s+(\w+)\s*\(/g)].map(m => m[1]);
check("IPC exposes ping/status/isOn/enable/disable/toggle/setDnd/ring",
      ipcNames.join(",") === "ping,status,isOn,enable,disable,toggle,setDnd,ring", ipcNames.join(","));
// IpcRegistry.call() matches the argument count exactly, so a default parameter
// would make the method unreachable over the socket.
check("IPC methods take no default parameters", !/function\s+\w+\([^)]*=[^)]*\)/.test(serviceSrc.slice(serviceSrc.indexOf("ShellIpc {"))));

// manifest contract
check("manifest declares the service kind", manifest.kinds.indexOf("service") !== -1);
check("manifest still declares bar-widget", manifest.kinds.indexOf("bar-widget") !== -1);
check("manifest points service at Service.qml", manifest.entryPoints.service === "Service.qml");
check("manifest points barWidget at Chime.qml", manifest.entryPoints.barWidget === "Chime.qml");
check("Service.qml exists", fs.existsSync(path.join(DIR, "Service.qml")));

console.log("\n" + (fail === 0 ? "ALL " + pass + " PASS" : fail + " FAILED / " + (pass + fail)));
process.exit(fail ? 1 : 0);
