import test from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import vm from "node:vm";
const source = fs.readFileSync(new URL("../js/class-schedule.js", import.meta.url), "utf8");
const context = { window: {}, Intl, Date, Set, Object, Array, Number };
vm.runInNewContext(source, context);
const api = context.window.HBUClassSchedule;
const blockedBlocks = { A:"DL",B:"English",C:"DIT",D:"History",E:"Science",F:"Math",G:"PE",H:"Band" };
const validDL = { blocks: blockedBlocks, electives:["Band"] };
const validNoDL = { blocks:{A:"English",B:"DIT",C:"History",D:"Science",E:"Math",F:"PE",G:"Band",H:"Creative Writing"}, electives:["Band","Creative Writing"] };
const uniqueBlockedSchedule = { blocks:{A:"Math",B:"English",C:"DIT",D:"History",E:"Science",F:"PE",G:"Band",H:"Creative Writing"}, electives:["Band","Creative Writing"] };
const at = (day, hour, minute) => new Date("2026-12-" + String(day).padStart(2,"0") + "T" + String(hour).padStart(2,"0") + ":" + String(minute).padStart(2,"0") + ":00-05:00");
test("DL students choose exactly one elective", () => {
  assert.equal(api.validateSchedule(validDL).valid, true);
  assert.equal(api.validateSchedule({...validDL,electives:[]}).valid, false);
});
test("students without DL choose exactly two electives", () => {
  assert.equal(api.validateSchedule(validNoDL).valid, true);
  assert.equal(api.validateSchedule({...validNoDL,electives:["Band"]}).valid, false);
  assert.equal(api.validateSchedule({...validNoDL,blocks:{...validNoDL.blocks,H:"Band"}}).valid, false, "duplicate classes must be rejected");
});
test("the blocked course set is exact", () => assert.deepEqual([...api.BLOCKED_COURSES].sort(), ["Art","DIT","DL","History","Math"]));
test("lunch, passing periods, TM, and both I blocks remain free", () => {
  const allMath = uniqueBlockedSchedule;
  assert.equal(api.getStatus(allMath,at(8,11,40)).type,"free");
  assert.equal(api.getStatus(allMath,at(8,9,50)).type,"free");
  assert.equal(api.getStatus(allMath,at(8,14,0)).type,"free");
  assert.equal(api.getStatus(allMath,at(8,9,20)).type,"free");
  assert.equal(api.getStatus(allMath,at(9,15,20)).type,"free");
  assert.equal(api.getStatus(allMath,at(10,10,0)).type,"free");
});
test("blocked classes apply only during their class block", () => {
  const schedule = uniqueBlockedSchedule;
  assert.equal(api.getStatus(schedule,at(7,9,15)).type,"blocked");
  assert.equal(api.getStatus(schedule,at(7,9,50)).type,"free");
});