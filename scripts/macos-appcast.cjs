const metadataName = 'sparkle-update.json'
const itemPattern = /    <item>\n[\s\S]*?    <\/item>\n/g
// Sparkle keeps the first compatible item when versions are equal.
const architectures = ['arm64', 'x86_64']

function escapeXML(value) {
  return value.replace(/[^\u0009\u000A\u000D\u0020-\uD7FF\uE000-\uFFFD\u{10000}-\u{10FFFF}]/gu, '\uFFFD')
    .replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;').replaceAll('"', '&quot;')
}

function legacyNotes(description) {
  const decode = value => value.replaceAll('&lt;', '<').replaceAll('&gt;', '>')
    .replaceAll('&quot;', '"').replaceAll('&amp;', '&')
  const html = decode(description)
  const notes = /^<div style="white-space:pre-wrap">([\s\S]*?)<\/div>/.exec(html)?.[1]
  return notes === undefined ? undefined : decode(notes)
}

async function updateAppcast({ api, owner, repo, version, releaseNotes, appcast }) {
  version = version?.trim()
  if (!/^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)$/.test(version)) {
    throw new Error('Enter a published macOS version in X.Y.Z format')
  }
  const tag = `macos-v${version}`

  const { data: release } = await api.repos.getReleaseByTag({ owner, repo, tag })
  const date = new Date(release.published_at)
  if (release.draft || release.prerelease || !release.published_at || Number.isNaN(date.valueOf()) || release.tag_name !== tag) {
    throw new Error(`macOS release is not published as stable: ${tag}`)
  }

  const metadataAsset = release.assets.find(asset => asset.name === metadataName && asset.state === 'uploaded')
  if (!metadataAsset || !Number.isInteger(metadataAsset.size)
      || metadataAsset.size < 1 || metadataAsset.size > 4096) {
    throw new Error(`macOS release is missing its Sparkle metadata: ${tag}`)
  }
  const { data } = await api.repos.getReleaseAsset({
    owner, repo, asset_id: metadataAsset.id, headers: { accept: 'application/octet-stream' },
  })
  // Octokit decodes JSON when GitHub serves the asset with its JSON content type.
  const metadata = data instanceof ArrayBuffer || ArrayBuffer.isView(data)
    ? JSON.parse(Buffer.from(data).toString('utf8')) : data
  if (!Array.isArray(metadata) || metadata.length !== architectures.length) {
    throw new Error('Expected Sparkle metadata for Apple Silicon and Intel')
  }

  const { build, minimumSystemVersion } = metadata[0] ?? {}
  if (typeof build !== 'string' || !/^[1-9]\d*$/.test(build)
      || typeof minimumSystemVersion !== 'string' || !/^\d+\.\d+\.\d+$/.test(minimumSystemVersion)) {
    throw new Error(`Invalid build or minimum system version: ${tag}`)
  }

  const enclosures = architectures.map(arch => {
    const name = `Airmedy-${version}-${arch}.dmg`
    const dmg = release.assets.find(asset => asset.name === name && asset.state === 'uploaded')
    const entry = metadata.find(entry => entry?.arch === arch)
    const { size, sha256, signature } = entry ?? {}
    if (!dmg || !entry || entry.version !== version || entry.build !== build
        || entry.minimumSystemVersion !== minimumSystemVersion || entry.name !== name
        || !Number.isSafeInteger(size) || size <= 0 || size !== dmg.size
        || typeof sha256 !== 'string' || !/^[a-f0-9]{64}$/.test(sha256) || dmg.digest !== `sha256:${sha256}`
        || typeof signature !== 'string' || !/^[A-Za-z0-9+/]{86}==$/.test(signature)) {
      throw new Error(`Sparkle metadata does not match the published ${arch} release: ${tag}`)
    }
    const url = `https://github.com/${owner}/${repo}/releases/download/${tag}/${name}`
    return `<enclosure url="${escapeXML(url)}" sparkle:edSignature="${signature}" length="${size}" type="application/octet-stream"/>`
  })

  const current = appcast.match(itemPattern) ?? []
  const header = appcast.replace(itemPattern, '')
  if (header.includes('<item>')) throw new Error('Existing appcast has an invalid item')
  let publishedDescription
  if (current.length) {
    const previous = current[0].match(/<sparkle:version>([1-9]\d*)<\/sparkle:version>/)?.[1]
    if (!previous || current.some(item => !item.includes(`<sparkle:version>${previous}</sparkle:version>`))) {
      throw new Error('Existing appcast has an invalid build number')
    }
    if (BigInt(build) < BigInt(previous)) throw new Error(`macOS build ${build} is older than published build ${previous}`)
    if (build === previous && enclosures.some(enclosure => !appcast.includes(enclosure))) {
      throw new Error(`A different DMG is already published for macOS build ${build}`)
    }
    if (build === previous) {
      publishedDescription = current[0].match(/<description(?: sparkle:format="(markdown)")?>([\s\S]*?)<\/description>/)
    }
  }

  const releaseURL = `https://github.com/${owner}/${repo}/releases/tag/${tag}`
  const customNotes = releaseNotes?.trim()
  const previousNotes = publishedDescription && !publishedDescription[1] ? legacyNotes(publishedDescription[2]) : undefined
  const notes = customNotes || previousNotes || release.body?.trim()
  const notesLink = `[Release notes on GitHub](${releaseURL})`
  const description = !customNotes && publishedDescription?.[1] === 'markdown'
    ? publishedDescription[2] : escapeXML([notes, notesLink].filter(Boolean).join('\n\n'))
  const items = enclosures.map((enclosure, index) => {
    const hardware = architectures[index] === 'arm64'
      ? '      <sparkle:hardwareRequirements>arm64</sparkle:hardwareRequirements>\n'
      : ''
    return `    <item>
      <title>Airmedy ${version}</title>
      <pubDate>${date.toUTCString()}</pubDate>
      <sparkle:version>${build}</sparkle:version>
      <sparkle:shortVersionString>${version}</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>${minimumSystemVersion}</sparkle:minimumSystemVersion>
${hardware}      ${enclosure}
      <description sparkle:format="markdown">${description}</description>
    </item>
`
  }).join('')
  const closing = '  </channel>\n</rss>\n'
  if (!header.endsWith(closing)) throw new Error('Existing appcast has an invalid channel')
  return header.replace(closing, () => items + closing)
}

module.exports = { updateAppcast }
