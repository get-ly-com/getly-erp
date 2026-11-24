import { useState } from 'react';
import AppShell from '@/components/AppShell';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import Icon from '@/components/Icon';
import Modal from '@/components/Modal';
import Skeleton, { SkeletonStats, SkeletonTable, SkeletonText } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import KeyHint from '@/components/ui/KeyHint';
import Segmented from '@/components/ui/Segmented';
import Stat from '@/components/ui/Stat';

// Living reference for the Get-ly design system (docs/DESIGN-SYSTEM.md). No nav link: reach it at /dashboard/design.
// Every swatch reads the real CSS variables, so this page is always the truth.

const COLOURS: [string, string[]][] = [
  ['Surfaces', ['--bg', '--surface', '--surface-2', '--sunken', '--sidebar', '--hover']],
  ['Lines', ['--border', '--border-strong']],
  ['Text', ['--text', '--text-2', '--muted', '--faint']],
  ['Brand', ['--accent', '--accent-hover', '--accent-text', '--accent-soft', '--accent-soft-strong', '--link', '--signal']],
  ['Meaning', ['--good', '--good-soft', '--warn', '--warn-soft', '--danger', '--danger-soft']],
  ['Charts and stages', ['--series-1', '--series-2', '--stage-1', '--stage-2', '--stage-3', '--stage-4', '--stage-5']]
];
const SPACE = ['--s-1', '--s-2', '--s-3', '--s-4', '--s-5', '--s-6', '--s-7', '--s-8', '--s-9', '--s-10'];
const RADIUS = ['--r-xs', '--r-sm', '--r-md', '--r-lg', '--r-xl', '--r-full'];
const TYPE = ['--text-4xl', '--text-3xl', '--text-2xl', '--text-xl', '--text-lg', '--text-md', '--text-sm', '--text-xs'];
const SHADOW = ['--shadow-xs', '--shadow-sm', '--shadow-md', '--shadow-lg', '--shadow-xl'];
const MOTION: [string, string][] = [['--dur-1', 'hover, press'], ['--dur-2', 'menus, fades'], ['--dur-3', 'drawers, modals'], ['--dur-4', 'celebrations']];
const ICONS = ['today', 'brain', 'accounting', 'crm', 'inventory', 'hr', 'scheduler', 'chat', 'analytics', 'team', 'search', 'bell', 'plus', 'check', 'x', 'settings', 'clock', 'inbox', 'invoice', 'money', 'warn', 'info', 'error', 'star', 'copy', 'external', 'keyboard', 'sparkle'];
const BADGES = ['paid', 'sent', 'overdue', 'new', 'void'];
const TAGS = ['grey', 'red', 'orange', 'yellow', 'green', 'teal', 'blue', 'purple', 'pink'];

const label: React.CSSProperties = { fontFamily: 'var(--font-mono)', fontSize: 'var(--text-xs)', color: 'var(--muted)' };
const grid = (min: number): React.CSSProperties => ({ display: 'grid', gridTemplateColumns: `repeat(auto-fill, minmax(${min}px, 1fr))`, gap: 'var(--s-3)' });

function Section({ title, children }: { title: string; children: React.ReactNode }) {
  return (
    <section className="card" style={{ display: 'grid', gap: 'var(--s-4)' }}>
      <h2 style={{ margin: 0, fontSize: 'var(--text-lg)' }}>{title}</h2>
      {children}
    </section>
  );
}

