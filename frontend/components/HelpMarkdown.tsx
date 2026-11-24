import Link from 'next/link';
import { ReactNode } from 'react';
import s from '@/styles/help.module.css';

// A small, safe markdown reader for product help articles (migration 892). It never sets HTML: every piece of text
// becomes a React node, so nothing an editor types can run as code. Supported: ## and ### headings, paragraphs,
// "- " and "1. " lists, **bold**, *italic*, `code` and [links](/path). Links may point to an app path, https:// or
// mailto:; anything else is shown as plain text.

const INLINE = /(\*\*[^*]+\*\*|`[^`]+`|\[[^\]]+\]\([^)\s]+\)|\*[^*\s][^*]*\*)/g;

function safeHref(href: string) {
  if (href.startsWith('/') && !href.startsWith('//')) return href;
  if (/^https:\/\//i.test(href) || /^mailto:/i.test(href)) return href;
  return null;
}

function inline(text: string, onNavigate?: () => void): ReactNode[] {
  const out: ReactNode[] = [];
  let last = 0;
  let n = 0;
  for (const match of Array.from(text.matchAll(INLINE))) {
    const token = match[0];
    const at = match.index ?? 0;
    if (at > last) out.push(text.slice(last, at));
    const key = `i${n++}`;
    if (token.startsWith('**')) out.push(<strong key={key}>{token.slice(2, -2)}</strong>);
    else if (token.startsWith('`')) out.push(<code key={key}>{token.slice(1, -1)}</code>);
    else if (token.startsWith('[')) {
      const [, label, raw] = /^\[([^\]]+)\]\(([^)\s]+)\)$/.exec(token) || [];
      const href = raw ? safeHref(raw) : null;
      if (!href) out.push(label || token);
      else if (href.startsWith('/')) out.push(<Link key={key} href={href} onClick={onNavigate}>{label}</Link>);
      else out.push(<a key={key} href={href} target="_blank" rel="noopener noreferrer">{label}</a>);
    } else out.push(<em key={key}>{token.slice(1, -1)}</em>);
    last = at + token.length;
  }
  if (last < text.length) out.push(text.slice(last));
  return out;
}

export default function HelpMarkdown({ source, onNavigate }: { source: string; onNavigate?: () => void }) {
  const lines = source.replace(/\r\n?/g, '\n').split('\n');
  const blocks: ReactNode[] = [];
  let para: string[] = [];
  let list: { ordered: boolean; items: string[] } | null = null;

  const flushPara = () => {
    if (para.length) blocks.push(<p key={`b${blocks.length}`}>{inline(para.join(' '), onNavigate)}</p>);
    para = [];
  };
  const flushList = () => {
    if (!list) return;
    const items = list.items.map((item, n) => <li key={n}>{inline(item, onNavigate)}</li>);
    blocks.push(list.ordered ? <ol key={`b${blocks.length}`}>{items}</ol> : <ul key={`b${blocks.length}`}>{items}</ul>);
    list = null;
  };

  for (const raw of lines) {
    const line = raw.trim();
    const heading = /^(#{2,3})\s+(.+)$/.exec(line);
    const bullet = /^[-*]\s+(.+)$/.exec(line);
    const numbered = /^\d+[.)]\s+(.+)$/.exec(line);
    if (!line) { flushPara(); flushList(); continue; }
    if (heading) {
      flushPara(); flushList();
      const Tag = heading[1].length === 2 ? 'h3' : 'h4';
      blocks.push(<Tag key={`b${blocks.length}`}>{inline(heading[2], onNavigate)}</Tag>);
      continue;
    }
    if (bullet || numbered) {
      flushPara();
      const ordered = Boolean(numbered);
      if (list && list.ordered !== ordered) flushList();
      if (!list) list = { ordered, items: [] };
      list.items.push((bullet || numbered)![1]);
      continue;
    }
    if (/^#\s+/.test(line)) { flushPara(); flushList(); blocks.push(<h3 key={`b${blocks.length}`}>{inline(line.replace(/^#\s+/, ''), onNavigate)}</h3>); continue; }
    flushList();
    para.push(line);
  }
  flushPara();
  flushList();
  return <div className={s.article}>{blocks}</div>;
}
