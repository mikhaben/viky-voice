import { find } from "../../shared/dom";
import type { Pose } from "../../viky/motion";

const { abs, exp, floor, max, min, sin } = Math;

export function startVoiceBars(still: boolean) {
  const svg = find<SVGSVGElement>("#voice");
  let size = { w: 0, h: 0, thickness: 0 };
  let rope: SVGPathElement | null = null;
  let bars: SVGPathElement[] = [];
  let loud = 0;
  let busy = 0;

  return {
    layout(w: number, h: number, thickness: number) {
      size = { w, h, thickness };
      const count = max(2, floor((w - 2.2 * thickness) / (thickness * 1.62)) + 1);
      svg.setAttribute("viewBox", `0 0 ${w} ${h}`);
      svg.style.strokeWidth = String(thickness);
      const paths = Array.from({ length: count + 1 }, () =>
        document.createElementNS("http://www.w3.org/2000/svg", "path"),
      );
      svg.replaceChildren(...paths);
      [rope = null, ...bars] = paths;
      rope?.setAttribute("d", `M0 ${h / 2}H${w}`);
    },
    draw(seconds: number, elapsed: number, spokenPose: Pose) {
      if (!rope) return;
      const t = still ? 2 : seconds;
      const pose = still ? "recording" : spokenPose;
      const ease = still ? 1 : 1 - exp(-elapsed * 8);
      const voice = pose === "recording" ? 0.62 + 0.38 * abs(sin(t * 2.3) * sin(t * 3.9 + 1)) : 0;
      loud += (voice - loud) * ease;
      busy += (Number(pose === "processing") - busy) * ease;
      svg.classList.toggle("working", pose === "processing");
      const { w, h, thickness } = size;
      const lead = thickness * 1.1;
      const awake = min(1, (loud + busy) * 1.6);
      rope.style.strokeWidth = String(thickness * (1 - awake));
      rope.style.opacity = awake > 0.97 ? "0" : "1";
      bars.forEach((bar, i) => {
        const u = i / (bars.length - 1);
        const envelope = 0.3 + 0.7 * abs(sin(u * 8.2 + 0.55 - t * 0.5)) * min(1, 0.35 + u * 6, 0.35 + (1 - u) * 6);
        const jump = abs(0.62 * sin(t * (4.6 + (i % 3) * 1.2) + i * 1.9) + 0.38 * sin(t * (7.6 - (i % 4)) + i * 2.7));
        const speaking = loud * envelope * (0.3 + 0.7 * jump);
        const working = busy * 0.34 * (0.5 + 0.5 * sin(t * 9 - i * 0.5));
        const half = ((h - thickness) / 2) * (speaking + working);
        const x = (lead + u * (w - 2 * lead)).toFixed(1);
        bar.setAttribute("d", `M${x} ${(h / 2 - half).toFixed(1)}V${(h / 2 + half + 0.01).toFixed(2)}`);
      });
    },
  };
}
