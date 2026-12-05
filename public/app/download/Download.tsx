'use client'

import { useEffect, useState } from 'react'
import { useSearchParams } from 'next/navigation'
import { loadAndroidRelease, loadIOSRelease, loadMacRelease, releases } from '../downloads'
import type { DownloadRelease } from '../downloads'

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

function Download({ preview = false }: { preview?: boolean }) {
  const mac = useDownload(loadMacRelease)
  const android = useDownload(loadAndroidRelease)
  const ios = useDownload(loadIOSRelease)

  return (
    <section className="shell download">
      <p className="eyebrow">Download</p>
      <h1>Get <em>Airmedy.</em></h1>
      <p className="hero-description">Download Airmedy for Mac, Android, and iOS from GitHub Releases.</p>
      <div className="download-grid grid gap-4 md:grid-cols-3">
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
        <article>
          <p className="eyebrow">iOS 26.1 or later</p>
          <h2>For iOS</h2>
          <p><strong>Sideloading required.</strong> Airmedy for iOS is not distributed through the App Store. Download the unsigned IPA and install it yourself with a tool such as AltStore or SideStore.</p>
          <DownloadLinks release={preview ? previewDownload('Download unsigned IPA') : ios} />
        </article>
      </div>
      <a className="button secondary" href={releases} target="_blank" rel="noopener noreferrer">Browse releases on GitHub <span aria-hidden="true">↗</span></a>
    </section>
  )
}

function DownloadPreview() {
  const searchParams = useSearchParams()
  return <Download preview={searchParams.has('preview')} />
}

export default import.meta.env.DEV ? DownloadPreview : Download
