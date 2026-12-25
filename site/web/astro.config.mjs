import { defineConfig } from "astro/config";

const paperPreview = {
  name: "paper-preview",
  hooks: {
    "astro:config:setup": ({ command, injectRoute }) => {
      if (command === "dev") injectRoute({ pattern: "/paper", entrypoint: "./src/landing/paper/preview.astro" });
    },
  },
};

export default defineConfig({
  site: "https://mikhaben.github.io",
  base: "/viky-voice/",
  trailingSlash: "always",
  devToolbar: { enabled: false },
  integrations: [paperPreview],
  build: { inlineStylesheets: "never" },
  vite: { build: { assetsInlineLimit: 0 } },
});
