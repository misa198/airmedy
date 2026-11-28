// Runs inside actions/github-script; all reads use the same branch snapshot.
const { updateAppcast } = require('./macos-appcast.cjs')

module.exports = async function publishDownloadVersions({ github, context, desktop, macosVersion, macosReleaseNotes, mobile }) {
  if (!desktop && !mobile) throw new Error('Select desktop or mobile')
  const { owner, repo } = context.repo
  const api = github.rest
  const configPath = 'public/static/config.json'
  const manifestPath = 'releases/latest-release.json'
  const appcastPath = 'releases/appcast.xml'

  for (let attempt = 0; attempt < 3; attempt++) {
    const { data: ref } = await api.git.getRef({ owner, repo, ref: 'heads/master' })
    const head = ref.object.sha
    const read = async path => {
      const { data } = await api.repos.getContent({ owner, repo, path, ref: head })
      return Buffer.from(data.content, 'base64').toString('utf8')
    }
    const files = []
    if (desktop) {
      const appcast = await read(appcastPath)
      const updated = await updateAppcast({ api, owner, repo, version: macosVersion, releaseNotes: macosReleaseNotes, appcast })
      if (updated !== appcast) files.push([appcastPath, updated])
    }
    if (mobile) {
      const source = await read('mobile/androidApp/build.gradle.kts')
      const version = source.match(/^\s*versionName = "(\d+\.\d+\.\d+)"/m)?.[1]
      if (!version) throw new Error('Missing Android version')
      if (Number(version.split('.')[0]) < 2) throw new Error('Android releases now require version 2.0.0 or later')
      const tag = `android-v${version}`
      const { data: release } = await api.repos.getReleaseByTag({ owner, repo, tag })
      if (release.draft || !release.published_at || release.tag_name !== tag) {
        throw new Error(`Release is not published: ${tag}`)
      }
      if (!release.assets.some(asset => asset.state === 'uploaded' && asset.name.endsWith('.apk'))) {
        throw new Error(`Release has no uploaded APK: ${tag}`)
      }
      const config = JSON.parse(await read(configPath))
      const manifest = JSON.parse(await read(manifestPath))
      if (config.mobileDownloadVersion !== version) {
        config.mobileDownloadVersion = version
        files.push([configPath, `${JSON.stringify(config, null, 2)}\n`])
      }
      if (manifest.android?.tag !== tag) {
        manifest.android = { ...manifest.android, tag }
        files.push([manifestPath, `${JSON.stringify(manifest, null, 2)}\n`])
      }
    }
    if (!files.length) return
    const { data: parent } = await api.git.getCommit({ owner, repo, commit_sha: head })
    const treeEntries = []
    for (const [path, content] of files) {
      const { data: blob } = await api.git.createBlob({
        owner, repo, content, encoding: 'utf-8',
      })
      treeEntries.push({ path, mode: '100644', type: 'blob', sha: blob.sha })
    }
    const { data: tree } = await api.git.createTree({ owner, repo, base_tree: parent.tree.sha, tree: treeEntries })
    const { data: commit } = await api.git.createCommit({
      owner, repo, message: 'chore(release): publish app updates',
      tree: tree.sha, parents: [head],
    })
    try {
      await api.git.updateRef({ owner, repo, ref: 'heads/master', sha: commit.sha, force: false })
      return
    } catch (error) {
      if (attempt === 2 || ![409, 422].includes(error.status)) throw error
      const { data: current } = await api.git.getRef({ owner, repo, ref: 'heads/master' })
      if (current.object.sha === head) throw error
    }
  }
}
