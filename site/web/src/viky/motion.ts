export type Pose = "idle" | "recording" | "processing";
export interface Ink {
  deep: string;
  body: string;
  pale: string;
}
export type InkSet = Record<Pose, Ink>;

const { cos, sin, exp, sqrt, ceil, hypot, max, min } = Math;
const mix = (from: number, to: number, amount: number) => from + (to - from) * amount;
const unit = (value: number) => min(1, max(0, value));
const hump = (x: number) => exp(-x * x);
const follow = (current: number, target: number, elapsed: number, attack: number, release: number) =>
  current + (target - current) * (1 - exp(-elapsed / (target > current ? attack : release)));

const channels = (hex: string) => [1, 3, 5].map((at) => parseInt(hex.slice(at, at + 2), 16) / 255);
const paint = ({ deep, body, pale }: Ink) => [deep, body, pale].flatMap(channels);

const SYLLABLES = [
  [0, 0.68, 0.14],
  [0.21, 0.38, 0.1],
  [0.36, 0.91, 0.18],
  [0.6, 0.5, 0.13],
  [0.79, 0.79, 0.19],
  [1.17, 0.54, 0.12],
  [1.33, 0.68, 0.14],
  [1.56, 0.96, 0.23],
  [2.12, 0.47, 0.12],
  [2.31, 0.84, 0.19],
  [2.58, 0.6, 0.18],
  [2.82, 0.38, 0.11],
  [3.02, 0.92, 0.21],
  [3.29, 0.62, 0.18],
  [3.56, 0.45, 0.2],
  [4.18, 0.78, 0.16],
  [4.39, 0.53, 0.14],
  [4.61, 0.71, 0.18],
  [4.86, 0.46, 0.12],
  [5.04, 0.67, 0.24],
  [5.32, 0.37, 0.14],
] as const;
const SPEECH_SECONDS = 5.96;

export function speechLevel(clock: number) {
  const time = clock % SPEECH_SECONDS;
  let sum = 0;
  for (const [at, power, length] of SYLLABLES) {
    const u = (time - at) / length;
    if (u >= 0 && u < 1.6) sum += power * (1 - exp(-11 * u)) * exp(-1.8 * u * u);
  }
  return min(1, 0.045 + 1.23 * sum);
}

interface Frame {
  elapsed: number;
  level: number;
  bands: number[];
  work: number;
  ambient: number;
  fresh: boolean;
}

export class Pace {
  color: number[] = [];
  private from: number[] = [];
  private goal: Ink | null = null;
  private colorAge = 0;
  private level = 0;
  private sustained = 0;
  private articulation = 0;
  private bands = new Array<number>(16).fill(0);
  private work = 0;
  private ambient = 1;
  private hearing = 0;
  private breath = 0;
  private fresh = true;

  constructor(private readonly still: boolean) {}

  frame(elapsed: number, pose: Pose, heardLevel: number, ink: Ink): Frame {
    const voiced = pose === "recording";
    const settles = this.fresh || this.still;
    const step = voiced && !this.still ? min(elapsed, 1 / 30) : elapsed;
    const ease = (rate: number) => (settles ? 1 : 1 - exp(-step * rate));
    this.breath += elapsed;
    this.work += (Number(pose === "processing") - this.work) * ease(12);
    this.ambient += (Number(pose === "idle") - this.ambient) * ease(18);
    this.hearing += (Number(voiced) - this.hearing) * ease(18);
    const resting = 0.092 + (this.still ? 0 : 0.041 * sin(1.1 * this.breath));
    const heard = voiced ? this.level + this.hearing * (heardLevel - this.level) : pose === "idle" ? resting : 0;
    const span = settles ? 1 : step;
    this.level = follow(this.level, unit(heard), span, 0.014, voiced && !this.still ? 0.07 : 0.085);
    const onset = max(0, this.level - this.sustained);
    this.sustained = follow(this.sustained, this.level, span, 0.16, 0.16);
    this.shapeBands(voiced, span, onset);
    this.recolor(elapsed, ink);
    const speech = this.still ? 0 : voiced ? 1 : this.hearing;
    const fresh = this.fresh;
    this.fresh = false;
    return {
      elapsed: step,
      level: this.level - speech * 0.24 * max(0, this.level - 0.133),
      bands: this.bands,
      work: this.work,
      ambient: this.ambient,
      fresh,
    };
  }

