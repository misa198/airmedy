const { test } = require('node:test')
const assert = require('node:assert/strict')
const publish = require('./publish-download-versions.cjs')

const appcastPath = 'releases/appcast.xml'
const macosVersion = '2.0.0'
const macosTag = `macos-v${macosVersion}`
const seedAppcast = `<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>Airmedy Updates</title>
    <link>https://github.com/misa198/airmedy/releases</link>
    <description>Stable updates for Airmedy on macOS</description>
  </channel>
</rss>
`

function fixture() {
  const state = {
    files: {
      'public/static/config.json': JSON.stringify({ downloadVersion: '1.0.0', mobileDownloadVersion: '1.0.0', other: true }),
      'releases/latest-release.json': JSON.stringify({ desktop: { tag: 'v1.0.0' }, android: { tag: 'mobile-v1.0.0' } }),
      [appcastPath]: seedAppcast,
      'mobile/androidApp/build.gradle.kts': '    versionName = "2.0.0"\n',
      'mobile/iosApp/Configuration/Config.xcconfig': 'CURRENT_PROJECT_VERSION=3\nMARKETING_VERSION=1.1.0\n',
    },
    metadata: ['x86_64', 'arm64'].map((arch, index) => ({
      arch, version: '2.0.0', build: '10', minimumSystemVersion: '26.0.0',
      name: `Airmedy-2.0.0-${arch}.dmg`, size: 900 + index, sha256: (index ? 'b' : 'a').repeat(64),
      signature: Buffer.alloc(64, index + 1).toString('base64'),
    })),
    head: 'head-1', commits: [], blobs: {}, tree: [], releases: [], conflict: false, invalid: null,
    decodedMetadata: false,
  }
  const github = { rest: {
    repos: {
      getContent: async ({ path, ref }) => {
        assert.equal(ref, state.head)
        return { data: { content: Buffer.from(state.files[path]).toString('base64') } }
      },
      getReleaseByTag: async ({ tag }) => {
        state.releases.push(tag)
        if (state.invalid === 'missing') throw Object.assign(new Error('Not found'), { status: 404 })
        const assets = tag.startsWith('macos-') ? [
          { name: 'Airmedy-2.0.0-x86_64.dmg', state: 'uploaded', size: 900,
            digest: `sha256:${(state.invalid === 'digest' ? 'c' : 'a').repeat(64)}` },
          { name: 'Airmedy-2.0.0-arm64.dmg', state: 'uploaded', size: 901, digest: `sha256:${'b'.repeat(64)}` },
          { name: 'sparkle-update.json', id: 123, state: 'uploaded', size: 600 },
        ] : tag.startsWith('ios-') ? [{ name: 'Airmedy-ios-unsigned.ipa', state: 'uploaded' }]
          : [{ name: 'app.apk', state: 'uploaded' }]
        return { data: { tag_name: tag, draft: state.invalid === 'draft', prerelease: state.invalid === 'prerelease',
          published_at: '2026-10-31', body: '## Fixes\n\n- Improve **playback** & pairing',
          assets: tag.startsWith('macos-') ? (state.invalid === 'dmg' ? assets.slice(1) : assets)
            : tag.startsWith('ios-') ? (state.invalid === 'ipa' ? [] : assets)
              : (state.invalid === 'apk' ? [] : assets) } }
      },
      getReleaseAsset: async ({ asset_id, headers }) => {
        assert.equal(asset_id, 123)
        assert.equal(headers.accept, 'application/octet-stream')
        return { data: state.decodedMetadata ? state.metadata : Buffer.from(JSON.stringify(state.metadata)) }
      },
    },
    git: {
      getRef: async ({ ref }) => {
        assert.equal(ref, 'heads/master')
        return { data: { object: { sha: state.head } } }
      },
      getCommit: async () => ({ data: { tree: { sha: 'base-tree' } } }),
      createBlob: async ({ content }) => {
        const sha = `blob-${Object.keys(state.blobs).length}`
        state.blobs[sha] = content
        return { data: { sha } }
      },
      createTree: async ({ tree }) => { state.tree = tree; return { data: { sha: 'new-tree' } } },
      createCommit: async args => { state.commits.push(args); return { data: { sha: 'new-commit' } } },
      updateRef: async ({ ref, force }) => {
        assert.equal(ref, 'heads/master')
        assert.equal(force, false)
        if (state.conflict) {
          state.conflict = false
          state.head = 'head-2'
          const config = JSON.parse(state.files['public/static/config.json'])
          config.other = 'concurrent change'
          state.files['public/static/config.json'] = JSON.stringify(config)
          const manifest = JSON.parse(state.files['releases/latest-release.json'])
          manifest.desktop.tag = 'v1.1.0'
          state.files['releases/latest-release.json'] = JSON.stringify(manifest)
          throw Object.assign(new Error('Conflict'), { status: 422 })
        }
        for (const entry of state.tree) state.files[entry.path] = state.blobs[entry.sha]
      },
    },
  } }
  return { state, run: options => publish({ github, context: { repo: { owner: 'misa198', repo: 'airmedy' } }, macosVersion, ...options }) }
}

