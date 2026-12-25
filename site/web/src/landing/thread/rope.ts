import { find, findAll } from "../../shared/dom";
import { LANES } from "./meeting";

type Point = readonly [x: number, y: number];
interface Box {
  x: number;
  y: number;
  w: number;
  h: number;
  right: number;
  bottom: number;
  middleX: number;
  middleY: number;
}
interface Run {
  name: string;
  path: SVGPathElement;
  length: number;
  startsAt: number;
  endsAt: number;
  item?: HTMLElement;
  shownAt?: number;
}
type Section = readonly [name: string, points: Point[]];

export const NARROW = 860;
const SVG = "http://www.w3.org/2000/svg";
const { abs, cos, exp, sin, hypot, max, min, PI, pow } = Math;
const place = ([x, y]: Point) => `${x.toFixed(1)} ${y.toFixed(1)}`;

function boxOf(element: Element, origin: DOMRect): Box {
  const box = element.getBoundingClientRect();
  const x = box.left - origin.left;
  const y = box.top - origin.top;
  return {
    x,
    y,
    w: box.width,
    h: box.height,
    right: x + box.width,
    bottom: y + box.height,
    middleX: x + box.width / 2,
    middleY: y + box.height / 2,
  };
}

function roundedPath(points: Point[], from: number, to: number, start: Point, bend: number) {
  let commands = `M${place(start)}`;
  let end = start;
  for (let i = max(from, 1); i < to; i++) {
    const point = points[i];
    const before = points[i - 1];
    const after = points[i + 1];
    if (!point || !before) continue;
    if (!after) {
      commands += `L${place(point)}`;
      end = point;
      continue;
    }
    const arriving = hypot(before[0] - point[0], before[1] - point[1]) || 1;
    const leaving = hypot(after[0] - point[0], after[1] - point[1]) || 1;
    const radius = min(bend, arriving / 2, leaving / 2);
    const toward = (other: Point, distance: number, share: number): Point => [
      point[0] + ((other[0] - point[0]) / distance) * radius * share,
      point[1] + ((other[1] - point[1]) / distance) * radius * share,
    ];
    end = toward(after, leaving, 1);
    commands += `L${place(toward(before, arriving, 1))}C${place(toward(before, arriving, 0.45))} ${place(toward(after, leaving, 0.45))} ${place(end)}`;
  }
  return { commands, end };
}

function tangle(box: Box, narrow: boolean): Point[] {
  const count = narrow ? 26 : 62;
  return Array.from({ length: count - 1 }, (_, index) => {
    const t = (index + 1) / count;
    const power = 0.1 + 0.9 * pow(abs(sin(t * 8.3 + 0.5)), 0.8) * (0.62 + 0.38 * sin(t * 31 + 1));
    const side = index % 2 ? -1 : 1;
    return [box.right - t * box.w, box.middleY + side * box.h * 0.62 * power * min(1, t * 8, (1 - t) * 8)] as const;
  });
}

function butterfly(box: Box): Point[] {
  const middle = box.y + box.h * 0.53;
  const reach = box.w * 0.425;
  return Array.from({ length: 96 }, (_, index) => {
    const angle = ((index + 1) / 96) * 2 * PI;
    const radius = sin(2 * angle);
    const x = -radius * cos(angle);
    const y = -radius * sin(angle);
    const upper = y < 0;
    return [box.middleX + x * reach * (upper ? 1.06 : 0.9), middle + y * reach * (upper ? 0.98 : 0.82)] as const;
  });
}

