import Link from 'next/link'
import { notFound } from 'next/navigation'
import MarkdownContent from '../../MarkdownContent'
import { questions } from '../questions'
import '../../Faq.css'

export const metadata = { title: 'FAQ' }

export function generateStaticParams() {
  return questions.map(({ slug }) => ({ slug }))
}

export default async function FaqQuestion({ params }: { params: Promise<{ slug: string }> }) {
  const { slug } = await params
  const question = questions.find(entry => entry.slug === slug)
  if (!question) notFound()

  return (
    <section className="shell faq faq-detail">
      <Link className="nav-link" href="/faq">← All questions</Link>
      <h1>{question.title}</h1>
      <MarkdownContent body={question.body} />
    </section>
  )
}
