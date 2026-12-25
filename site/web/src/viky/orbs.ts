import { Fluid, Pace, speechLevel, type InkSet, type Pose } from "./motion";
import { reducedMotion } from "../shared/dom";
import fluidSource from "./shaders/fluid.frag?raw";
import screenSource from "./shaders/screen.vert?raw";

interface Orb {
  canvas: HTMLCanvasElement;
  context: CanvasRenderingContext2D;
  pace: Pace;
  fluid: Fluid;
  pose: Pose;
  clock: number;
  visible: boolean;
  stale: boolean;
}

const STILL_LEVEL = 0.45;

function createPainter() {
  const atlas = document.createElement("canvas");
  const gl = atlas.getContext("webgl2", { alpha: true, antialias: false, depth: false, powerPreference: "low-power" });
  if (!gl) return null;
  const program = gl.createProgram();
  for (const [type, source] of [
    [gl.VERTEX_SHADER, screenSource],
    [gl.FRAGMENT_SHADER, fluidSource],
  ] as const) {
    const shader = gl.createShader(type);
    if (!shader) return null;
    gl.shaderSource(shader, source);
    gl.compileShader(shader);
    gl.attachShader(program, shader);
  }
  gl.linkProgram(program);
  if (!gl.getProgramParameter(program, gl.LINK_STATUS)) {
    console.error("The orb shader did not link", gl.getProgramInfoLog(program));
    return null;
  }
  const at = (name: string) => gl.getUniformLocation(program, name);
  const uniforms = {
    extent: at("extent"),
    deep: at("deep"),
    body: at("body"),
    pale: at("pale"),
    flow: at("flow"),
    energy: at("energy"),
    bands: at("bands"),
  };
  gl.useProgram(program);
  return ({ canvas, context, pace, fluid }: Orb) => {
    const size = Math.round(canvas.clientHeight * Math.min(devicePixelRatio, 2));
    if (!size) return;
    if (canvas.width !== size) canvas.width = canvas.height = size;
    if (atlas.width < size) atlas.width = atlas.height = size;
    gl.viewport(0, 0, size, size);
    gl.clear(gl.COLOR_BUFFER_BIT);
    gl.uniform2f(uniforms.extent, size, size);
    gl.uniform3fv(uniforms.deep, pace.color.slice(0, 3));
    gl.uniform3fv(uniforms.body, pace.color.slice(3, 6));
    gl.uniform3fv(uniforms.pale, pace.color.slice(6, 9));
    gl.uniform1f(uniforms.flow, fluid.flow);
    gl.uniform1f(uniforms.energy, fluid.energy);
    gl.uniform4fv(uniforms.bands, fluid.surface);
    gl.drawArrays(gl.TRIANGLES, 0, 3);
    context.globalCompositeOperation = "copy";
    context.drawImage(atlas, 0, atlas.height - size, size, size, 0, 0, size, size);
  };
}

export function startOrbs(inks: () => InkSet) {
  const still = reducedMotion();
  const orbs = new Map<HTMLCanvasElement, Orb>();
  const paint = createPainter();
  let ink = inks();

  if (!paint) document.documentElement.classList.add("no-gl");
  else {
    const seen = new IntersectionObserver(
      (entries) => {
        for (const { target, isIntersecting } of entries) {
          const orb = orbs.get(target as HTMLCanvasElement);
          if (orb) Object.assign(orb, { visible: isIntersecting, stale: true });
        }
      },
      { rootMargin: "80px" },
    );
    for (const canvas of document.querySelectorAll<HTMLCanvasElement>("canvas[data-orb]")) {
      const context = canvas.getContext("2d");
      if (!context) continue;
      const pose: Pose = canvas.dataset["orb"] === "recording" ? "recording" : "idle";
      orbs.set(canvas, {
        canvas,
        context,
        pose,
        pace: new Pace(still),
        fluid: new Fluid(still),
        clock: Math.random() * 5,
        visible: false,
        stale: true,
      });
      seen.observe(canvas);
    }
    let last = performance.now();
    const frame = (now: number) => {
      const elapsed = Math.min(0.05, (now - last) / 1000);
      last = now;
      for (const orb of orbs.values()) {
        if (!orb.visible || (still && !orb.stale)) continue;
        orb.clock += elapsed;
        orb.stale = false;
        orb.fluid.advance(
          orb.pace.frame(elapsed, orb.pose, still ? STILL_LEVEL : speechLevel(orb.clock), ink[orb.pose]),
        );
        paint(orb);
      }
      requestAnimationFrame(frame);
    };
    requestAnimationFrame(frame);
  }

  return {
    pose(canvas: HTMLCanvasElement, pose: Pose) {
      const orb = orbs.get(canvas);
      if (orb && orb.pose !== pose) Object.assign(orb, { pose, stale: true });
    },
    recolor() {
      ink = inks();
      for (const orb of orbs.values()) orb.stale = true;
    },
  };
}
