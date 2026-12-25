import { find, findAll } from "./dom";

const isMac = () => /Macintosh/.test(navigator.userAgent) && navigator.maxTouchPoints < 2;

async function sendToMac(button: HTMLElement) {
  const link = { title: "Viky Voice", url: location.origin + location.pathname };
  if (typeof navigator.share === "function") {
    await navigator.share(link).catch(() => undefined);
    return;
  }
  await navigator.clipboard.writeText(link.url);
  const label = find("[data-label]", button);
  label.textContent = "Link copied";
  setTimeout(() => (label.textContent = "Send to my Mac"), 1600);
}

export function startDownloads(begin: (button: HTMLElement, done: () => void) => void) {
  const dialog = find<HTMLDialogElement>("#download");
  find(".close", dialog).addEventListener("click", () => dialog.close());
  dialog.addEventListener("click", (event) => {
    if (event.target === dialog) dialog.close();
  });
  const mac = isMac();
  for (const button of findAll<HTMLAnchorElement>("[data-download]")) {
    if (!mac) find("[data-label]", button).textContent = "Send to my Mac";
    button.addEventListener("click", (event) => {
      if (mac) begin(button, () => dialog.open || dialog.showModal());
      else {
        event.preventDefault();
        void sendToMac(button);
      }
    });
  }
}
