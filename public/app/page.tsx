import Link from 'next/link'

export default function Home() {
  return (
    <>
      <section className="hero">
        <div className="shell hero-copy">
          <p className="eyebrow">Native on Mac · Companions for Android and iOS</p>
          <h1>A home for<br /> <em>your music.</em></h1>
          <p className="hero-description">
            Rediscover the collection you made yours. Airmedy brings your local music,
            playlists, and lyrics together in one offline player.
          </p>
          <div className="flex flex-wrap items-center justify-center gap-3">
            <Link className="button primary" href="/download">
              Get Airmedy <span aria-hidden="true">↓</span>
            </Link>
            <a className="button secondary" href="#features">Explore features</a>
          </div>
        </div>
        <figure className="hero-image">
          <img
            src="/images/devices-1.webp"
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
            <p>Choose a square cover or a spinning vinyl record in the Fullscreen Player on Mac. With <strong>Living Artwork</strong>, colors from the album cover flow behind timed lyrics, translations, and romanization when available.</p>
          </div>
          <div className="feature-gallery player-gallery">
            <fieldset className="fullscreen-artwork-options">
              <legend className="sr-only">Fullscreen artwork preview</legend>
              <label>
                <input className="sr-only" type="radio" name="fullscreen-artwork" value="vinyl" defaultChecked />
                Vinyl Record
              </label>
              <label>
                <input className="sr-only" type="radio" name="fullscreen-artwork" value="square" />
                Square Cover
              </label>
            </fieldset>
            <figure className="fullscreen-preview">
              <img data-artwork="vinyl" src="/images/vinyl-artwork-fullscreen-player.webp" alt="Fullscreen player on Mac with a vinyl record, tonearm, and synchronized Korean lyrics with romanization and English translation" width="3248" height="2008" loading="lazy" />
              <img data-artwork="square" src="/images/square-artwork-fullscreen-player.webp" alt="Fullscreen player on Mac showing square album artwork and timed Korean lyrics with romanization and English translation" width="3248" height="2008" loading="lazy" />
              <figcaption>Fullscreen Player on Mac</figcaption>
            </figure>
            <figure className="mini-player-preview">
              <img src="/images/mini-player-v2.webp" alt="Mini Player with album artwork and timed lyrics" width="900" height="1806" loading="lazy" />
              <figcaption>Mini Player</figcaption>
            </figure>
            <figure>
              <img className="phone-screenshot" src="/images/fullscreen-player-android.webp" alt="The same track playing in the Android companion" width="1080" height="2520" loading="lazy" />
              <figcaption>Now Playing on Mobile</figcaption>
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
            <p className="eyebrow">Mobile Sync</p>
            <h3>Take your library with you.</h3>
            <p>Pair your Android or iOS device with your Mac, then sync your whole library or selected playlists over your local network. Synced music is ready to play offline.</p>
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
            <p>Airmedy for Mac includes <strong>LRCLIB</strong> and <strong>lrc.red</strong> for lyrics and <strong>Wikimedia Commons</strong> for artist artwork. To add more sources with Lua plugins, open <strong>Settings → Integrations</strong> and choose <strong>Install ZIP</strong>.</p>
          </div>
          <Link className="button secondary" href="/developer">Build a plugin <span aria-hidden="true">→</span></Link>
        </article>
      </section>

      <section className="closing">
        <div className="shell">
          <h2>Make time for a good listen.</h2>
          <Link className="button primary" href="/download">Get Airmedy <span aria-hidden="true">↓</span></Link>
        </div>
      </section>
    </>
  )
}
