import Developer, { guides } from '../Developer'

export const metadata = { title: 'Developer' }

export function generateStaticParams() {
  return guides.map(({ slug }) => ({ slug }))
}

export default async function GuidePage({ params }: { params: Promise<{ slug: string }> }) {
  const { slug } = await params
  return <Developer slug={slug} />
}
