export const repository = 'https://github.com/misa198/airmedy'
export const releases = repository + '/releases'

const releaseSource = 'https://raw.githubusercontent.com/misa198/airmedy/master/'
const sparkleNamespace = 'http://www.andymatuschak.org/xml-namespaces/sparkle'
const versionPattern = /^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)$/

export type DownloadRelease = {
  version: string
  files: { label: string; href: string }[]
}

async function fetchReleaseConfig(path: string, signal: AbortSignal) {
  const response = await fetch(releaseSource + path, { signal, cache: 'no-cache' })
  if (response.status === 404) return null
  if (!response.ok) throw new Error('Release configuration could not be loaded')
  return response
}

export async function loadMacRelease(signal: AbortSignal): Promise<DownloadRelease | null> {
  const response = await fetchReleaseConfig('releases/appcast.xml', signal)
  if (!response) return null

  const appcast = new DOMParser().parseFromString(await response.text(), 'application/xml')
  const channel = appcast.querySelector('rss > channel')
  if (!channel || appcast.querySelector('parsererror')) throw new Error('Invalid macOS appcast')

  const version = channel.querySelector('item')
    ?.getElementsByTagNameNS(sparkleNamespace, 'shortVersionString')[0]?.textContent?.trim()
  if (!version || !versionPattern.test(version)) return null

  const assets = new Set(Array.from(channel.querySelectorAll('item > enclosure'), item => item.getAttribute('url')))
  const files = [
    { label: 'Apple silicon', href: `${releases}/download/macos-v${version}/Airmedy-${version}-arm64.dmg` },
    { label: 'Intel', href: `${releases}/download/macos-v${version}/Airmedy-${version}-x86_64.dmg` },
  ].filter(file => assets.has(file.href))
  return files.length ? { version, files } : null
}

export async function loadAndroidRelease(signal: AbortSignal): Promise<DownloadRelease | null> {
  const response = await fetchReleaseConfig('public/static/config.json', signal)
  if (!response) return null

  const config = await response.json() as { mobileDownloadVersion?: unknown } | null
  const version = config?.mobileDownloadVersion
  const match = typeof version === 'string' ? versionPattern.exec(version) : null
  // Older mobile tags describe the companion for the previous desktop app.
  if (typeof version !== 'string' || !match || Number(match[1]) < 2) return null

  const tag = `android-v${version}`
  return { version, files: [{ label: 'APK (ARM64)', href: `${releases}/download/${tag}/Airmedy-mobile-${tag}.apk` }] }
}

export async function loadIOSRelease(signal: AbortSignal): Promise<DownloadRelease | null> {
  const response = await fetchReleaseConfig('releases/latest-release.json', signal)
  if (!response) return null

  const manifest = await response.json() as { ios?: { tag?: unknown } } | null
  const tag = manifest?.ios?.tag
  if (typeof tag !== 'string' || !tag.startsWith('ios-v')) return null

  const version = tag.slice('ios-v'.length)
  if (!versionPattern.test(version)) return null

  return { version, files: [{ label: 'Download unsigned IPA', href: `${releases}/download/${tag}/Airmedy-ios-${tag}-unsigned.ipa` }] }
}
