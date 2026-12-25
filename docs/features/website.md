# Website

Explain Viky Voice on `https://mikhaben.github.io/viky-voice/`, hand visitors the download and link to
the source.

## Sub-features

- `landing` is one page, drawn as a single thread that runs from the voice bars in the hero to Viky's
  butterfly. Its open-source section draws the thread as a Git history with one stop each for reading,
  changing and sharing the code.
- `colors` offers the app's four Folio color sets in light and dark. A first visit gets Lilac in light.
  The browser remembers the choice.
- `download` starts the DMG download and shows the first steps. A phone, tablet or other computer gets
  **Send to my Mac**, which shares or copies the page address.
- `support` is the yellow button beside each download button. It opens Buy Me a Coffee.

## How a user gets there

The landing page at `/viky-voice/` is the only page. Its header links to the GitHub repository.

The site sets no cookies and counts no visits.

## Where it lives

- [product.ts](../../site/web/src/product.ts) — download, source, coffee and MCP addresses, agents,
  providers and models.
- [landing/thread](../../site/web/src/landing/thread/Thread.astro) — the landing page with its styles and
  scripts. [rope.ts](../../site/web/src/landing/thread/rope.ts) draws the thread from the position of the
  elements it passes.
- [landing/paper](../../site/web/src/landing/paper/Paper.astro) — the first landing page, kept but not
  published. `pnpm dev` in `site/web` shows it at `/viky-voice/paper/`; the build leaves it out.
- [shared](../../site/web/src/shared/look.ts), [components](../../site/web/src/components/Brand.astro)
  and [styles](../../site/web/src/styles/base.css) — the parts both landing pages use. The site names the
  developer only by the handle `mikhaben`.
- [astro.config.mjs](../../site/web/astro.config.mjs) — the public address and the `/viky-voice/` base
  path. Build page links from `import.meta.env.BASE_URL`.
- [Page.astro](../../site/web/src/layouts/Page.astro) — the shared page head. GitHub Pages cannot send
  custom headers, so built pages carry the Content Security Policy in a meta tag. It allows scripts, fonts
  and images only from the site's own origin.
- [public/.nojekyll](../../site/web/public/.nojekyll) — makes GitHub Pages serve the `_astro` folder.

## Publishing

`make site-publish` builds the site and pushes `site/web/dist` with the update feed to the `gh-pages`
branch. Run it only when asked.

## How to prove it

`heavy -- make site` checks the types and builds the page into `site/web/dist`. For a visual change, serve
that folder under `/viky-voice/` and render it at 320, 390, 820, 1024 and 1440 px in light and
dark, in Chromium and WebKit. Nothing may scroll sideways and the console must stay empty.