function Tokens() {
  return (
    <>
      <Section title="Colour">
        {COLOURS.map(([group, names]) => (
          <div key={group} style={{ display: 'grid', gap: 'var(--s-2)' }}>
            <div className="muted small">{group}</div>
            <div style={grid(120)}>
              {names.map((n) => (
                <div key={n} style={{ display: 'grid', gap: 4 }}>
                  <div style={{ height: 40, borderRadius: 'var(--r-md)', background: `var(${n})`, border: '1px solid var(--border)' }} />
                  <span style={label}>{n}</span>
                </div>
              ))}
            </div>
          </div>
        ))}
      </Section>

      <Section title="Type scale">
        {TYPE.map((n) => (
          <div key={n} style={{ display: 'flex', alignItems: 'baseline', gap: 'var(--s-4)' }}>
            <span style={{ ...label, width: 90, flex: 'none' }}>{n}</span>
            <span style={{ fontSize: `var(${n})`, lineHeight: 'var(--leading-tight)', fontWeight: n.includes('xl') ? 650 : 450, letterSpacing: n.includes('xl') ? '-0.02em' : undefined }}>Calm numbers, 1,284.50</span>
          </div>
        ))}
      </Section>

      <Section title="Spacing, radius, elevation">
        <div style={{ display: 'grid', gap: 6 }}>
          {SPACE.map((n) => (
            <div key={n} style={{ display: 'flex', alignItems: 'center', gap: 'var(--s-3)' }}>
              <span style={{ ...label, width: 60 }}>{n}</span>
              <span style={{ width: `var(${n})`, height: 10, background: 'var(--accent)', borderRadius: 2 }} />
            </div>
          ))}
        </div>
        <div style={grid(110)}>
          {RADIUS.map((n) => (
            <div key={n} style={{ display: 'grid', gap: 4, justifyItems: 'start' }}>
              <div style={{ width: 64, height: 44, borderRadius: `var(${n})`, background: 'var(--accent-soft)', border: '1px solid var(--accent-soft-strong)' }} />
              <span style={label}>{n}</span>
            </div>
          ))}
        </div>
        <div style={grid(130)}>
          {SHADOW.map((n) => (
            <div key={n} style={{ display: 'grid', gap: 6 }}>
              <div style={{ height: 56, borderRadius: 'var(--r-lg)', background: 'var(--surface)', boxShadow: `var(${n})` }} />
              <span style={label}>{n}</span>
            </div>
          ))}
        </div>
      </Section>

      <Section title="Motion">
        <p className="muted small" style={{ margin: 0 }}>Hover a bar. Every move uses --ease-out and stops still when the person asks for reduced motion.</p>
        <div style={{ display: 'grid', gap: 8 }}>
          {MOTION.map(([n, use]) => (
            <div key={n} className="ds-motion" style={{ display: 'flex', alignItems: 'center', gap: 'var(--s-3)' }}>
              <span style={{ ...label, width: 120 }}>{n} <span className="muted">{use}</span></span>
              <span style={{ flex: 1, height: 10, background: 'var(--sunken)', borderRadius: 'var(--r-full)', position: 'relative', overflow: 'hidden' }}>
                <span style={{ position: 'absolute', inset: 0, background: 'var(--accent)', transformOrigin: 'left', transition: `transform var(${n}) var(--ease-out)` }} className="ds-motion-bar" />
              </span>
            </div>
          ))}
        </div>
        <style>{`.ds-motion-bar{transform:scaleX(.1)} .ds-motion:hover .ds-motion-bar{transform:scaleX(1)} @media (prefers-reduced-motion: reduce){.ds-motion-bar{transition:none!important}}`}</style>
      </Section>
    </>
  );
}

