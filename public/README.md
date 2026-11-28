# Airmedy website

The landing page and download page use React, React Router DOM, Tailwind CSS, and Vite.

```sh
pnpm install --frozen-lockfile
pnpm dev
```

Run `pnpm build` to generate `dist/`. Cloudflare Pages uses `public/_redirects` to serve React Router URLs such as `/download` directly. Website screenshots are served from `public/images/`.

The Download page reads the [macOS appcast](../releases/appcast.xml) and Android’s [download config](static/config.json) from the `master` branch at runtime. After publishing a GitHub Release, run **Bump Landing Download Version** for the relevant platform. The website picks up the updated links without a rebuild.

## FAQ

Add a Markdown file to [`src/content/faq/`](src/content/faq/), starting with a `# Question` heading followed by the answer. Use a numbered filename such as `07-importing-music.md` to control the order. A file like that appears on `/faq` and is available directly at `/faq/importing-music`. Folders such as `07-importing-music/index.md` work the same way. Use standard Markdown links, lists, tables, and images. For local images, use the public path, for example `/images/guide.webp`.

Rebuild and deploy the site to publish new or edited questions. Vite discovers the files at build time.

## Plugin guides

The `/developer` page renders the [plugin guides](../docs/plugins/) from the repository. Edit those Markdown files and rebuild the site to publish guide updates.
