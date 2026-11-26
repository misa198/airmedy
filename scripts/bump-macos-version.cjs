const projectPath = 'Airmedy.xcodeproj/project.xcproj'
const versionPattern = /^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)$/
const tagPrefix = 'refs/tags/macos-v'

function readAppTarget(source) {
  const target = source.match(/^      "name": "Airmedy",\n[\s\S]*?(?=^    \}, \{)/m)?.[0]
  const marketing = target?.match(/^        "MARKETING_VERSION": "([^"]+)",$/m)
  const build = target?.match(/^        "CURRENT_PROJECT_VERSION": "([1-9]\d*)",$/m)
  if (!versionPattern.test(marketing?.[1]) || !build) throw new Error('Could not read the macOS app target version')
  return { target, marketing, build }
}

function requireCurrentVersion(version, previousVersion) {
  const previous = previousVersion.split('.').map(BigInt)
  const next = version.split('.').map(BigInt)
  const firstDifference = next.findIndex((part, index) => part !== previous[index])
  if (firstDifference !== -1 && next[firstDifference] < previous[firstDifference]) {
    throw new Error(`macOS version ${version} is older than ${previousVersion}`)
  }
}

function bumpProject(source, { target, marketing, build }, version, now, previousTaggedBuild) {
  const day = now.toISOString().slice(2, 10).replaceAll('-', '')
  const firstBuildToday = BigInt(`${day}01`)
  const branchBuild = BigInt(build[1])
  const nextBuild = (branchBuild > previousTaggedBuild ? branchBuild : previousTaggedBuild) + 1n
  const buildNumber = nextBuild > firstBuildToday ? nextBuild : firstBuildToday
  if (buildNumber > firstBuildToday + 98n) {
    throw new Error(`No increasing build number is available for UTC date ${day}`)
  }

  const updated = target.replace(marketing[0], `        "MARKETING_VERSION": "${version}",`)
    .replace(build[0], `        "CURRENT_PROJECT_VERSION": "${buildNumber}",`)
  return source.replace(target, () => updated)
}

module.exports = async function bumpMacOSVersion({ github, context, version, now = new Date() }) {
  if (!versionPattern.test(version)) throw new Error('Enter macOS version X.Y.Z')

  const { owner, repo } = context.repo
  const git = github.rest.git
  const tag = `macos-v${version}`
  const tagRef = `${tagPrefix}${version}`
  const { data: tags } = await git.listMatchingRefs({ owner, repo, ref: 'tags/macos-v' })
  if (tags.some(({ ref }) => ref === tagRef)) throw new Error(`Tag already exists: ${tag}`)

  const { data: branch } = await git.getRef({ owner, repo, ref: 'heads/master' })
  const head = branch.object.sha
  const readProject = async ref => {
    const { data } = await github.rest.repos.getContent({ owner, repo, path: projectPath, ref })
    return Buffer.from(data.content, 'base64').toString('utf8')
  }
  const source = await readProject(head)
  const project = readAppTarget(source)
  requireCurrentVersion(version, project.marketing[1])

  // A release tag can outlive a rewrite of main and its build number must stay reserved.
  let previousTaggedBuild = 0n
  for (const { ref } of tags) {
    const taggedVersion = ref.slice(tagPrefix.length)
    if (!versionPattern.test(taggedVersion)) continue
    requireCurrentVersion(version, taggedVersion)
    const taggedBuild = BigInt(readAppTarget(await readProject(ref)).build[1])
    if (taggedBuild > previousTaggedBuild) previousTaggedBuild = taggedBuild
  }

  const { data: parent } = await git.getCommit({ owner, repo, commit_sha: head })
  const message = `chore(macos): bump version to ${version}`
  let commit = head
  // A rerun can finish tagging when the bump commit succeeded before tag creation failed.
  if (parent.message.trim() !== message || !parent.verification?.verified ||
      project.marketing[1] !== version || BigInt(project.build[1]) <= previousTaggedBuild) {
    const updated = bumpProject(source, project, version, now, previousTaggedBuild)
    const result = await github.graphql(`mutation ($input: CreateCommitOnBranchInput!) {
      createCommitOnBranch(input: $input) { commit { oid } }
    }`, {
      input: {
        branch: { repositoryNameWithOwner: `${owner}/${repo}`, branchName: 'master' },
        expectedHeadOid: head,
        message: { headline: message },
        fileChanges: { additions: [{ path: projectPath, contents: Buffer.from(updated).toString('base64') }] },
      },
    })
    commit = result.createCommitOnBranch.commit.oid
  }

  const { data: annotated } = await git.createTag({
    owner, repo, tag, message: `macOS release ${version}`, object: commit, type: 'commit',
  })
  await git.createRef({ owner, repo, ref: tagRef, sha: annotated.sha })
  return tag
}
