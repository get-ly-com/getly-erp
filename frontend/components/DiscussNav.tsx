import Link from 'next/link';
import { useRouter } from 'next/router';
import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';

// The main Team chat screen (channel list beside the conversation) has no sub-nav of its own.
// The side screens (Mentions, Search, People) show this one so you can get back to Channels.

export const SECTIONS = [
  { name: 'Channels', path: '/dashboard/discuss' },
  { name: 'Activity', path: '/dashboard/discuss/activity' },
  { name: 'Mentions', path: '/dashboard/discuss/mentions' },
  { name: 'Search messages', path: '/dashboard/discuss/search' },
  { name: 'People', path: '/dashboard/discuss/people' }
];

const SAVED = { name: 'Saved', path: '/dashboard/discuss/saved' };
const ADMIN = { name: 'Chat settings', path: '/dashboard/discuss/admin' };

// "Chat settings" only shows to owners and admins (admin_settings refuses everyone else).
let adminCheck: Promise<boolean> | null = null;
const adminAvailable = () => {
  if (!adminCheck) adminCheck = rpc('discuss', 'admin_settings').then(() => true).catch(() => false);
  return adminCheck;
};

// "Saved" only shows once saving is available (migration 1615). Checked once per page load.
let savedCheck: Promise<boolean> | null = null;
export const savedAvailable = () => {
  if (!savedCheck) savedCheck = rpc('discuss', 'my_saved', { p_done: true }).then(() => true).catch(() => { savedCheck = null; return false; });
  return savedCheck;
};

export default function DiscussNav() {
  const { pathname } = useRouter();
  const [withSaved, setWithSaved] = useState(pathname === SAVED.path);
  const [withAdmin, setWithAdmin] = useState(pathname === ADMIN.path);
  useEffect(() => {
    let live = true;
    savedAvailable().then((ok) => { if (live && ok) setWithSaved(true); });
    adminAvailable().then((ok) => { if (live && ok) setWithAdmin(true); });
    return () => { live = false; };
  }, []);
  const base = withSaved ? [SECTIONS[0], SECTIONS[1], SECTIONS[2], SAVED, ...SECTIONS.slice(3)] : SECTIONS;
  const sections = withAdmin ? [...base, ADMIN] : base;
  return (
    <nav className="subnav">
      {sections.map(({ name, path }) => (
        <Link key={path} href={path} className={pathname === path ? 'active' : ''}>{name}</Link>
      ))}
    </nav>
  );
}
