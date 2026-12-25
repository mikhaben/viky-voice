import { startApproval } from "../../shared/approval";
import { startCopyButtons } from "../../shared/copy";
import { find, reducedMotion } from "../../shared/dom";
import { startDownloads } from "../../shared/download";
import { currentLook, lookInks, onLookChange, startLookPicker, type Look } from "../../shared/look";
import { progress, showSaid, showText, wordCount, type Line } from "../../shared/speech";
import type { Ink, InkSet, Pose } from "../../viky/motion";
import { startOrbs } from "../../viky/orbs";
import { startMeeting } from "./meeting";
import { startRope } from "./rope";
import { startVoiceBars } from "./voice-bars";

const HERO: Line = {
  said: "running uh ten minutes late grab us a table by the window",
  typed: "Running ten minutes late. Grab us a table by the window.",
};
const TALK = 3.8;
const WORK = 1.4;
const TYPE = 1.5;
const HOLD = 2.4;
const GREEN_MILLISECONDS = 2500;

const THREAD_INKS: Partial<Record<Look["style"], Record<Look["mode"], Ink>>> = {
  herbarium: {
    light: { deep: "#0c3324", body: "#2a7a55", pale: "#93d3ab" },
    dark: { deep: "#1f5a40", body: "#7cc79a", pale: "#d4f0dc" },
  },
  carbon: {
    light: { deep: "#0e2c58", body: "#2a66b4", pale: "#9cc6f7" },
    dark: { deep: "#24508c", body: "#6fa8f0", pale: "#cfe3ff" },
  },
  quince: {
    light: { deep: "#571329", body: "#b02a52", pale: "#f2a3ae" },
    dark: { deep: "#8a1f45", body: "#f0688c", pale: "#ffc9d2" },
  },
};
const SUPPORT_INKS: Record<Look["mode"], Ink> = {
  light: { deep: "#b86a00", body: "#ffc21a", pale: "#fff0a8" },
  dark: { deep: "#c47a08", body: "#ffd040", pale: "#fff6c9" },
};
function threadInks(canvas: HTMLCanvasElement): InkSet {
  const look = currentLook();
  const inks = lookInks(look);
  if (canvas.closest(".support")) return { ...inks, idle: SUPPORT_INKS[look.mode] };
  return { ...inks, recording: THREAD_INKS[look.style]?.[look.mode] ?? inks.recording };
}

const still = reducedMotion();
const orbs = startOrbs(threadInks);
const rope = startRope(still);
const bars = startVoiceBars(still);
const meeting = startMeeting(still);
const said = find("#said");
const typed = find("#typed");

const showWorkingColor = () =>
  document.documentElement.style.setProperty("--working", lookInks(currentLook()).processing.body);
showWorkingColor();
onLookChange(() => {
  orbs.recolor();
  showWorkingColor();
});

let time = still ? TALK + WORK + TYPE : 0.35;
let last = performance.now();
let ready = false;

function layout() {
  const { thickness, voice, score } = rope.layout();
  bars.layout(voice.w, voice.h, thickness);
  meeting.layout(score.w, score.h, thickness);
}

function frame(now: number) {
  const elapsed = Math.min(0.1, (now - last) / 1000);
  last = now;
  if (!still) time = (time + elapsed) % (TALK + WORK + TYPE + HOLD);
  const pose: Pose = time < TALK ? "recording" : time < TALK + WORK ? "processing" : "idle";
  showSaid(said, HERO, Math.ceil(progress(time, 0.2, TALK - 0.3) * wordCount(HERO)));
  const letters = Math.round(progress(time, TALK + WORK, TALK + WORK + TYPE) * HERO.typed.length);
  showText(typed, HERO.typed.slice(0, letters));
  if (ready) {
    if (scrollY < innerHeight) bars.draw(now / 1000, elapsed, pose);
    meeting.draw(now / 1000, elapsed);
    rope.draw(elapsed);
  }
  requestAnimationFrame(frame);
}

startLookPicker();
startApproval();
startCopyButtons();
startDownloads((button, done) => {
  const orb = find<HTMLCanvasElement>("canvas", button);
  button.classList.add("busy");
  orbs.pose(orb, "processing");
  setTimeout(() => {
    done();
    button.classList.remove("busy");
    orbs.pose(orb, "recording");
  }, GREEN_MILLISECONDS);
});
requestAnimationFrame(frame);
void document.fonts.ready.then(() => {
  new ResizeObserver(layout).observe(find("main"));
  layout();
  ready = true;
});
