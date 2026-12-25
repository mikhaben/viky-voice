try {
  const { style, mode } = JSON.parse(localStorage.getItem("viky-look")) ?? {};
  if (/^(lilac|herbarium|carbon|quince)$/.test(style)) document.documentElement.dataset.style = style;
  if (mode === "dark") document.documentElement.dataset.mode = "dark";
} catch {}
