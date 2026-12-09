(function () {
  "use strict";
  const COURSES = ["DL", "English", "DIT", "History", "Science", "Math", "PE", "Band", "Art", "Creative Writing", "Spanish", "Chorus"];
  const BLOCKS = ["A", "B", "C", "D", "E", "F", "G", "H"];
  const ELECTIVES = ["Band", "Art", "Creative Writing", "Spanish", "Chorus"];
  const BLOCKED_COURSES = new Set(["DL", "DIT", "History", "Math", "Art"]);
  const WEEK = {
    1: [["A","09:00","09:48"],["B","09:53","10:41"],["C","10:46","11:34"],["L","11:34","12:14"],["D","12:14","13:02"],["F","13:07","13:55"],["I-short","13:55","14:09"],["G","14:09","14:57"],["H","15:02","15:50"]],
    2: [["TM","09:00","09:48"],["B","09:53","10:41"],["D","10:46","11:34"],["L","11:34","12:14"],["E","12:14","13:02"],["F","13:07","13:55"],["I-short","13:55","14:09"],["G","14:09","14:57"],["H","15:02","15:50"]],
    3: [["A","09:00","09:48"],["B","09:53","10:41"],["C","10:46","11:34"],["L","11:34","12:14"],["E","12:14","13:02"],["F","13:07","13:55"],["I-short","13:55","14:09"],["G","14:09","14:57"],["I","15:02","15:50"]],
    4: [["A","09:00","09:48"],["I","09:53","10:41"],["C","10:46","11:34"],["L","11:34","12:14"],["D","12:14","13:02"],["E","13:07","13:55"],["I-short","13:55","14:09"],["F","14:09","14:57"],["H","15:02","15:50"]],
    5: [["A","09:00","09:48"],["B","09:53","10:41"],["C","10:46","11:34"],["L","11:34","12:14"],["D","12:14","13:02"],["E","13:07","13:55"],["I-short","13:55","14:09"],["G","14:09","14:57"],["H","15:02","15:50"]]
  };
  function validateSchedule(schedule) {
    if (!schedule || typeof schedule !== "object" || !schedule.blocks || typeof schedule.blocks !== "object" || !Array.isArray(schedule.electives)) return { valid: false, error: "Choose a class for every block and select your electives." };
    for (const block of BLOCKS) if (!COURSES.includes(schedule.blocks[block])) return { valid: false, error: "Choose a valid class for block " + block + "." };
    if (Object.keys(schedule.blocks).some(key => !BLOCKS.includes(key))) return { valid: false, error: "The schedule contains an unknown block." };
    const selectedCourses = BLOCKS.map(block => schedule.blocks[block]);
    if (new Set(selectedCourses).size !== selectedCourses.length) return { valid: false, error: "Each class can only be selected once across Blocks A–H." };
    const selectedElectives = selectedCourses.filter(course => ELECTIVES.includes(course));
    const required = selectedCourses.includes("DL") ? 1 : 2;
    if (selectedElectives.length !== required) return { valid: false, error: selectedCourses.includes("DL") ? "Because you take DL, choose exactly 1 elective (Band, Art, Creative Writing, Spanish, or Chorus) in a block." : "Choose exactly 2 electives (Band, Art, Creative Writing, Spanish, or Chorus) in your blocks." };
    return { valid: true };
  }
  function getCurrentPeriod(date, timeZone, schedule) {
    const parts = new Intl.DateTimeFormat("en-US", { timeZone: timeZone || "America/New_York", weekday: "short", hour: "2-digit", minute: "2-digit", hourCycle: "h23" }).formatToParts(date || new Date());
    const get = type => parts.find(part => part.type === type)?.value;
    const day = ({Mon:1,Tue:2,Wed:3,Thu:4,Fri:5})[get("weekday")];
    if (!day) return { type: "free", label: "Outside school hours", block: null };
    const minute = Number(get("hour")) * 60 + Number(get("minute"));
    if (minute < 540 || minute >= 950) return { type: "free", label: "Outside school hours", block: null };
    for (const [block,start,end] of WEEK[day]) {
      const [sh,sm] = start.split(":").map(Number), [eh,em] = end.split(":").map(Number);
      if (minute >= sh*60+sm && minute < eh*60+em) {
        if (block === "L") return { type: "free", label: "Lunch", block: "L" };
        if (block === "TM") return { type: "free", label: "Town Meeting", block: "TM" };
        if (block === "I" || block === "I-short") return { type: "free", label: "I block", block: block };
        const course = schedule && schedule.blocks ? schedule.blocks[block] : null;
        if (!course) return { type: "unconfigured", label: "Set up your class schedule", block: block };
        return { type: BLOCKED_COURSES.has(course) ? "blocked" : "allowed", label: course, block: block, start: start, end: end };
      }
    }
    return { type: "free", label: "Passing period", block: null };
  }
  function getStatus(schedule, date, timeZone) {
    const validation = validateSchedule(schedule);
    if (!validation.valid) return { type: "unconfigured", label: "Set up your class schedule", block: null };
    return getCurrentPeriod(date, timeZone, schedule);
  }
  window.HBUClassSchedule = Object.freeze({ COURSES, BLOCKS, ELECTIVES, BLOCKED_COURSES, WEEK, validateSchedule, getCurrentPeriod, getStatus });
})();