export function startRope(still: boolean) {
  const page = find("main");
  const svg = find<SVGSVGElement>("#thread");
  const words = findAll("#clean span");
  const mark = find("#mark");
  const agents = findAll(".vine li");
  const freedoms = findAll(".fork li");
  let runs: Run[] = [];
  let reached: number | null = null;

  const stroke = (commands: string, thickness: number, ink?: string) => {
    const path = document.createElementNS(SVG, "path");
    path.setAttribute("d", commands);
    path.style.strokeWidth = String(thickness);
    if (ink) {
      path.style.stroke = ink;
      svg.prepend(path);
    } else svg.append(path);
    return path;
  };

  const layout = () => {
    const origin = page.getBoundingClientRect();
    const box = (selector: string) => boxOf(find(selector), origin);
    const width = page.clientWidth;
    const narrow = width <= NARROW;
    const thickness = max(9, min(24, width * 0.0155));
    const wall = narrow ? 17 : 48;
    const edge = width - wall;
    const pad = narrow ? 20 : 36;
    const bend = narrow ? 34 : 84;
    const below = narrow ? 60 : 120;
    svg.setAttribute("viewBox", `0 0 ${width} ${page.scrollHeight}`);
    svg.replaceChildren();

    const voice = box("#voice");
    const keys = box(".keys");
    const raw = box(".tangle");
    const line = box(".underline");
    const plug = box(".plug .say");
    const vine = box(".vine");
    const ask = box(".asking");
    const score = box(".score");
    const mac = box(".screen");
    const fork = box(".fork");
    const knot = box(".knot");

    const vineY = narrow ? vine.y - 34 : vine.middleY;
    const abovePlug = plug.y - (narrow ? 60 : 110);
    const aboveOpen = box("#open").y - (narrow ? 60 : 110);
    const firstLane = score.y + score.h * LANES[0];
    const markY = knot.y + knot.h * 0.53;

    const fromVoice: Section[] = [
      [
        "voice",
        [
          [voice.right, voice.middleY],
          [max(voice.right + 1, edge - bend), voice.middleY],
        ],
      ],
      [
        "fall",
        [
          [edge, voice.middleY],
          [edge, keys.y - pad],
        ],
      ],
      [
        "keys",
        [
          [keys.x - pad, keys.y - pad],
          [keys.x - pad, keys.bottom + pad],
          [edge, keys.bottom + pad],
        ],
      ],
      [
        "raw",
        [
          [edge, raw.middleY],
          [raw.right, raw.middleY],
          ...tangle(raw, narrow),
          [raw.x, raw.middleY],
          [wall, raw.middleY],
        ],
      ],
      [
        "line",
        [
          [wall, line.middleY],
          [line.middleX, line.middleY],
          [edge, line.middleY],
        ],
      ],
      [
        "drop",
        [
          [edge, abovePlug],
          [wall, abovePlug],
          [wall, vineY - (narrow ? 40 : 160)],
        ],
      ],
      [
        "vine",
        narrow
          ? [
              [wall, vineY],
              [vine.middleX, vineY],
              [vine.middleX, vine.bottom + 50],
              [edge, vine.bottom + 50],
            ]
          : [
              [wall, vineY],
              [edge, vineY],
              [edge, vine.bottom + 40],
            ],
      ],
      [
        "ask",
        [
          [edge, ask.bottom],
          [ask.x, ask.bottom],
          [ask.x, ask.y],
          [ask.right, ask.y],
          [ask.right, ask.bottom + below],
          [wall, ask.bottom + below],
        ],
      ],
      [
        "join",
        [
          [wall, firstLane],
          [score.x + (narrow ? 14 : 28), firstLane],
        ],
      ],
    ];
    const fromMeeting: Section[] = [
      [
        "merge",
        [
          [score.right, score.middleY],
          [max(score.right + 1, edge - bend), score.middleY],
        ],
      ],
      [
        "mac",
        [
          [edge, score.middleY],
          [edge, mac.bottom],
          [mac.x, mac.bottom],
          [mac.x, mac.y],
          [mac.right, mac.y],
          [mac.right, mac.bottom + below],
          [edge, mac.bottom + below],
        ],
      ],
      [
        "cross",
        [
          [edge, aboveOpen],
          [wall, aboveOpen],
        ],
      ],
      [
        "fork",
        narrow
          ? [
              [wall, fork.bottom + 60],
              [edge, fork.bottom + 60],
            ]
          : [
              [wall, fork.middleY],
              [edge, fork.middleY],
              [edge, fork.bottom + 40],
            ],
      ],
      ["mark", [[edge, markY], [knot.middleX, markY], ...butterfly(knot)]],
    ];

    const follow = (sections: Section[], top: number): Run[] => {
      const points = sections.flatMap(([, own]) => own);
      let from = 0;
      let at = points[0] ?? [0, 0];
      let startsAt = top;
      return sections.map(([name, own]) => {
        const { commands, end } = roundedPath(points, from, from + own.length, at, bend);
        const path = stroke(commands, thickness);
        from += own.length;
        at = end;
        const arrives = name === "mark" ? knot.middleY + 60 : end[1];
        const run = {
          name,
          path,
          length: path.getTotalLength(),
          startsAt,
          endsAt: max(startsAt + (name === "join" ? 60 : 200), arrives),
        };
        startsAt = run.endsAt;
        return run;
      });
    };

    stroke(`M-40 ${voice.middleY}L${voice.x} ${voice.middleY}`, thickness);
    runs = [...follow(fromVoice, voice.middleY - 200), ...follow(fromMeeting, score.middleY - 200)];

    const trunk = runs.find(({ name }) => name === "vine");
    if (trunk) {
      runs.push(
        ...agents.map((item, index): Run => {
          const tile = boxOf(find(".tile", item), origin);
          const above = tile.middleY < vine.middleY;
          const branch = narrow
            ? `M${vine.middleX} ${tile.middleY - 44}C${vine.middleX} ${tile.middleY - 12} ${vine.middleX} ${tile.middleY} ${index % 2 ? tile.x : tile.right} ${tile.middleY}`
            : `M${max(tile.middleX - 74, wall + bend)} ${vineY}C${tile.middleX - 18} ${vineY} ${tile.middleX} ${vineY + (above ? -18 : 18)} ${tile.middleX} ${above ? tile.bottom : tile.y}`;
          const path = stroke(branch, thickness * 0.62);
          const along = narrow ? 40 + vine.middleX - wall + tile.middleY - 44 - vineY : 160 + tile.middleX - 74 - wall;
          const startsAt = trunk.startsAt + (trunk.endsAt - trunk.startsAt) * min(0.95, along / trunk.length);
          return { name: "branch", path, length: path.getTotalLength(), startsAt, endsAt: startsAt + 46, item, shownAt: 0.8 };
        }),
      );
    }
    const base = runs.find(({ name }) => name === "fork");
    if (base) {
      const [read, ...branches] = freedoms;
      const reachedAt = (x: number, y: number) =>
        base.startsAt +
        ((base.endsAt - base.startsAt) * (narrow ? y - aboveOpen : fork.middleY - aboveOpen + x - wall)) / base.length;
      if (read) {
        const dot = boxOf(find(".stitch", read), origin);
        base.item = read;
        base.shownAt = (reachedAt(dot.middleX, dot.middleY) - base.startsAt) / (base.endsAt - base.startsAt);
      }
      runs.push(
        ...branches.map((item): Run => {
          const dot = boxOf(find(".stitch", item), origin);
          const { middleX: x, middleY: y } = dot;
          const lean = narrow ? 42 : abs(y - fork.middleY) * 1.15;
          const before = narrow ? 18 : 44;
          const after = narrow ? 18 : fork.w * 0.2;
          const from = (narrow ? y : x) - before - lean;
          const to = narrow ? y + after + lean : min(x + after + lean, edge - bend - thickness);
          const branch = narrow
            ? `M${wall} ${from}C${wall} ${from + lean * 0.6} ${x} ${from + lean * 0.4} ${x} ${from + lean}V${to - lean}C${x} ${to - lean * 0.4} ${wall} ${to - lean * 0.6} ${wall} ${to}`
            : `M${from} ${fork.middleY}C${from + lean * 0.55} ${fork.middleY} ${from + lean * 0.45} ${y} ${from + lean} ${y}H${to - lean}C${to - lean * 0.45} ${y} ${to - lean * 0.55} ${fork.middleY} ${to} ${fork.middleY}`;
          const path = stroke(branch, thickness, `var(--${item.dataset["ink"]})`);
          const length = path.getTotalLength();
          return {
            name: "branch",
            path,
            length,
            startsAt: narrow ? reachedAt(x, from) : reachedAt(from, y),
            endsAt: narrow ? reachedAt(x, to) : reachedAt(to, y),
            item,
            shownAt: (before + lean) / (to - from),
          };
        }),
      );
    }
    for (const { path, length } of runs) path.style.strokeDasharray = `${length} ${length + 99}`;
    draw(0);
    return { thickness, voice, score };
  };

  const draw = (elapsed: number) => {
    const atEnd = scrollY + innerHeight >= document.documentElement.scrollHeight - 4;
    const target = still ? Infinity : scrollY + innerHeight * 0.74 + (atEnd ? 400 : 0);
    reached = reached === null || still ? target : reached + (target - reached) * (1 - exp(-elapsed * 9));
    for (const { name, path, length, startsAt, endsAt, item, shownAt = 1 } of runs) {
      const t = min(1, max(0, (reached - startsAt) / (endsAt - startsAt)));
      path.style.strokeDashoffset = String(length * (1 - t));
      path.style.visibility = t ? "visible" : "hidden";
      item?.classList.toggle("on", t >= shownAt);
      if (name === "line") words.forEach((word, i) => word.classList.toggle("on", t > (i / words.length) * 0.9));
      if (name === "mark") mark.classList.toggle("on", t >= 0.995);
    }
  };

  return { layout, draw };
}