function Controls() {
  const [range, setRange] = useState<'7d' | '30d' | '90d' | 'ytd'>('30d');
  const [view, setView] = useState<'list' | 'board'>('list');
  return (
    <>
      <Section title="Buttons">
        <div style={{ display: 'flex', gap: 'var(--s-2)', flexWrap: 'wrap', alignItems: 'center' }}>
          <button className="primary">Save invoice</button>
          <button>Cancel</button>
          <button className="danger">Delete</button>
          <button className="danger primary">Delete for good</button>
          <button disabled>Disabled</button>
          <button className="icon-button" aria-label="Settings"><Icon name="settings" /></button>
          <button><Icon name="plus" size={16} /> New contact</button>
        </div>
      </Section>

      <Section title="Forms">
        <div className="form-grid">
          <label>Customer<input placeholder="Search customers" /></label>
          <label>Amount<input inputMode="decimal" defaultValue="1,250.00" style={{ textAlign: 'right' }} /></label>
          <label>Status<select defaultValue="draft"><option value="draft">Draft</option><option value="sent">Sent</option></select></label>
          <label>Due date<input type="date" /></label>
        </div>
        <label>Notes<textarea rows={2} placeholder="Anything the customer should know" /></label>
        <label className="check"><input type="checkbox" defaultChecked /> Email a copy to me</label>
        <div className="form-actions"><button className="primary">Save</button><button>Cancel</button></div>
      </Section>

      <Section title="Segmented (new: components/ui/Segmented)">
        <Segmented label="Date range" value={range} onChange={setRange}
          options={[{ value: '7d', label: '7 days' }, { value: '30d', label: '30 days' }, { value: '90d', label: '90 days' }, { value: 'ytd', label: 'Year to date' }]} />
        <Segmented label="View" size="sm" value={view} onChange={setView} options={[{ value: 'list', label: 'List' }, { value: 'board', label: 'Board' }]} />
      </Section>

      <Section title="KeyHint (new: components/ui/KeyHint)">
        <div style={{ display: 'flex', gap: 'var(--s-5)', flexWrap: 'wrap', alignItems: 'center' }}>
          <span className="small">Search <KeyHint keys={['mod', 'K']} /></span>
          <span className="small">Go to accounting <KeyHint keys={['G', 'A']} sequence /></span>
          <span className="small">Shortcuts <KeyHint keys={['?']} /></span>
          <span className="small">Close <KeyHint keys={['Esc']} /></span>
        </div>
      </Section>
    </>
  );
}

