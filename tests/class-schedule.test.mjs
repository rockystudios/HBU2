import test from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import vm from "node:vm";
const source = fs.readFileSync(new URL("../js/class-schedule.js", import.meta.url), "utf8");
const context = { window: {}, Intl, Date, Set, Object, Array, Number };
vm.runInNewContext(source, context);
const api = context.window.HBUClassSchedule;
const blockedBlocks = { A:"DL",B:"English",C:"DIT",D:"History",E:"Science",F:"Math",G:"PE",H:"Band" };
const validDL = { blocks: blockedBlocks, electives:["Creative Writing"] };
const validNoDL = { blocks:{...blockedBlocks,A:"English"}, electives:["Band","Creative Writing"] };
const at = (day, hour, minute) => new Date("2026-12-" + String(day).padStart(2,"0") + "T" + String(hour).padStart(2,"0") + ":" + String(minute).padStart(2,"0") + ":00-05:00");
test("DL students choose exactly one elective", () => {
  assert.equal(api.validateSchedule(validDL).valid, true);
  assert.equal(api.validateSchedule({...validDL,electives:["Band","Art"]}).valid, false);
});
test("students without DL choose exactly two electives", () => {
  assert.equal(api.validateSchedule(validNoDL).valid, true);
  assert.equal(api.validateSchedule({...validNoDL,electives:["Band"]}).valid, false);
});
test("the blocked course set is exact", () => assert.deepEqual([...api.BLOCKED_COURSES].sort(), ["Art","DIT","DL","History","Math"]));
test("lunch, passing periods, TM, and both I blocks remain free", () => {
  const allMath = { blocks:Object.fromEntries(api.BLOCKS.map(block => [block,"Math"])), electives:["Band","Creative Writing"] };
  assert.equal(api.getStatus(allMath,at(8,11,40)).type,"free");
  assert.equal(api.getStatus(allMath,at(8,9,50)).type,"free");
  assert.equal(api.getStatus(allMath,at(8,14,0)).type,"free");
  assert.equal(api.getStatus(allMath,at(8,9,20)).type,"free");
  assert.equal(api.getStatus(allMath,at(9,15,20)).type,"free");
  assert.equal(api.getStatus(allMath,at(10,10,0)).type,"free");
});
test("blocked classes apply only during their class block", () => {
  const schedule = { blocks:Object.fromEntries(api.BLOCKS.map(block => [block,"Math"])), electives:["Band","Creative Writing"] };
  assert.equal(api.getStatus(schedule,at(7,9,15)).type,"blocked");
  assert.equal(api.getStatus(schedule,at(7,9,50)).type,"free");
});