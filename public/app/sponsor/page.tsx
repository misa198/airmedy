export const metadata = { title: 'Sponsor' }

export default function Sponsor() {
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
