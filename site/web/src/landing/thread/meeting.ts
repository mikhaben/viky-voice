import { find } from "../../shared/dom";

export const LANES = [0.18, 0.5, 0.82] as const;
const SPEAKERS = [
  { name: "You", id: "you", ink: "var(--thread)" },
  { name: "Nina", id: "nina", ink: "var(--second)" },
  { name: "Omar", id: "omar", ink: "var(--third)" },
] as const;
const CALL = [
  { who: 0, from: 0, to: 3.1, say: "Two things today: the launch date and the new page." },
  { who: 1, from: 3.5, to: 6.3, say: "The page is ready. I only need the final screenshots." },
  { who: 2, from: 6.7, to: 9.9, say: "You’ll have them by Wednesday. Can we launch on the ninth?" },
  { who: 0, from: 10.3, to: 13.2, say: "The ninth works. Nina, please tell support." },
] as const;
const CALL_SECONDS = 13.2;
const { abs, cos, exp, floor, sin } = Math;

interface Bar {
  path: SVGPathElement;
  turn: number;
  index: number;
  at: number;
  x: number;
  y: number;
  size: number;
}

export function startMeeting(still: boolean) {
  const lanes = find<SVGSVGElement>("#lanes");
  const bursts = find("#bursts");
  const quote = find("#quote");
  const notes = find("#notes");
  let bars: Bar[] = [];
  let reach = 0;
  let played = still ? Infinity : -1;
  let replay: { turn: number; at: number } | null = null;
  let quoted = -1;

  const show = (turn: number) => {
    const spoken = CALL[turn];
    if (!spoken || quoted === turn) return;
    quoted = turn;
    const speaker = SPEAKERS[spoken.who];
    const name = document.createElement("b");
    name.className = speaker.id;
    name.textContent = speaker.name;
    quote.replaceChildren(name, spoken.say);
  };
  show(still ? 3 : 0);

  const buttons = CALL.map(({ who, from, say }, turn) => {
    const button = document.createElement("button");
    button.type = "button";
    button.setAttribute("aria-label", `${SPEAKERS[who].name}: ${say}`);
    button.addEventListener("click", () => {
      played = Math.max(played, CALL_SECONDS);
      replay = still ? null : { turn, at: from };
      show(turn);
    });
    return button;
  });
  bursts.replaceChildren(...buttons);

  new IntersectionObserver(
    ([entry]) => {
      if (entry?.isIntersecting && played < 0) played = 0;
    },
    { threshold: 0.6 },
  ).observe(find(".score"));

  return {
    layout(w: number, h: number, thickness: number) {
      const narrow = w < 500;
      const left = w * (narrow ? 0.15 : 0.09);
      const xAt = (seconds: number) => left + ((w * 0.86 - left) * seconds) / CALL_SECONDS;
      const gap = thickness * 1.55;
      const draw = (commands: string, ink: string) => {
        const path = document.createElementNS("http://www.w3.org/2000/svg", "path");
        path.setAttribute("d", commands);
        path.style.stroke = ink;
        return path;
      };
      bars = [];
      const ropes = SPEAKERS.map(({ ink }, lane) => {
        const y = h * (LANES[lane] ?? 0);
        let at = lane ? 0 : narrow ? 14 : 28;
        let commands = "";
        CALL.forEach(({ who, from, to }, turn) => {
          if (who !== lane) return;
          const start = xAt(from);
          const count = floor((xAt(to) - start) / gap) + 1;
          commands += `M${at} ${y}H${(start - gap).toFixed(1)}`;
          for (let index = 0; index < count; index++)
            bars.push({
              path: draw("", ink),
              turn,
              index,
              at: from + ((to - from) * index) / count,
              x: start + index * gap,
              y,
              size: 0,
            });
          at = start + count * gap;
        });
        commands +=
          lane === 1
            ? `M${at} ${y}H${w}`
            : `M${at} ${y}H${w * 0.88}C${w * 0.95} ${y} ${w * 0.93} ${h / 2} ${w} ${h / 2}`;
        return draw(commands, ink);
      });
      reach = h * 0.16 - thickness / 2;
      lanes.setAttribute("viewBox", `0 0 ${w} ${h}`);
      lanes.style.strokeWidth = String(thickness);
      lanes.replaceChildren(...ropes.reverse(), ...bars.map(({ path }) => path));
      CALL.forEach(({ who, from, to }, turn) => {
        const button = buttons[turn];
        if (!button) return;
        button.style.left = `${xAt(from) - thickness}px`;
        button.style.width = `${xAt(to) - xAt(from) + thickness}px`;
        button.style.top = `${h * LANES[who] - h * 0.16}px`;
        button.style.height = `${h * 0.32}px`;
      });
    },
    draw(seconds: number, elapsed: number) {
      if (replay) {
        replay.at += elapsed;
        if (replay.at > (CALL[replay.turn]?.to ?? 0)) replay = null;
      } else if (played >= 0) played += elapsed;
      const now = replay ? replay.at : played;
      const active = replay ? replay.turn : CALL.findIndex(({ from, to }) => played >= from && played < to + 0.4);
      show(active);
      notes.classList.toggle("in", played > CALL_SECONDS + 0.7);
      for (const bar of bars) {
        const heard = played >= bar.at;
        const speaking = active === bar.turn && now >= bar.at - 0.1 && now - bar.at < 1.1;
        const resting = 0.22 + 0.78 * abs(sin(bar.index * 1.7 + bar.turn * 2.1) * cos(bar.index * 0.63 + bar.turn));
        const target = !heard
          ? 0
          : speaking && !still
            ? 0.35 + 0.65 * abs(sin(seconds * 9 + bar.index * 1.9))
            : resting;
        bar.size += (target - bar.size) * (still ? 1 : 1 - exp(-elapsed * 11));
        const half = bar.size * reach;
        bar.path.setAttribute(
          "d",
          `M${bar.x.toFixed(1)} ${(bar.y - half).toFixed(1)}V${(bar.y + half + 0.01).toFixed(2)}`,
        );
        bar.path.style.opacity = String(replay ? (bar.turn === replay.turn ? 1 : 0.3) : heard ? 1 : 0.35);
      }
    },
  };
}
