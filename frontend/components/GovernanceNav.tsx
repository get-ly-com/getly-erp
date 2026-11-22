import Link from 'next/link';
import { useRouter } from 'next/router';

// Governance: compliance, audit, board and entities, and sustainability.
// lib/nav.ts reads GROUPS, so a section added here shows in the sidebar, palette and breadcrumb.
export const GROUPS = [
  {
    name: 'Overview',
    sections: [{ name: 'Overview', path: '/saas/governance' }]
  },
  {
    name: 'Compliance',
    sections: [
      { name: 'Frameworks', path: '/saas/governance/compliance' },
      { name: 'Controls and evidence', path: '/saas/governance/controls' },
      { name: 'Policies', path: '/saas/governance/policies' },
      { name: 'Privacy requests', path: '/saas/governance/privacy' },
      { name: 'Records retention', path: '/saas/governance/retention' },
      { name: 'Processing register', path: '/saas/governance/processing' }
    ]
  },
  {
    name: 'Risk and ethics',
    sections: [
      { name: 'Risk register', path: '/saas/governance/risks' },
      { name: 'Incident log', path: '/saas/governance/incidents' },
      { name: 'Safety risk assessments', path: '/saas/governance/safety' },
      { name: 'Speak-up reports', path: '/saas/governance/speak-up' },
      { name: 'Conflicts and gifts', path: '/saas/governance/conflicts' },
      { name: 'Sanctions screening', path: '/saas/governance/screening' },
      { name: 'Supplier security reviews', path: '/saas/governance/vendor-risk' },
      { name: 'Vulnerabilities', path: '/saas/governance/vulnerabilities' },
      { name: 'Trust centre', path: '/saas/governance/trust-centre' },
      { name: 'Business continuity', path: '/saas/governance/continuity' }
    ]
  },
  {
    name: 'Audit',
    sections: [{ name: 'Audits', path: '/saas/governance/audits' }]
  },
  {
    name: 'Board and entities',
    sections: [
      { name: 'Entities', path: '/saas/governance/entities' },
      { name: 'Board and meetings', path: '/saas/governance/board' },
      { name: 'Key dates', path: '/saas/governance/dates' }
    ]
  },
  {
    name: 'Sustainability',
    sections: [
      { name: 'Carbon', path: '/saas/governance/carbon' },
      { name: 'ESG report', path: '/saas/governance/esg' }
    ]
  }
];

export default function GovernanceNav() {
  const { pathname } = useRouter();
  const current = GROUPS.find(({ sections }) => sections.some(({ path }) => path === pathname)) || GROUPS[0];

  return (
    <div>
      <nav className="subnav groups" aria-label="Governance areas">
        {GROUPS.map((group) => (
          <Link key={group.name} href={group.sections[0].path} className={group === current ? 'active' : ''}>{group.name}</Link>
        ))}
      </nav>
      {current.sections.length > 1 && (
        <nav className="subnav" aria-label={current.name}>
          {current.sections.map(({ name, path }) => (
            <Link key={path} href={path} className={pathname === path ? 'active' : ''}>{name}</Link>
          ))}
        </nav>
      )}
    </div>
  );
}
