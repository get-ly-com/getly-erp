import Link from 'next/link';
import { useRouter } from 'next/router';

// Governance: compliance, audit, board and entities, and sustainability.
// lib/nav.ts reads GROUPS, so a section added here shows in the sidebar, palette and breadcrumb.
export const GROUPS = [
  {
    name: 'Overview',
    sections: [{ name: 'Overview', path: '/dashboard/governance' }]
  },
  {
    name: 'Compliance',
    sections: [
      { name: 'Frameworks', path: '/dashboard/governance/compliance' },
      { name: 'Controls and evidence', path: '/dashboard/governance/controls' },
      { name: 'Obligations and calendar', path: '/dashboard/governance/obligations' },
      { name: 'Policies', path: '/dashboard/governance/policies' },
      { name: 'Attestations', path: '/dashboard/governance/attestations' },
      { name: 'Privacy requests', path: '/dashboard/governance/privacy' },
      { name: 'Records retention', path: '/dashboard/governance/retention' },
      { name: 'Processing register', path: '/dashboard/governance/processing' }
    ]
  },
  {
    name: 'Risk and ethics',
    sections: [
      { name: 'Risk register', path: '/dashboard/governance/risks' },
      { name: 'Risk watch', path: '/dashboard/governance/risk-watch' },
      { name: 'Incident log', path: '/dashboard/governance/incidents' },
      { name: 'Safety risk assessments', path: '/dashboard/governance/safety' },
      { name: 'Speak-up reports', path: '/dashboard/governance/speak-up' },
      { name: 'Conflicts and gifts', path: '/dashboard/governance/conflicts' },
      { name: 'Sanctions screening', path: '/dashboard/governance/screening' },
      { name: 'Supplier security reviews', path: '/dashboard/governance/vendor-risk' },
      { name: 'Vulnerabilities', path: '/dashboard/governance/vulnerabilities' },
      { name: 'Trust centre', path: '/dashboard/governance/trust-centre' },
      { name: 'Business continuity', path: '/dashboard/governance/continuity' }
    ]
  },
  {
    name: 'Audit',
    sections: [
      { name: 'Audits', path: '/dashboard/governance/audits' },
      { name: 'Control failures (SOX)', path: '/dashboard/governance/deficiencies' },
      { name: 'Audit plan', path: '/dashboard/governance/audit-plan' },
      { name: 'Audit fieldwork', path: '/dashboard/governance/audit-fieldwork' },
      { name: 'Audit reports', path: '/dashboard/governance/audit-report' }
    ]
  },
  {
    name: 'Board and entities',
    sections: [
      { name: 'Entities', path: '/dashboard/governance/entities' },
      { name: 'Board and meetings', path: '/dashboard/governance/board' },
      { name: 'Key dates', path: '/dashboard/governance/dates' },
      { name: 'Expiry keeper', path: '/dashboard/governance/expiry' }
    ]
  },
  {
    name: 'Sustainability',
    sections: [
      { name: 'Carbon', path: '/dashboard/governance/carbon' },
      { name: 'ESG report', path: '/dashboard/governance/esg' }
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
