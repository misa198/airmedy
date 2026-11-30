import type { Metadata, Viewport } from 'next'
import Link from 'next/link'
import SiteHeader from './SiteHeader'
import { repository } from './downloads'
import './globals.css'
import './App.css'

const title = 'Airmedy — A home for your music'
const description = 'Airmedy is a native Mac music player and library manager with an Android companion for listening to your own music offline.'
const socialImage = {
  url: '/airmedy-social.jpg',
  type: 'image/jpeg',
  width: 1200,
  height: 630,
  alt: 'Airmedy’s “A home for your music” homepage showing the player with album artwork and synced lyrics across Mac and Android devices.',
}

export const metadata: Metadata = {
  metadataBase: new URL('https://airmedy.pages.dev/'),
  title: { default: title, template: '%s · Airmedy' },
  description,
  icons: { icon: '/favicon.ico' },
  openGraph: { type: 'website', siteName: 'Airmedy', locale: 'en_US', url: '/', title, description, images: [socialImage] },
  twitter: { card: 'summary_large_image', title, description, images: [socialImage] },
}

export const viewport: Viewport = { themeColor: '#fbf6ef' }

export default function RootLayout({ children }: Readonly<{ children: React.ReactNode }>) {
  return (
    <html lang="en">
      <body>
        <a className="skip-link" href="#main-content">Skip to content</a>
        <SiteHeader />
        <main id="main-content" tabIndex={-1}>{children}</main>
        <footer className="site-footer">
          <div className="shell flex flex-wrap items-center justify-between gap-5">
            <Link href="/" className="brand">Airmedy</Link>
            <nav aria-label="Footer navigation" className="flex flex-wrap gap-x-5 gap-y-2">
              <Link href="/developer">Developer</Link>
              <Link href="/faq">FAQ</Link>
              <Link href="/sponsor">Sponsor</Link>
              <a href={repository} target="_blank" rel="noopener noreferrer">Source code</a>
              <a href={repository + '/issues'} target="_blank" rel="noopener noreferrer">Support</a>
              <a href={repository + '/blob/HEAD/LICENSE'} target="_blank" rel="noopener noreferrer">GPL-3.0</a>
            </nav>
          </div>
        </footer>
      </body>
    </html>
  )
}
