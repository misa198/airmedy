import assert from 'node:assert/strict'
import { readFile } from 'node:fs/promises'
import test from 'node:test'

const output = new URL('../dist/client/', import.meta.url)

for (const [route, title] of [
  ['', 'Airmedy — A home for your music'],
  ['download/', 'Download · Airmedy'],
  ['faq/mobile-sync/', 'FAQ · Airmedy'],
  ['developer/plugin/', 'Developer · Airmedy'],
  ['developer/lyrics-provider/', 'Developer · Airmedy'],
  ['developer/artist-artwork-provider/', 'Developer · Airmedy'],
  ['sponsor/', 'Sponsor · Airmedy'],
]) {
  test(`exports /${route} for direct visits and client navigation`, async () => {
    const html = await readFile(new URL(route + 'index.html', output), 'utf8')
    assert.ok(html.includes(`<title>${title}</title>`))
    assert.ok((await readFile(new URL(route + 'index.txt', output))).length > 0)
  })
}

test('exports the iOS download requirements', async () => {
  const html = await readFile(new URL('download/index.html', output), 'utf8')
  assert.match(html, /For iOS/)
  assert.match(html, /iOS 26\.1 or later/)
  assert.match(html, /Sideloading required/)
  assert.match(html, /not distributed through the App Store/)
})

test('exports the custom 404 page', async () => {
  const html = await readFile(new URL('404.html', output), 'utf8')
  assert.ok(html.includes('Page not found.'))
})
