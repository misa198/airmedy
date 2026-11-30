import MarkdownContent from '../MarkdownContent'
import { questions } from './questions'
import '../Faq.css'

export const metadata = { title: 'FAQ' }

export default function Faq() {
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
