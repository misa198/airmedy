import { lazy, Suspense, useEffect, useRef, useState } from 'react'
import { Link, NavLink, Route, Routes, useLocation } from 'react-router-dom'
import { loadAndroidRelease, loadMacRelease, releases, repository } from './downloads'
import type { DownloadRelease } from './downloads'
import './App.css'

const Developer = lazy(() => import('./Developer'))
const Faq = lazy(() => import('./Faq'))

const pageTitles: Record<string, string> = {
  '/developer': 'Developer',
  '/download': 'Download',
  '/faq': 'FAQ',
  '/sponsor': 'Sponsor',
}

function Home() {
  return (
    <>
      <section className="hero">
        <div className="shell hero-copy">
          <p className="eyebrow">Native on Mac · Companion for Android</p>
          <h1>A home for<br /> <em>your music.</em></h1>
          <p className="hero-description">
            Rediscover the collection you made yours. Airmedy brings your local music,
            playlists, and lyrics together in one offline player.
          </p>
          <div className="flex flex-wrap items-center justify-center gap-3">
            <Link className="button primary" to="/download">
              Get Airmedy <span aria-hidden="true">↓</span>
            </Link>
            <a className="button secondary" href="#features">Explore features</a>
          </div>
        </div>
        <figure className="hero-image">
          <img
            src="/images/devices.webp"
            alt="Airmedy playing music with synchronized lyrics on a Mac and Android devices"
            width="5876"
            height="2718"
            fetchPriority="high"
          />
        </figure>
      </section>

      <section id="features" className="shell features" aria-labelledby="features-title">
        <div className="section-intro">
          <p className="eyebrow">The listening experience</p>
          <h2 id="features-title">From your first track<br className="hidden sm:block" /> to your next favorite.</h2>
        </div>

        <article className="feature">
          <div className="feature-copy">
            <p className="eyebrow">Playback</p>
            <h3>Album art that comes to life.</h3>
            <p>With <strong>Living Artwork</strong> on Mac, colors from the album cover flow behind the player as an animated gradient. Sing along with timed lyrics, with translations in multiple languages and romanization when available.</p>
          </div>
          <div className="feature-gallery player-gallery">
            <figure>
              <img src="/images/fullscreen-player.webp" alt="Fullscreen player on Mac showing timed Korean lyrics, romanization, and English translation over a gradient drawn from the album artwork" width="1794" height="1162" loading="lazy" />
              <figcaption>Fullscreen Player on Mac</figcaption>
            </figure>
            <figure className="mini-player-preview">
              <img src="/images/mini-player.webp" alt="Mini Player with album artwork and timed lyrics" width="432" height="898" loading="lazy" />
              <figcaption>Mini Player</figcaption>
            </figure>
            <figure>
              <img className="phone-screenshot" src="/images/fullscreen-player-android.webp" alt="The same track playing in the Android companion" width="1080" height="2520" loading="lazy" />
              <figcaption>Now Playing on Android</figcaption>
            </figure>
          </div>
          <div className="mt-5 text-center">
            <h4 id="lyrics-formats-title">Supported lyrics formats</h4>
            <ul className="formats flex flex-wrap justify-center gap-2" aria-labelledby="lyrics-formats-title">
              {[
                'TTML (.ttml)', 'Lyricify Quick Export (.lqe)', 'Lyricify Syllable (.lys)',
                'NetEase YRC (.yrc)', 'QQ QRC, plain-text format (.qrc)', 'SPL (.spl)',
                'LRC and Enhanced LRC (.lrc)', 'Lyricify Lines (.lyl)', 'Plain text (.txt)',
              ].map((format) => <li key={format}>{format}</li>)}
            </ul>
          </div>
        </article>

        <article className="feature">
          <div className="feature-copy">
            <p className="eyebrow">Sound Controls</p>
            <h3>Shape the way it sounds.</h3>
            <p>Fine-tune the sound with a 10-band equalizer, preamp, and stereo width controls. Listen gaplessly or crossfade between tracks, and use volume normalization to keep loudness steady.</p>
          </div>
          <div className="feature-gallery sound-controls-gallery">
            <figure>
              <img src="/images/eq.webp" alt="Equalizer with 10 frequency bands, preamp, and stereo width controls" width="752" height="670" loading="lazy" />
              <figcaption>10-band Equalizer</figcaption>
            </figure>
            <figure>
              <img src="/images/playback-setting.webp" alt="Playback Settings showing a four-second crossfade and volume normalization at −14 LUFS" width="1794" height="1162" loading="lazy" />
              <figcaption>Crossfade and Volume Normalization</figcaption>
            </figure>
          </div>
        </article>

        <article className="feature">
          <div className="feature-copy">
            <p className="eyebrow">Library &amp; Insights</p>
            <h3>Get to know your collection.</h3>
            <p>Add your music folders, browse by artist or album, and edit tags and artwork. See how your library grows, what you play most, and how much time you spend listening.</p>
          </div>
          <div className="feature-gallery desktop-gallery library-gallery">
            <figure>
              <img src="/images/library.webp" alt="Tracks view with album artwork and metadata columns" width="2032" height="1162" loading="lazy" />
              <figcaption>Track Library</figcaption>
            </figure>
            <figure>
              <img src="/images/insight.webp" alt="Listening Insights dashboard with library growth, audio quality, and listening history charts" width="1794" height="1162" loading="lazy" />
              <figcaption>Listening Insights</figcaption>
            </figure>
          </div>
          <ul className="formats flex flex-wrap justify-center gap-2" aria-label="Supported audio formats on macOS">
            {[
              'MP3', 'FLAC', 'AAC / ALAC (M4A)', 'WAV', 'Ogg Vorbis',
              'Opus', 'AIFF', 'Monkey’s Audio (APE)', 'WavPack', 'DSD',
            ].map((format) => <li key={format}>{format}</li>)}
          </ul>
        </article>

        <article className="feature">
          <div className="feature-copy">
            <p className="eyebrow">Smart Playlists</p>
            <h3>Playlists that find their own tracks.</h3>
            <p>Build a playlist from rules like genre and release year, or use mood and energy to find tracks that feel right. Turn on live updating to pick up new matches as your library grows.</p>
          </div>
          <div className="feature-gallery desktop-gallery playlists-gallery">
            <figure>
              <img src="/images/smart-playlist-rule-base.webp" alt="Smart Playlist editor filtering pop tracks by release year" width="1794" height="1162" loading="lazy" />
              <figcaption>Rule-based playlists</figcaption>
            </figure>
            <figure>
              <img src="/images/smart-playlist-mood-base.webp" alt="Mood playlist editor with a mood chart and audio feature ranges" width="1794" height="1162" loading="lazy" />
              <figcaption>Mood-based playlists</figcaption>
            </figure>
          </div>
        </article>

        <article className="feature">
          <div className="feature-copy">
            <p className="eyebrow">Android Sync</p>
            <h3>Take your library with you.</h3>
            <p>Scan the pairing code, then sync your whole library or selected playlists over your local network. The music you download is ready to play offline.</p>
          </div>
          <div className="feature-gallery desktop-gallery sync-gallery">
            <figure>
              <img src="/images/android-sync-devices.webp" alt="Mac settings showing the pairing QR code and trusted Android devices" width="1794" height="1162" loading="lazy" />
              <figcaption>Pair your phone</figcaption>
            </figure>
            <figure>
              <img src="/images/android-sync-device.webp" alt="The Android device’s sync settings on Mac, with a selected playlist and completed progress" width="1794" height="1162" loading="lazy" />
              <figcaption>Choose what to sync</figcaption>
            </figure>
            <figure>
              <img className="phone-screenshot" src="/images/android-sync-mobile.webp" alt="Android Sync screen showing a connected Mac and completed library sync" width="1080" height="2520" loading="lazy" />
              <figcaption>Ready on Android</figcaption>
            </figure>
          </div>
        </article>

        <article className="feature text-center">
          <div className="feature-copy">
            <p className="eyebrow">Plugins</p>
            <h3>Extend Airmedy with plugins.</h3>
            <p>Add new sources for lyrics and artist artwork with Lua plugins for Mac. Open <strong>Settings → Integrations</strong> and choose <strong>Install ZIP</strong>.</p>
          </div>
          <Link className="button secondary" to="/developer">Build a plugin <span aria-hidden="true">→</span></Link>
        </article>
      </section>

      <section className="closing">
        <div className="shell">
          <h2>Make time for a good listen.</h2>
          <Link className="button primary" to="/download">Get Airmedy <span aria-hidden="true">↓</span></Link>
        </div>
      </section>
    </>
  )
}

