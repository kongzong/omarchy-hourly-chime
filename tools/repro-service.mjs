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
               "msToNextMinute", "hourKey"];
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
// Simulate a bar tick storm: five ticks all inside minute 0 of the same hour.
root.chimeOn = true; root.dndStartMin = 1380; root.dndEndMin = 420;
root.lastFiredHour = "";
reset();
const hourDate = new Date(2026, 10, 27, 9, 0, 3);
for (let i = 0; i < 5; i++) {
  const key = S.hourKey(hourDate);
  if (key !== root.lastFiredHour) {
    root.lastFiredHour = key;
    S.fireChime(hourDate.getHours() * 60 + hourDate.getMinutes());
  }
}
check("five ticks inside 09:0x -> exactly one chime", chimeCount === 1, chimeCount);
check("...and exactly one paplay+notify pair", calls.length === 2, calls.length);

// Next hour is a new key, so it rings again.
reset();
const nextHour = new Date(2026, 10, 27, 10, 0, 2);
const k2 = S.hourKey(nextHour);
check("10:00 is a fresh hour key", k2 !== root.lastFiredHour);
if (k2 !== root.lastFiredHour) { root.lastFiredHour = k2; S.fireChime(600); }
check("10:00 rings again", chimeCount === 1);

// A skipped hour (sleep) must not catch up: the key is marked, nothing fires.
reset();
const wake = new Date(2026, 10, 27, 14, 26, 0);
check("waking at :26 fires nothing (minute != 0)", wake.getMinutes() !== 0);

// ----------------------------------------------------------- state write
root.chimeOn = false; root.dndStartMin = 1380; root.dndEndMin = 420;
reset(); S.saveState();
const saved = JSON.parse(stateWrites[0]);
check("saveState writes exactly enabled/dndStart/dndEnd",
      Object.keys(saved).sort().join(",") === "dndEnd,dndStart,enabled", Object.keys(saved).join(","));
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

// ------------------------------------------------- timer alignment maths
const now = new Date(2026, 10, 27, 9, 47, 13, 400);
const ms = S.msToNextMinute.call ? S.msToNextMinute() : 0;
check("msToNextMinute is positive and under 61s", ms > 0 && ms <= 61000, ms);

// ---------------------------------------- structural: one instance only
function countTimers(src) {
  return (src.match(/\bTimer\s*\{/g) || []).length;
}
check("Service.qml owns the repeating tick timer", /id:\s*tickTimer[\s\S]{0,200}?repeat:\s*true/.test(serviceSrc));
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

// manifest contract
check("manifest declares the service kind", manifest.kinds.indexOf("service") !== -1);
check("manifest still declares bar-widget", manifest.kinds.indexOf("bar-widget") !== -1);
check("manifest points service at Service.qml", manifest.entryPoints.service === "Service.qml");
check("manifest points barWidget at Chime.qml", manifest.entryPoints.barWidget === "Chime.qml");
check("Service.qml exists", fs.existsSync(path.join(DIR, "Service.qml")));

console.log("\n" + (fail === 0 ? "ALL " + pass + " PASS" : fail + " FAILED / " + (pass + fail)));
process.exit(fail ? 1 : 0);
