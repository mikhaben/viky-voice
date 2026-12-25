import { startApproval } from "../../shared/approval";
import { startCopyButtons } from "../../shared/copy";
import { find, findAll, press, reducedMotion } from "../../shared/dom";
import { startDownloads } from "../../shared/download";
import { currentLook, lookInks, onLookChange, startLookPicker } from "../../shared/look";
import { progress, showSaid, showText, wordCount, type Line } from "../../shared/speech";
import type { Pose } from "../../viky/motion";
import { startOrbs } from "../../viky/orbs";

const SCENES = {
  mail: {
    said: "hi Nina um the contract looks good just move the start date to uh the fourteenth and we can sign on Friday",
    typed: "Hi Nina,\n\nThe contract looks good. Just move the start date to the 14th and we can sign on Friday.",
  },
  agent: {
    said: "when an upload fails retry it three times then show the error next to the file and um add a test for that",
    typed:
      "> When an upload fails, retry it three times. Then show the error next to the file, and add a test for that.",
  },
  chat: {
    said: "running uh ten minutes late grab us a table by the window",
    typed: "Running ten minutes late. Grab us a table by the window.",
  },
  translate: {
    said: "dile al equipo que eh los bocetos están listos y los enseñamos el jueves",
    typed: "Tell the team the mockups are ready and we’ll show them on Thursday.",
  },
} satisfies Record<string, Line>;
type Scene = keyof typeof SCENES;
const SCENE_ORDER = Object.keys(SCENES) as Scene[];

const REWRITES: Record<string, string> = {
  plain: "Tell Nina the mockups are ready and we show them Thursday at ten.",
  email: "Hi Nina,\n\nThe mockups are ready. We’ll show them on Thursday at 10:00.",
  spanish: "Dile a Nina que los bocetos están listos y que los mostramos el jueves a las diez.",
  task: "☐ Tell Nina the mockups are ready\n☐ Thursday 10:00, show the mockups",
};

const SECONDS_PER_WORD = 0.62;
const PAUSE_BETWEEN_SCENES = 2.4;
const RELEASED_AT = 0.6;

function lineAt(line: Line, t: number): { pose: Pose; words: number; typed: string } {
  return {
    pose: t < 0.06 ? "idle" : t < 0.6 ? "recording" : t < 0.69 ? "processing" : "idle",
    words: Math.ceil(progress(t, 0.08, 0.56) * wordCount(line)),
    typed: line.typed.slice(0, Math.round(progress(t, 0.68, 0.9) * line.typed.length)),
  };
}

function startDemo() {
  const still = reducedMotion();
  const orbs = startOrbs(() => lookInks(currentLook()));
  onLookChange(orbs.recolor);
  const orb = find<HTMLCanvasElement>(".hold canvas");
  const said = find("#said");
  const typed = find("#typed");
  const holdButton = find("#hold");
  const tabs = findAll("[data-scene]");
  let scene: Scene = "mail";
  let t = still ? 1 : 0;
  let held = false;
  let driven = still;
  let waited = 0;
  let visible = true;

  const show = (next: Scene) => {
    scene = next;
    t = still ? 1 : 0;
    waited = 0;
    press(
      tabs,
      tabs.find((tab) => tab.dataset["scene"] === next),
    );
    find(".try .win").classList.toggle("mono", next === "agent");
    for (const head of findAll(".head")) head.hidden = head.dataset["for"] !== next;
  };
  const advance = (elapsed: number) => {
    const step = elapsed / (wordCount(SCENES[scene]) * SECONDS_PER_WORD);
    if (driven) {
      if (held) t = Math.min(0.58, t + step);
      else if (t > 0 && t < 1) t = Math.min(1, Math.max(t, RELEASED_AT) + elapsed / 5);
    } else if (t < 1) t = Math.min(1, t + step);
    else if ((waited += elapsed) > PAUSE_BETWEEN_SCENES)
      show(SCENE_ORDER[(SCENE_ORDER.indexOf(scene) + 1) % SCENE_ORDER.length] ?? "mail");
  };
  const hold = () => {
    if (!driven || t >= RELEASED_AT || t === 0) t = 0.05;
    driven = held = true;
    holdButton.classList.add("on");
  };
  const release = () => {
    held = false;
    holdButton.classList.remove("on");
  };

  holdButton.addEventListener("pointerdown", (event) => {
    if (event.button === 0) hold();
  });
  holdButton.addEventListener("keydown", (event) => {
    if (event.key !== " " && event.key !== "Enter") return;
    event.preventDefault();
    if (!event.repeat) hold();
  });
  holdButton.addEventListener("keyup", release);
  holdButton.addEventListener("blur", release);
  holdButton.addEventListener("contextmenu", (event) => event.preventDefault());
  addEventListener("pointerup", release);
  addEventListener("pointercancel", release);
  for (const tab of tabs) {
    tab.addEventListener("click", () => {
      driven = still;
      show(tab.dataset["scene"] as Scene);
    });
  }
  new IntersectionObserver(([entry]) => (visible = entry?.isIntersecting ?? true)).observe(find(".try"));

  let last = performance.now();
  const frame = (now: number) => {
    const elapsed = Math.min(0.1, (now - last) / 1000);
    last = now;
    if (visible) {
      advance(elapsed);
      const line = SCENES[scene];
      const at = lineAt(line, t);
      orbs.pose(orb, at.pose);
      showSaid(said, line, at.words);
      showText(typed, at.typed);
    }
    requestAnimationFrame(frame);
  };
  show("mail");
  requestAnimationFrame(frame);
}

function startRewrites() {
  const result = find("#result");
  const buttons = findAll("[data-way]");
  const show = (way: string) => {
    result.textContent = REWRITES[way] ?? "";
    press(
      buttons,
      buttons.find((button) => button.dataset["way"] === way),
    );
    result.getAnimations().forEach((animation) => animation.cancel());
    if (!reducedMotion())
      result.animate([{ opacity: 0, transform: "perspective(900px) rotateY(-28deg)" }, {}], {
        duration: 420,
        easing: "cubic-bezier(.2,.8,.2,1)",
      });
  };
  for (const button of buttons) button.addEventListener("click", () => show(button.dataset["way"] ?? ""));
  show("email");
}

function startAgents() {
  const approval = startApproval();
  const buttons = findAll("[data-agent]");
  const show = (button: HTMLElement) => {
    press(buttons, button);
    find(".ask .who").replaceChildren(find<SVGElement>("svg", button).cloneNode(true));
    find(".ask strong b").textContent = button.dataset["agent"] ?? "";
    approval.reset();
  };
  for (const button of buttons) button.addEventListener("click", () => show(button));
  press(buttons, buttons[0]);
}

startLookPicker();
startDemo();
startRewrites();
startAgents();
startCopyButtons();
startDownloads((_, done) => done());