type DownloadState = DownloadRelease | 'loading' | 'unavailable' | 'error'

function useDownload(load: (signal: AbortSignal) => Promise<DownloadRelease | null>) {
  const [release, setRelease] = useState<DownloadState>('loading')

  useEffect(() => {
    const controller = new AbortController()
    load(controller.signal).then(
      result => {
        if (!controller.signal.aborted) setRelease(result ?? 'unavailable')
      },
      () => {
        if (!controller.signal.aborted) setRelease('error')
      },
    )
    return () => controller.abort()
  }, [load])

  return release
}

function DownloadLinks({ release }: { release: DownloadState }) {
  const status = {
    loading: 'Checking for a release…',
    unavailable: 'Download coming soon.',
    error: 'Could not load the download link.',
  }

  return (
    <div className="download-actions">
      <p role="status">{typeof release === 'string' ? status[release] : `Version ${release.version}`}</p>
      {typeof release !== 'string' && (
        <div className="download-buttons grid gap-2">
          {release.files.map((file, index) => (
            <a className={index === 0 ? 'button primary' : 'button secondary'} key={file.label} href={file.href} target="_blank" rel="noopener noreferrer">
              <svg aria-hidden="true" className="shrink-0" width="16" height="16" viewBox="0 0 16 16" fill="none" stroke="currentColor" strokeWidth="1.5" strokeLinecap="round" strokeLinejoin="round">
                <path d="M8 2v8m-3-3 3 3 3-3M3 11v2.5h10V11" />
              </svg>
              {file.label}
            </a>
          ))}
        </div>
      )}
    </div>
  )
}