function Display() {
  const [modal, setModal] = useState(false);
  const [drawer, setDrawer] = useState(false);
  return (
    <>
      <Section title="Stat (new: components/ui/Stat)">
        <div style={grid(200)}>
          <Stat label="Cash" value="$48,210" note="Across 3 accounts" spark={[30, 34, 31, 38, 42, 40, 48]} sparkLabel="Cash rising over 7 weeks" />
          <Stat label="Sales this month" value="$12,400" note="Up 18% on last month" tone="good" spark={[4, 6, 5, 9, 12]} href="#" />
          <Stat label="Overdue" value="$3,120" note="4 invoices, oldest 21 days" tone="bad" />
          <Stat label="Low stock" value="7" note="items under reorder level" tone="warn" />
        </div>
        <div className="muted small">The older global pattern, for comparison:</div>
        <div className="stats">
          <div className="card"><span className="stat-label">Open deals</span><span className="stat-value">23</span><span className="muted">$84k weighted</span></div>
          <div className="card"><span className="stat-label">Won this month</span><span className="stat-value">5</span></div>
        </div>
      </Section>

      <Section title="Badges, chips, tags">
        <div style={{ display: 'flex', gap: 'var(--s-2)', flexWrap: 'wrap' }}>
          {BADGES.map((b) => <span key={b} className={`badge ${b}`}>{b}</span>)}
          <span className="chip">chip</span>
          <span className="count-pill">12</span>
          {TAGS.map((t) => <span key={t} className={`tag tag-${t}`}>{t}</span>)}
        </div>
      </Section>

      <Section title="Table">
        <div className="table-wrap">
          <table>
            <thead><tr><th>Invoice</th><th>Customer</th><th>Status</th><th className="num">Amount</th></tr></thead>
            <tbody>
              <tr><td>INV-1042</td><td>Northwind</td><td><span className="badge paid">paid</span></td><td className="num">1,250.00</td></tr>
              <tr><td>INV-1043</td><td>Contoso</td><td><span className="badge overdue">overdue</span></td><td className="num">980.40</td></tr>
              <tr><td>INV-1044</td><td>Fabrikam</td><td><span className="badge sent">sent</span></td><td className="num">12,005.00</td></tr>
            </tbody>
          </table>
        </div>
      </Section>

      <Section title="Tabs">
        <div className="tabs" role="tablist"><button className="active" role="tab" aria-selected>Overview</button><button role="tab" aria-selected={false}>Activity</button><button role="tab" aria-selected={false}>Files</button></div>
      </Section>

      <Section title="Empty state and loading">
        <div style={grid(260)}>
          <div className="card" style={{ padding: 0 }}><EmptyState icon="invoice" title="No invoices yet" line="Send your first invoice and it shows up here." action={{ label: 'New invoice', onClick: () => undefined }} compact /></div>
          <div className="card" style={{ padding: 0 }}><EmptyState tone="done" icon="check" title="All caught up" line="Nothing needs you right now." compact /></div>
        </div>
        <div style={{ display: 'grid', gap: 'var(--s-3)' }}>
          <Skeleton width={180} height={20} />
          <SkeletonText lines={2} />
          <SkeletonStats count={3} />
          <SkeletonTable rows={2} columns={4} />
        </div>
      </Section>

      <Section title="Overlays and feedback">
        <div style={{ display: 'flex', gap: 'var(--s-2)', flexWrap: 'wrap' }}>
          <button onClick={() => setModal(true)}>Open modal</button>
          <button onClick={() => setDrawer(true)}>Open drawer</button>
          <button onClick={() => toast.success('Invoice sent', { detail: 'Northwind will get it by email.' })}>Success toast</button>
          <button onClick={() => toast.error('That did not save', { detail: 'Check your connection and try again.' })}>Error toast</button>
          <button onClick={() => toast.info('Contact archived', { action: { label: 'Undo', onClick: () => toast.info('Restored') } })}>Toast with undo</button>
        </div>
      </Section>

      <Section title="Icons">
        <div style={grid(96)}>
          {ICONS.map((n) => (
            <div key={n} style={{ display: 'grid', justifyItems: 'center', gap: 4, padding: 'var(--s-2)' }}>
              <Icon name={n} size={20} />
              <span style={label}>{n}</span>
            </div>
          ))}
        </div>
      </Section>

      {modal && (
        <Modal title="New contact" onClose={() => setModal(false)}>
          <div className="form-grid"><label>Name<input autoFocus /></label><label>Email<input type="email" /></label></div>
          <div className="form-actions"><button className="primary" onClick={() => setModal(false)}>Save</button><button onClick={() => setModal(false)}>Cancel</button></div>
        </Modal>
      )}
      <Drawer open={drawer} title="Northwind" subtitle="Customer since 2024" onClose={() => setDrawer(false)} footer={<button onClick={() => setDrawer(false)}>Close</button>}>
        <p className="muted">A drawer keeps the list in view while you look at one record.</p>
      </Drawer>
    </>
  );
}

function Board() {
  return (
    <div className="stack">
      <Tokens />
      <Controls />
      <Display />
    </div>
  );
}

function DesignApp() {
  const [mode, setMode] = useState<'app' | 'split'>('app');
  return (
    <div className="stack">
      <div className="page-head">
        <div>
          <h1>Design system</h1>
          <p className="muted">Every token and shared component, live. The rules are in docs/DESIGN-SYSTEM.md.</p>
        </div>
        <Segmented label="Theme preview" value={mode} onChange={setMode} options={[{ value: 'app', label: 'Current theme' }, { value: 'split', label: 'Light and dark' }]} />
      </div>
      {mode === 'app' ? <Board /> : (
        <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(min(420px, 100%), 1fr))', gap: 'var(--s-4)' }}>
          {(['theme-light', 'theme-dark'] as const).map((t) => (
            <div key={t} className={t} style={{ background: 'var(--bg)', color: 'var(--text)', padding: 'var(--s-4)', borderRadius: 'var(--r-xl)', border: '1px solid var(--border)', minWidth: 0 }}>
              <p className="muted small" style={{ margin: '0 0 var(--s-3)' }}>{t === 'theme-light' ? 'Light' : 'Dark'}</p>
              <Board />
            </div>
          ))}
        </div>
      )}
    </div>
  );
}

export default function DesignPage() {
  return <AppShell><DesignApp /></AppShell>;
}