for (const options of [{ desktop: true }, { mobile: true }, { desktop: true, mobile: true }]) {
  test(`updates selected platforms atomically: ${JSON.stringify(options)}`, async () => {
    const { state, run } = fixture()
    state.decodedMetadata = Boolean(options.mobile)
    await run(options)
    assert.equal(state.commits.length, 1)
    assert.equal(state.tree.length, Number(Boolean(options.desktop)) + (options.mobile ? 2 : 0))
    const config = JSON.parse(state.files['public/static/config.json'])
    const manifest = JSON.parse(state.files['releases/latest-release.json'])
    assert.equal(config.downloadVersion, '1.0.0')
    assert.equal(config.mobileDownloadVersion, options.mobile ? '2.0.0' : '1.0.0')
    assert.equal(manifest.desktop.tag, 'v1.0.0')
    assert.equal(manifest.android.tag, options.mobile ? 'android-v2.0.0' : 'mobile-v1.0.0')
    assert.equal(config.other, true)
    if (options.desktop) {
      const items = state.files[appcastPath].match(/<item>[\s\S]*?<\/item>/g)
      assert.equal(items.length, 2)
      assert.match(items[0], /<sparkle:hardwareRequirements>arm64<\/sparkle:hardwareRequirements>/)
      assert.doesNotMatch(items[1], /hardwareRequirements/)
      for (const [index, arch] of ['arm64', 'x86_64'].entries()) {
        const entry = state.metadata.find(entry => entry.arch === arch)
        assert.match(items[index], /<sparkle:version>10<\/sparkle:version>/)
        assert.ok(items[index].includes(`https://github.com/misa198/airmedy/releases/download/${macosTag}/${entry.name}`))
        assert.ok(items[index].includes(`sparkle:edSignature="${entry.signature}" length="${entry.size}"`))
      }
      assert.equal(state.files[appcastPath].match(/<description sparkle:format="markdown">## Fixes\n\n- Improve \*\*playback\*\* &amp; pairing/g).length, 2)
    } else {
      assert.equal(state.files[appcastPath], seedAppcast)
    }
    await run(options)
    assert.equal(state.commits.length, 1, 'unchanged values must not create a commit')
  })
}

for (const options of [{ ios: true }, { mobile: true, ios: true }]) {
  test(`publishes the iOS tag in the shared manifest: ${JSON.stringify(options)}`, async () => {
    const { state, run } = fixture()
    state.invalid = 'prerelease'
    await run(options)
    assert.equal(state.commits.length, 1)
    assert.equal(state.tree.filter(entry => entry.path === 'releases/latest-release.json').length, 1)
    const manifest = JSON.parse(state.files['releases/latest-release.json'])
    assert.equal(manifest.ios.tag, 'ios-v1.1.0')
    assert.equal(manifest.android.tag, options.mobile ? 'android-v2.0.0' : 'mobile-v1.0.0')
    assert.equal(manifest.desktop.tag, 'v1.0.0')
    await run(options)
    assert.equal(state.commits.length, 1, 'unchanged values must not create a commit')
  })
}

for (const invalid of ['missing', 'draft', 'ipa']) {
  test(`does not publish an invalid iOS release: ${invalid}`, async () => {
    const { state, run } = fixture()
    state.invalid = invalid
    const before = { ...state.files }
    await assert.rejects(run({ ios: true }), /Release (is not published|has no uploaded IPA)|Not found/)
    assert.equal(state.commits.length, 0)
    assert.deepEqual(state.files, before)
  })
}

test('rejects publishing an Android v1 update', async () => {
  const { state, run } = fixture()
  state.files['mobile/androidApp/build.gradle.kts'] = '    versionName = "1.3.0"\n'
  await assert.rejects(run({ mobile: true }), /2\.0\.0 or later/)
  assert.deepEqual(state.releases, [])
  assert.equal(state.commits.length, 0)
})

for (const invalid of ['missing', 'draft', 'prerelease', 'dmg', 'digest', 'apk']) {
  test(`does not commit either file for invalid release: ${invalid}`, async () => {
    const { state, run } = fixture()
    state.invalid = invalid
    const before = { ...state.files }
    await assert.rejects(run({ desktop: true, mobile: true }))
    assert.equal(state.commits.length, 0)
    assert.deepEqual(state.files, before)
  })
}

test('retries from current HEAD and preserves concurrent changes', async () => {
  const { state, run } = fixture()
  state.conflict = true
  await run({ desktop: true, mobile: true })
  assert.equal(state.commits.length, 2)
  assert.deepEqual(state.commits[1].parents, ['head-2'])
  assert.equal(JSON.parse(state.files['public/static/config.json']).other, 'concurrent change')
  assert.equal(JSON.parse(state.files['releases/latest-release.json']).desktop.tag, 'v1.1.0')
  assert.match(state.files[appcastPath], /<sparkle:version>10<\/sparkle:version>/)
})

test('rejects stale builds and a different DMG for an already published build', async () => {
  const { state, run } = fixture()
  await run({ desktop: true })
  const before = state.files[appcastPath]
  for (const entry of state.metadata) entry.build = '9'
  await assert.rejects(run({ desktop: true }), /older than published/)
  for (const entry of state.metadata) entry.build = '10'
  state.metadata[0].signature = Buffer.alloc(64, 3).toString('base64')
  await assert.rejects(run({ desktop: true }), /different DMG/)
  assert.equal(state.files[appcastPath], before)
  assert.equal(state.commits.length, 1)
})

test('replaces a previously published universal item with both architecture items', async () => {
  const { state, run } = fixture()
  state.files[appcastPath] = seedAppcast.replace('  </channel>', `    <item>
      <sparkle:version>9</sparkle:version>
      <enclosure url="https://example.com/Universal.dmg"/>
    </item>
  </channel>`)
  await run({ desktop: true })
  assert.doesNotMatch(state.files[appcastPath], /Universal\.dmg/)
  assert.equal(state.files[appcastPath].match(/<sparkle:version>10<\/sparkle:version>/g).length, 2)
})

test('rejects DMGs built with different build numbers', async () => {
  const { state, run } = fixture()
  state.metadata[1].build = '11'
  await assert.rejects(run({ desktop: true }), /does not match the published arm64 release/)
  assert.equal(state.commits.length, 0)
})

test('publishes custom multiline notes for both architectures and keeps them on a blank retry', async () => {
  const { state, run } = fixture()
  const notes = '## Sửa lỗi\n\n- Phát nhạc & ghép nối\n- `<example>`'
  await run({ desktop: true, macosVersion: ' 2.0.0 ', macosReleaseNotes: notes })
  assert.deepEqual(state.releases, [macosTag])
  const before = state.files[appcastPath]
  const descriptions = [...before.matchAll(/<description sparkle:format="markdown">([\s\S]*?)<\/description>/g)]
  assert.equal(descriptions.length, 2)
  for (const [, description] of descriptions) {
    assert.match(description, /## Sửa lỗi\n\n- Phát nhạc &amp; ghép nối\n- `&lt;example&gt;`/)
    assert.doesNotMatch(description, /## Fixes/)
  }
  await run({ desktop: true, macosReleaseNotes: '  ' })
  assert.equal(state.files[appcastPath], before)
  assert.equal(state.commits.length, 1)

  await run({ desktop: true, macosReleaseNotes: 'Ghi chú đã sửa' })
  assert.equal(state.files[appcastPath].match(/Ghi chú đã sửa/g).length, 2)
  assert.equal(state.commits.length, 2)
})

test('converts existing escaped notes to Markdown without losing custom text or changing the DMGs', async () => {
  const { state, run } = fixture()
  await run({ desktop: true })
  const oldDescription = '<description>&lt;div style=&quot;white-space:pre-wrap&quot;&gt;**Custom** &amp;amp; &amp;lt;sample&amp;gt;&lt;/div&gt;</description>'
  const before = state.files[appcastPath].replace(/<description sparkle:format="markdown">[\s\S]*?<\/description>/g, oldDescription)
  state.files[appcastPath] = before
  await run({ desktop: true })
  const appcast = state.files[appcastPath]
  assert.equal(appcast.match(/<description sparkle:format="markdown">\*\*Custom\*\* &amp; &lt;sample&gt;/g).length, 2)
  assert.deepEqual(appcast.match(/<enclosure .*\/>/g), before.match(/<enclosure .*\/>/g))
})

test('requires a plain macOS version when macOS is selected', async () => {
  const { state, run } = fixture()
  for (const macosVersion of [undefined, '', '2.0', macosTag]) {
    await assert.rejects(run({ desktop: true, macosVersion }), /X.Y.Z format/)
  }
  assert.deepEqual(state.releases, [])
  assert.equal(state.commits.length, 0)
})

test('requires a platform selection', async () => {
  const { run } = fixture()
  await assert.rejects(run({}), /Select desktop, mobile or ios/)
})
