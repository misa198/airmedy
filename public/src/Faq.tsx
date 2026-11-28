import { Link, useParams } from 'react-router-dom'
import MarkdownContent from './MarkdownContent'
import './Faq.css'

const files = import.meta.glob<string>(
  ['./content/faq/*.md', './content/faq/*/index.md'],
  { eager: true, query: '?raw', import: 'default' },
)

const questions = Object.entries(files)
  .sort(([left], [right]) => left.localeCompare(right, 'en', { numeric: true }))
  .map(([path, source]) => {
    const slug = path.slice('./content/faq/'.length).replace(/(?:\/index)?\.md$/, '').replace(/^\d+-/, '')
    const markdown = source.trim()
    const heading = /^# +([^\r\n]+)(?:\r?\n|$)/.exec(markdown)
    return {
      slug,
      title: heading ? heading[1].trim() : slug.replaceAll('-', ' '),
      body: heading ? markdown.slice(heading[0].length).trimStart() : markdown,
    }
  })

export default function Faq() {
  const { slug } = useParams()
  const question = slug ? questions.find(entry => entry.slug === slug) : undefined

  if (slug) {
    return (
      <section className="shell faq faq-detail">
        <Link className="nav-link" to="/faq">← All questions</Link>
        <h1>{question?.title ?? 'Question not found.'}</h1>
        {question && <MarkdownContent body={question.body} />}
      </section>
    )
  }

  return (
    <section className="shell faq">
      <div className="faq-intro">
        <h1>Frequently asked <em>questions.</em></h1>
      </div>
      <div className="faq-list">
        {questions.map(question => (
          <details key={question.slug}>
            <summary>{question.title}</summary>
            <MarkdownContent body={question.body} />
          </details>
        ))}
      </div>
    </section>
  )
}