  private shapeBands(voiced: boolean, span: number, onset: number) {
    if (!voiced) {
      this.bands = this.bands.map((band) => band * exp(-span / 0.07));
      return;
    }
    this.articulation += span * (2.2 * this.level + 16 * onset);
    const open = 5.8 + 1.6 * sin(this.articulation);
    const bright = 9.9 + 1.9 * sin(1.7 * this.articulation + 1);
    this.bands = this.bands.map((band, i) => {
      const tone =
        0.88 * hump(i - 1.1) +
        hump(i - open) +
        0.76 * hump(i - bright) +
        0.53 * hump(i - bright - 1.8) +
        0.12 * hump(i - 14);
      const target = min(1, this.level * min(1, tone) + onset * 0.9 * hump(i - 14));
      return band + (target - band) * (1 - exp(-span / (target > band ? 0.0095 : 0.07)));
    });
  }

  private recolor(elapsed: number, ink: Ink) {
    if (!this.goal || this.still) {
      this.goal = ink;
      this.from = this.color = paint(ink);
      this.colorAge = 1;
      return;
    }
    if (ink !== this.goal) {
      this.from = this.color;
      this.goal = ink;
      this.colorAge = 0;
    }
    this.colorAge += elapsed;
    const t = min(1, this.colorAge / 0.34);
    const eased = t * t * (3 - 2 * t);
    this.color = paint(ink).map((value, i) => mix(this.from[i] ?? value, value, eased));
  }
}

const MODES = [
  { amplitude: 1.67, frequency: 14, rate: 1, angle: 0 },
  { amplitude: 0.72, frequency: 22, rate: -1.32, angle: 2.1 },
  { amplitude: 0.59, frequency: 32, rate: 1.85, angle: -0.6 },
  { amplitude: 0.31, frequency: 44, rate: -2.13, angle: -2 },
];

export class Fluid {
  flow = 0.7;
  energy = 0;
  readonly surface = new Float32Array(16);
  private previous = 0;
  private modes = MODES.map((mode) => ({ ...mode, power: 0, x: 0, y: 0, vx: 0, vy: 0 }));

  constructor(private readonly still: boolean) {}

  advance(frame: Frame) {
    if (this.still) {
      this.energy = mix(0.24 + 0.3 * frame.level, 0.4, frame.work);
      return;
    }
    this.energy = mix(frame.level, 0.54 + 0.09 * sin(this.flow * 1.53), frame.work);
    this.deform(frame);
    this.previous = this.energy;
  }

  private deform({ elapsed, bands, work, ambient, fresh }: Frame) {
    const energy = this.energy;
    this.flow += elapsed * mix(mix(0.36, 0.21, ambient) + energy * 2.9, 2.45, work);
    const steps = max(1, ceil(elapsed * 180));
    const step = (elapsed * 1.25) / steps;
    let excursion = 0;
    this.modes.forEach((mode, index) => {
      const sum = bands.slice(4 * index, 4 * index + 4).reduce((total, band) => total + band ** 2, 0);
      const power = sqrt(sum * 0.25) * (1 - work);
      const axis = mode.rate * this.flow + mode.angle + power * 1.4;
      const across = cos(axis);
      const along = sin(axis);
      const force = mode.amplitude * (0.76 * energy + 0.6 * power);
      const q = mode.frequency;
      if (fresh) Object.assign(mode, { x: across * force, y: along * force, vx: 0, vy: 0 });
      else if (elapsed > 0) {
        const kick = mode.amplitude * q * (0.84 * (energy - this.previous) + 0.94 * (power - mode.power));
        const damping = 0.42 * q + 4;
        mode.vx += kick * (across - 0.46 * along);
        mode.vy += kick * (along + 0.46 * across);
        for (let i = 0; i < steps; i++) {
          const pullX = (force * across - mode.x) * q * q - damping * mode.vx - 6 * mode.vy;
          const pullY = (force * along - mode.y) * q * q - damping * mode.vy + 6 * mode.vx;
          mode.vx += pullX * step;
          mode.vy += pullY * step;
          mode.x += mode.vx * step;
          mode.y += mode.vy * step;
        }
      }
      mode.power = power;
      excursion += hypot(mode.x, mode.y);
    });
    const room = min(3.45, 19.4 - (12.35 + 5.3 * energy));
    const scale = room / max(room, excursion);
    this.modes.forEach(({ x, y, vx, vy, frequency }, index) => {
      [x, y, vx / frequency, vy / frequency].forEach((value, row) => {
        this.surface[4 * row + index] = value * scale;
      });
    });
  }
}
