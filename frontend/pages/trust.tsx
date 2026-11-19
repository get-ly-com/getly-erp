import Head from 'next/head';
import Link from 'next/link';
import s from '@/styles/apiReference.module.css';

// DRAFT security page for the website. Every line here must stay true: no certification,
// audit or uptime claim Get-ly can't show. Items marked "confirm" in the hand-over notes
// should be checked against the live hosting plan before this is linked from the homepage.
const SECTIONS: { id: string; title: string; points: string[] }[] = [
  {
    id: 'data', title: 'How your data is kept separate',
    points: [
      'Every company’s records carry its company id, and the database itself checks it on every read and write (Postgres row-level security and checked database functions), not just the app.',
      'People only see what their role allows. Owners and admins decide who can do what, down to single actions, and every refusal is logged.',
      'Sandbox companies for developers are separate companies with their own data, so testing never touches live books.'
    ]
  },
  {
    id: 'encryption', title: 'Encryption',
    points: [
      'All traffic to Get-ly, the API and webhooks uses HTTPS (TLS).',
      'The database and file storage are encrypted at rest by our hosting provider.',
      'Secrets we must use later, such as webhook signing secrets and connector tokens, are kept encrypted in a secrets vault.',
      'API keys are never stored: we keep only a one-way hash, and show the key once when it is made.',
      'Every webhook we send is signed (HMAC-SHA256 with a timestamp), so you can check it really came from Get-ly.'
    ]
  },
  {
    id: 'access', title: 'Signing in',
    points: [
      'Two-step sign-in (authenticator app codes) is available for every account.',
      'Companies can use single sign-on with their own identity provider over SAML 2.0, and can require it for their email domains.',
      'API keys can be read-only, limited to chosen records, set to expire, and revoked at once. Every API call is logged.'
    ]
  },
  {
    id: 'backups', title: 'Backups and recovery',
    points: [
      'The database is backed up automatically every day by our hosting provider.',
      'You can export your records at any time through exports and the API.'
    ]
  },
  {
    id: 'privacy', title: 'Your data, your control',
    points: [
      'You own your data. We use it to run Get-ly for you, not to sell or advertise.',
      'Data subject requests (access and deletion) can be handled from inside Get-ly.',
      'When AI features read your records, they do so to answer you or to propose actions, which a person approves before anything important happens.'
    ]
  },
  {
    id: 'certs', title: 'Certifications',
    points: [
      'Get-ly does not hold SOC 2, ISO 27001 or similar certifications today. We will say so here when that changes.',
      'Our infrastructure providers hold their own certifications; those cover their services, not Get-ly itself.',
      'If your company needs a security questionnaire answered, write to us and we will answer it honestly.'
    ]
  }
];

export default function Trust() {
  return (
    <div className={s.page}>
      <Head>
        <title>Security at Get-ly</title>
        <meta name="description" content="How Get-ly keeps company data separate, encrypted and backed up." />
      </Head>
      <aside className={s.side}>
        <Link href="/" className={s.brand}>Get-ly</Link>
        <nav>{SECTIONS.map((x) => <a key={x.id} href={`#${x.id}`}>{x.title}</a>)}<a href="#report">Report a problem</a></nav>
      </aside>
      <main className={s.main}>
        <h1>Security</h1>
        <p className={s.lead}>Get-ly runs a business’s books, people and customers, so we treat that data carefully. This page says plainly what we do today.</p>
        {SECTIONS.map((x) => (
          <section key={x.id} id={x.id}>
            <h2>{x.title}</h2>
            <ul>{x.points.map((p) => <li key={p}>{p}</li>)}</ul>
          </section>
        ))}
        <section id="report">
          <h2>Report a problem</h2>
          <p>If you think you have found a security issue, email <a href="mailto:security@get-ly.com">security@get-ly.com</a>. Please give us a chance to fix it before telling others. We will reply and keep you updated.</p>
        </section>
      </main>
    </div>
  );
}