function previewDownload(...labels: string[]): DownloadRelease {
  return { version: '2.0.0 (preview)', files: labels.map(label => ({ label, href: releases })) }
}

function Download() {
  const { search } = useLocation()
  const preview = import.meta.env.DEV && new URLSearchParams(search).has('preview')
  const mac = useDownload(loadMacRelease)
  const android = useDownload(loadAndroidRelease)

  return (
    <section className="shell download">
      <p className="eyebrow">Download</p>
      <h1>Get <em>Airmedy.</em></h1>
      <p className="hero-description">Find the Mac player and its Android companion on GitHub Releases.</p>
      <div className="download-grid grid gap-4 sm:grid-cols-2">
        <article>
          <p className="eyebrow">macOS 26 or later</p>
          <h2>For Mac</h2>
          <p>Browse your collection, manage playlists, and play the music on your Mac.</p>
          <DownloadLinks release={preview ? previewDownload('Apple silicon', 'Intel') : mac} />
        </article>
        <article>
          <p className="eyebrow">Android 12 or later</p>
          <h2>For Android</h2>
          <p>Pair with your Mac to sync your library and listen offline on your phone.</p>
          <DownloadLinks release={preview ? previewDownload('APK (ARM64)') : android} />
        </article>
      </div>
      <a className="button secondary" href={releases} target="_blank" rel="noopener noreferrer">Browse releases on GitHub <span aria-hidden="true">↗</span></a>
    </section>
  )
}

