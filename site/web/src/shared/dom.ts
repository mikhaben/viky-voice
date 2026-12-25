export function find<T extends Element = HTMLElement>(selector: string, root: ParentNode = document): T {
  const element = root.querySelector<T>(selector);
  if (!element) throw new Error(`Nothing on the page matches ${selector}`);
  return element;
}
export const findAll = <T extends Element = HTMLElement>(selector: string, root: ParentNode = document): T[] => [
  ...root.querySelectorAll<T>(selector),
];
export const reducedMotion = () => matchMedia("(prefers-reduced-motion: reduce)").matches;

export function press(buttons: HTMLElement[], chosen: HTMLElement | undefined) {
  for (const button of buttons) button.setAttribute("aria-pressed", String(button === chosen));
}
