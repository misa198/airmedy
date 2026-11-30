'use client'

import { useRef, useState } from 'react'
import Link from 'next/link'
import { usePathname } from 'next/navigation'
import { repository } from './downloads'

export default function SiteHeader() {
  const pathname = usePathname().replace(/\/+$/, '')
  const activeLink = (href: string, className: string) => {
    const active = pathname === href || pathname.startsWith(href + '/')
    return {
      href,
      className: active ? className + ' active' : className,
      'aria-current': active ? 'page' as const : undefined,
    }
  }
  const [menuOpen, setMenuOpen] = useState(false)
  const menuButton = useRef<HTMLButtonElement>(null)
  const closeMenu = () => setMenuOpen(false)

  return (
    <header className="site-header">
      <div className="shell flex items-center justify-between">
        <Link href="/" className="brand flex items-center gap-2" onClick={closeMenu}>
          <img src="/images/app-icon.webp" alt="" width="38" height="38" />
          Airmedy
        </Link>
        <nav
          aria-label="Main navigation"
          className="site-navigation"
          onBlur={event => {
            if (!event.currentTarget.contains(event.relatedTarget)) closeMenu()
          }}
          onKeyDown={event => {
            if (event.key !== 'Escape' || !menuOpen) return
            event.preventDefault()
            closeMenu()
            menuButton.current?.focus()
          }}
        >
          <button
            type="button"
            className="nav-download nav-menu-toggle"
            ref={menuButton}
            aria-label={menuOpen ? 'Close navigation' : 'Open navigation'}
            aria-expanded={menuOpen}
            aria-controls="site-nav-links"
            onClick={() => setMenuOpen(open => !open)}
          >
            <svg aria-hidden="true" width="18" height="18" viewBox="0 0 18 18" fill="none" stroke="currentColor" strokeWidth="1.5" strokeLinecap="round">
              <path d={menuOpen ? 'M4 4l10 10M14 4 4 14' : 'M2 4h14M2 9h14M2 14h14'} />
            </svg>
          </button>
          <div id="site-nav-links" className="site-nav-links" data-open={menuOpen}>
            <Link className="nav-link" href="/#features" onClick={closeMenu}>Features</Link>
            <Link {...activeLink('/faq', 'nav-link')} onClick={closeMenu}>FAQ</Link>
            <Link {...activeLink('/developer', 'nav-link')} onClick={closeMenu}>Developer</Link>
            <a className="nav-link" href={repository} target="_blank" rel="noopener noreferrer" onClick={closeMenu}>GitHub</a>
            <Link {...activeLink('/sponsor', 'nav-link')} onClick={closeMenu}>Sponsor</Link>
          </div>
          <Link {...activeLink('/download', 'nav-download')} onClick={closeMenu}>Download <span aria-hidden="true">↓</span></Link>
        </nav>
      </div>
    </header>
  )
}
