export interface Line {
  said: string;
  typed: string;
}

const FILLERS = new Set(["um", "uh", "eh"]);
export const wordCount = ({ said }: Line) => said.split(" ").length;
export const progress = (value: number, from: number, to: number) =>
  Math.min(1, Math.max(0, (value - from) / (to - from)));

export function showSaid(target: HTMLElement, { said }: Line, words: number) {
  const spoken = said.split(" ").slice(0, words);
  const text = spoken.join(" ");
  if (target.textContent === text) return;
  target.replaceChildren(
    ...spoken.flatMap((word, index) => {
      const space = index ? " " : "";
      if (!FILLERS.has(word)) return [space + word];
      const dropped = document.createElement("s");
      dropped.textContent = word;
      return [space, dropped];
    }),
  );
}
export function showText(target: HTMLElement, text: string) {
  if (target.textContent !== text) target.textContent = text;
}
