const files = import.meta.glob<string>(
  ['../content/faq/*.md', '../content/faq/*/index.md'],
  { eager: true, query: '?raw', import: 'default' },
)

export const questions = Object.entries(files)
  .sort(([left], [right]) => left.localeCompare(right, 'en', { numeric: true }))
  .map(([path, source]) => {
    const slug = path.slice('../content/faq/'.length).replace(/(?:\/index)?\.md$/, '').replace(/^\d+-/, '')
    const markdown = source.trim()
    const heading = /^# +([^\r\n]+)(?:\r?\n|$)/.exec(markdown)
    return {
      slug,
      title: heading ? heading[1].trim() : slug.replaceAll('-', ' '),
      body: heading ? markdown.slice(heading[0].length).trimStart() : markdown,
    }
  })
