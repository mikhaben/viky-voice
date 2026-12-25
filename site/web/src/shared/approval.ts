import { find, findAll } from "./dom";

export function startApproval() {
  const answer = find(".ask .answer");
  const reply = find("span", answer);
  const buttons = findAll("button", answer);
  const settle = (text: string) => {
    for (const button of buttons) button.hidden = text !== "";
    reply.hidden = text === "";
    reply.textContent = text;
  };
  for (const button of buttons) button.addEventListener("click", () => settle(button.dataset["answer"] ?? ""));
  return { reset: () => settle("") };
}
