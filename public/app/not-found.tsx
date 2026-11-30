import Link from 'next/link'

export default function NotFound() {
  return (
    <section className="shell download">
      <h1>Page not found.</h1>
      <Link className="button primary mt-8" href="/">Back to Airmedy</Link>
    </section>
  )
}
