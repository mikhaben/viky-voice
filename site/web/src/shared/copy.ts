import { findAll } from "./dom";

export function startCopyButtons() {
  for (const button of findAll("[data-copy]")) {
    button.addEventListener("click", async () => {
      try {
        await navigator.clipboard.writeText(button.dataset["copy"] ?? "");
      } catch {
        getSelection()?.selectAllChildren(button.querySelector("code") ?? button);
        return;
      }
      button.classList.add("done");
      setTimeout(() => button.classList.remove("done"), 1600);
    });
  }
}
