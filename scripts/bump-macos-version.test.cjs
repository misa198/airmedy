const { test } = require('node:test')
const assert = require('node:assert/strict')
const { readFileSync } = require('node:fs')
const { join } = require('node:path')
const bump = require('./bump-macos-version.cjs')

const path = 'Airmedy.xcodeproj/project.xcproj'
const project = readFileSync(join(__dirname, '..', path), 'utf8')
const version = project.match(/"MARKETING_VERSION": "([^"]+)"/)[1]
const build = project.match(/"CURRENT_PROJECT_VERSION": "([^"]+)"/)[1]
const next = `${version.slice(0, version.lastIndexOf('.') + 1)}${BigInt(version.split('.')[2]) + 1n}`

function fixture(previousBuild = '1', now = new Date('2026-11-26T22:30:00Z')) {
  const state = { taggedBuilds: {}, stale: false, committed: null, parent: { message: 'Previous commit' } }
  const git = {
    async getRef({ ref }) {
      if (ref === 'heads/master') return { data: { object: { sha: 'head' } } }
      throw Object.assign(new Error('Missing tag'), { status: 404 })
    },
    async listMatchingRefs({ ref }) {
      assert.equal(ref, 'tags/macos-v')
      return { data: Object.keys(state.taggedBuilds).map(version => ({ ref: `refs/tags/macos-v${version}` })) }
    },
    async getCommit({ commit_sha }) {
      assert.equal(commit_sha, 'head')
      return { data: state.parent }
    },
    async createTag(args) {
      state.tag = args
      return { data: { sha: 'annotated-tag' } }
    },
    async createRef(args) { state.ref = args },
  }
  const github = { rest: { git, repos: {
    async getContent({ path: actualPath, ref }) {
      assert.equal(actualPath, path)
      const taggedVersion = ref === 'head' ? version : ref.replace('refs/tags/macos-v', '')
      const buildAtRef = ref === 'head' ? previousBuild : state.taggedBuilds[taggedVersion]
      assert.ok(buildAtRef, `Unexpected project ref: ${ref}`)
      const source = project
        .replace(`"MARKETING_VERSION": "${version}"`, `"MARKETING_VERSION": "${taggedVersion}"`)
        .replace(`"CURRENT_PROJECT_VERSION": "${build}"`, `"CURRENT_PROJECT_VERSION": "${buildAtRef}"`)
      return { data: { content: Buffer.from(source).toString('base64') } }
    },
  } }, async graphql(_, { input }) {
    if (state.stale) throw new Error('Expected branch head has changed')
    state.committed = input
    return { createCommitOnBranch: { commit: { oid: 'bump-commit' } } }
  } }
  return { state, run: version => bump({ github, context: { repo: { owner: 'misa198', repo: 'airmedy' } }, version, now }) }
}

function committedProject(state) {
  return Buffer.from(state.committed.fileChanges.additions[0].contents, 'base64').toString('utf8')
}

test('bumps only the app target and tags the new branch commit', async () => {
  const { state, run } = fixture()
  const tag = await run(next)
  assert.equal(tag, `macos-v${next}`)
  const { additions } = state.committed.fileChanges
  assert.equal(additions.length, 1)
  assert.equal(additions[0].path, path)
  assert.equal(committedProject(state), project
    .replace(`"MARKETING_VERSION": "${version}"`, `"MARKETING_VERSION": "${next}"`)
    .replace(`"CURRENT_PROJECT_VERSION": "${build}"`, '"CURRENT_PROJECT_VERSION": "26112601"'))
  assert.equal(state.committed.expectedHeadOid, 'head')
  assert.deepEqual(state.committed.branch, { repositoryNameWithOwner: 'misa198/airmedy', branchName: 'master' })
  assert.equal(state.tag.object, 'bump-commit')
  assert.equal(state.ref.ref, `refs/tags/macos-v${next}`)
  assert.equal(state.ref.sha, 'annotated-tag')
})

test('increments the sequence for a second build on the same UTC day', async () => {
  const { state, run } = fixture('26112601')
  await run(next)
  assert.match(committedProject(state), /"CURRENT_PROJECT_VERSION": "26112602"/)
})

test('continues the sequence from prior tags when main has lost its bump commit', async () => {
  const { state, run } = fixture()
  state.taggedBuilds = { '1.9.0': '26112602', [version]: '26112601' }
  await run(next)
  assert.match(committedProject(state), /"CURRENT_PROJECT_VERSION": "26112603"/)
})

test('starts a new sequence on the next UTC day', async () => {
  const { state, run } = fixture('26112699', new Date('2026-11-27T00:00:00Z'))
  await run(next)
  assert.match(committedProject(state), /"CURRENT_PROJECT_VERSION": "26112701"/)
})

test('refuses to reuse a build number when the day is exhausted or the date goes backward', async () => {
  for (const previous of ['26112699', '26112701']) {
    const { state, run } = fixture(previous)
    await assert.rejects(run(next), /No increasing build number/)
    assert.equal(state.committed, null)
  }
})

test('can tag the checked-in version for the first release', async () => {
  const { state, run } = fixture()
  await run(version)
  assert.equal(state.tag.tag, `macos-v${version}`)
  assert.ok(state.committed)
})

test('completes a pending tag after a verified version bump', async () => {
  const { state, run } = fixture()
  state.parent = { message: `chore(macos): bump version to ${version}`, verification: { verified: true } }
  await run(version)
  assert.equal(state.committed, null)
  assert.equal(state.tag.object, 'head')
})

test('replaces a pending bump if its build already exists in another tag', async () => {
  const { state, run } = fixture('26112601')
  state.parent = { message: `chore(macos): bump version to ${version}`, verification: { verified: true } }
  state.taggedBuilds = { '1.9.0': '26112601' }
  await run(version)
  assert.match(committedProject(state), /"CURRENT_PROJECT_VERSION": "26112602"/)
  assert.equal(state.tag.object, 'bump-commit')
})

test('rejects invalid versions, old versions, existing tags and stale branch heads', async () => {
  const { state, run } = fixture()
  await assert.rejects(run('macos-v2.0.0'), /Enter macOS version/)
  await assert.rejects(run('1.0.0'), /older than/)
  state.taggedBuilds[next] = '26112601'
  await assert.rejects(run(next), /Tag already exists/)
  await assert.rejects(run(version), /older than/)
  state.taggedBuilds = {}
  state.stale = true
  await assert.rejects(run(next), /branch head has changed/)
  assert.equal(state.committed, null)
  assert.equal(state.ref, undefined)
})
