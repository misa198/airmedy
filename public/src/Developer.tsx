import { Children, isValidElement, useEffect } from 'react'
import type { ReactNode } from 'react'
import { NavLink, useLocation, useParams } from 'react-router-dom'
import overview from '../../docs/plugins/plugin.md?raw'
import lyrics from '../../docs/plugins/lyrics-provider.md?raw'
import artwork from '../../docs/plugins/artist-artwork-provider.md?raw'
import { repository } from './downloads'
import MarkdownContent from './MarkdownContent'
import './Developer.css'

const guides = [
  { slug: 'plugin', label: 'Overview', href: '/developer', body: overview },
  { slug: 'lyrics-provider', label: 'Lyrics provider', href: '/developer/lyrics-provider', body: lyrics },
  { slug: 'artist-artwork-provider', label: 'Artist artwork provider', href: '/developer/artist-artwork-provider', body: artwork },
]

function resolveGuideLink(href: string) {
  const [file, fragment] = href.split('#', 2)
  const guide = guides.find(entry => file === `${entry.slug}.md`)
  if (guide) return guide.href + (fragment ? `#${fragment}` : '')
  if (href.startsWith('../../')) return new URL(href, `${repository}/blob/HEAD/docs/plugins/`).href
  return href
}

function headingText(children: ReactNode): string {
  return Children.toArray(children).map(child => {
    if (typeof child === 'string' || typeof child === 'number') return String(child)
    return isValidElement<{ children?: ReactNode }>(child) ? headingText(child.props.children) : ''
  }).join('')
}

function headingId(children: ReactNode) {
  return headingText(children).toLowerCase().replace(/[^a-z0-9 -]/g, '').trim().replace(/ +/g, '-')
}

export default function Developer() {
  const { slug = 'plugin' } = useParams()
  const { hash, key } = useLocation()
  const guide = guides.find(entry => entry.slug === slug)

  useEffect(() => {
    if (hash) document.getElementById(hash.slice(1))?.scrollIntoView()
  }, [hash, key])

  return (
    <section className="shell developer">
      <nav className="developer-nav flex flex-wrap gap-2" aria-label="Plugin guides">
        {guides.map(entry => <NavLink end className="nav-download" key={entry.slug} to={entry.href}>{entry.label}</NavLink>)}
      </nav>
      {guide
        ? <MarkdownContent
            body={guide.body}
            resolveLink={resolveGuideLink}
            components={{
              h2: ({ children }) => <h2 id={headingId(children)}>{children}</h2>,
              h3: ({ children }) => <h3 id={headingId(children)}>{children}</h3>,
            }}
          />
        : <h1>Guide not found.</h1>}
    </section>
  )
}
