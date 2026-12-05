# Airmedy website

The public site uses Vinext App Router with Tailwind CSS. Run these commands from `public/`.

```sh
pnpm install --frozen-lockfile
pnpm dev
```

Run `pnpm typecheck` to check types and `pnpm build` to export the site. Run
`pnpm test:export` after the build to verify the exported routes, or use
`pnpm start` to preview them. For Cloudflare Pages, use `pnpm build`
as the build command and `dist/client` as the output directory. The export
includes HTML for each route and a `404.html` for unknown URLs.

The Download page reads the [macOS appcast](../releases/appcast.xml), Android’s
[download config](static/config.json), and the iOS tag in the
[release manifest](../releases/latest-release.json) from the `master` branch at runtime.
The iOS download is an unsigned IPA for sideloading.
After publishing a GitHub Release, run **Bump Landing Download Version** for
the relevant platform. The website picks up the updated links without a rebuild.
During local development, `/download/?preview` shows sample download buttons.

## FAQ

Add a Markdown file to [`app/content/faq/`](app/content/faq/), starting with a
`# Question` heading followed by the answer. Use a numbered filename such as
`07-importing-music.md` to control the order. The question appears on `/faq/`
and has its own URL at `/faq/importing-music/`. Folders such as
`07-importing-music/index.md` work the same way. Use standard Markdown links,
lists, tables, and images. For local images, use the public path, for example
`/images/guide.webp`.

Rebuild and deploy the site to publish new or edited questions.

## Plugin guides

The `/developer/` page renders the [plugin guides](../docs/plugins/) from the
repository. Edit those Markdown files and rebuild the site to publish guide
updates.
