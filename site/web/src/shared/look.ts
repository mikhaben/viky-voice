import inks from "../viky/inks.json";
import type { InkSet } from "../viky/motion";
import { find, findAll, press, reducedMotion } from "./dom";

export type Style = keyof typeof inks;
export interface Look {
  style: Style;
  mode: "light" | "dark";
}

const STORAGE_KEY = "viky-look";
const root = document.documentElement;
const isStyle = (value: string | undefined): value is Style => value !== undefined && value in inks;

export function currentLook(): Look {
  const { style, mode } = root.dataset;
  return { style: isStyle(style) ? style : "lilac", mode: mode === "dark" ? "dark" : "light" };
}
export const lookInks = ({ style, mode }: Look): InkSet => inks[style][mode];

export function onLookChange(listener: () => void) {
  root.addEventListener("lookchange", listener);
}

function showPressed() {
  const { style, mode } = currentLook();
  const styles = findAll("[data-look]");
  const lamps = findAll("[data-lamp]");
  press(
    styles,
    styles.find((button) => button.dataset["look"] === style),
  );
  press(
    lamps,
    lamps.find((button) => button.dataset["lamp"] === mode),
  );
  for (const button of styles) button.dataset["hue"] = `${button.dataset["look"]}-${mode}`;
}

function apply(look: Look) {
  root.dataset["style"] = look.style;
  root.dataset["mode"] = look.mode;
  try {
    localStorage.setItem(STORAGE_KEY, JSON.stringify(look));
  } catch (error) {
    console.warn("The browser did not save the chosen colors", error);
  }
  showPressed();
  root.dispatchEvent(new Event("lookchange"));
}

function reveal(look: Look, from: HTMLElement) {
  const now = currentLook();
  if (now.style === look.style && now.mode === look.mode) return;
  if (!("startViewTransition" in document) || reducedMotion()) {
    apply(look);
    return;
  }
  const box = from.getBoundingClientRect();
  const x = box.x + box.width / 2;
  const y = box.y + box.height / 2;
  const radius = Math.hypot(Math.max(x, innerWidth - x), Math.max(y, innerHeight - y));
  root.classList.add("swapping");
  const transition = document.startViewTransition(() => apply(look));
  transition.ready
    .then(() =>
      root.animate(
        { clipPath: [`circle(0 at ${x}px ${y}px)`, `circle(${radius}px at ${x}px ${y}px)`] },
        { duration: 620, easing: "cubic-bezier(.45,0,.2,1)", pseudoElement: "::view-transition-new(root)" },
      ),
    )
    .catch((error: unknown) => console.warn("The color change was not animated", error));
  void transition.finished.finally(() => root.classList.remove("swapping"));
}

export function startLookPicker() {
  const picker = find(".look");
  const opener = find(".open-look", picker);
  const panel = find(".looks", picker);
  const open = (shown: boolean) => {
    panel.hidden = !shown;
    opener.setAttribute("aria-expanded", String(shown));
  };
  opener.addEventListener("click", () => open(panel.hasAttribute("hidden")));
  document.addEventListener("click", (event) => {
    if (event.target instanceof Node && !picker.contains(event.target)) open(false);
  });
  document.addEventListener("keydown", (event) => {
    if (event.key !== "Escape" || panel.hidden) return;
    open(false);
    opener.focus();
  });
  for (const button of findAll("[data-look]", picker)) {
    button.addEventListener("click", () => {
      const style = button.dataset["look"];
      if (isStyle(style)) reveal({ ...currentLook(), style }, button);
    });
  }
  for (const button of findAll("[data-lamp]", picker)) {
    button.addEventListener("click", () =>
      reveal({ ...currentLook(), mode: button.dataset["lamp"] === "dark" ? "dark" : "light" }, button),
    );
  }
  showPressed();
}