function Sponsor() {
  return (
    <section className="shell sponsor">
      <img className="mx-auto mb-6" src="/images/app-icon.webp" alt="" width="80" height="80" />
      <h1>Support <em>Airmedy.</em></h1>
      <p className="hero-description">
        Airmedy is an independent, open-source project. If you enjoy listening with it,
        you can support its development with a donation.
      </p>
      <a className="button primary" href="https://paypal.me/thanhvc198" target="_blank" rel="noopener noreferrer">
        Donate with PayPal <span aria-hidden="true">↗</span>
      </a>
    </section>
  )
}

function NotFound() {
  return (
    <section className="shell download">
      <h1>Page not found.</h1>
      <Link className="button primary mt-8" to="/">Back to Airmedy</Link>
    </section>
  )
}

function SiteHeader() {
  const [menuOpen, setMenuOpen] = useState(false)
  const menuButton = useRef<HTMLButtonElement>(null)
  const closeMenu = () => setMenuOpen(false)

  return (
    <header className="site-header">
      <div className="shell flex items-center justify-between">
        <Link to="/" className="brand flex items-center gap-2" onClick={closeMenu}>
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
            <Link className="nav-link" to="/#features" onClick={closeMenu}>Features</Link>
            <NavLink className="nav-link" to="/faq" onClick={closeMenu}>FAQ</NavLink>
            <NavLink className="nav-link" to="/developer" onClick={closeMenu}>Developer</NavLink>
            <a className="nav-link" href={repository} target="_blank" rel="noopener noreferrer" onClick={closeMenu}>GitHub</a>
            <NavLink className="nav-link" to="/sponsor" onClick={closeMenu}>Sponsor</NavLink>
          </div>
          <NavLink className="nav-download" to="/download" onClick={closeMenu}>Download <span aria-hidden="true">↓</span></NavLink>
        </nav>
      </div>
    </header>
  )
}

function App() {
  const { pathname, hash, key } = useLocation()

  useEffect(() => {
    const path = pathname.replace(/\/+$/, '').toLowerCase()
    const section = path.replace(/^(\/(?:developer|faq))\/[^/]+$/, '$1')
    document.title = path === ''
      ? 'Airmedy — A home for your music'
      : (pageTitles[section] ?? 'Page not found') + ' · Airmedy'

    if (hash === '#features') {
      document.getElementById('features')?.scrollIntoView()
    } else if (!hash) {
      window.scrollTo({ top: 0, behavior: 'instant' })
    }
  }, [pathname, hash, key])

  return (
    <>
      <a className="skip-link" href="#main-content">Skip to content</a>
      <SiteHeader />
      <main id="main-content" tabIndex={-1}>
        <Routes>
          <Route path="/" element={<Home />} />
          <Route path="/developer/:slug?" element={<Suspense fallback={<p className="shell py-12" role="status">Loading guides…</p>}><Developer /></Suspense>} />
          <Route path="/download" element={<Download />} />
          <Route path="/faq/:slug?" element={<Suspense fallback={<p className="shell py-12" role="status">Loading FAQ…</p>}><Faq /></Suspense>} />
          <Route path="/sponsor" element={<Sponsor />} />
          <Route path="*" element={<NotFound />} />
        </Routes>
      </main>
      <footer className="site-footer">
        <div className="shell flex flex-wrap items-center justify-between gap-5">
          <Link to="/" className="brand">Airmedy</Link>
          <nav aria-label="Footer navigation" className="flex flex-wrap gap-x-5 gap-y-2">
            <Link to="/developer">Developer</Link>
            <Link to="/faq">FAQ</Link>
            <Link to="/sponsor">Sponsor</Link>
            <a href={repository} target="_blank" rel="noopener noreferrer">Source code</a>
            <a href={repository + '/issues'} target="_blank" rel="noopener noreferrer">Support</a>
            <a href={repository + '/blob/HEAD/LICENSE'} target="_blank" rel="noopener noreferrer">GPL-3.0</a>
          </nav>
        </div>
      </footer>
    </>
  )
}

export default App
