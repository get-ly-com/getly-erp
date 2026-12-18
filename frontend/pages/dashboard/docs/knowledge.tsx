import type React from 'react';
import { useRouter } from 'next/router';
import ErrorNotice from '@/components/ErrorNotice';
import { FormEvent, Fragment, useCallback, useEffect, useMemo, useRef, useState } from 'react';
import AppShell from '@/components/AppShell';
import DocsEditor, { EditorHandle } from '@/components/DocsEditor';
import { RoleChecks } from '@/components/DocsForms';
import DocsNav from '@/components/DocsNav';
import { DocsIcon, ago, audience, cleanHtml, select, useDocsAccess } from '@/components/DocsUi';
import Drawer from '@/components/Drawer';
// [kb-coedit] live co-editing
import { KbPresence, LiveAvatars, LiveSaveResult, LiveTags, saveLive, useKbLive } from '@/components/KbCoEdit';
import { CommentsDrawer, CompareView, PageMeta, RecentlyViewed, Space, SpacePicker, Template, TemplatePicker, UpdatesDrawer, saveAsTemplate, useInboxCount } from '@/components/KbCollab';
import EmptyState from '@/components/EmptyState';
import { ExportMenu, PageTasks } from '@/components/KbExtras';
import { DraftOffer, useKbDraft, useKbView } from '@/components/KbEditorKit';
// kb-share (8474): sharing, restrictions, archive, drag and drop, space home, activity
import { ActivityFeed, ArchivedDrawer, KbPageTools, SpaceHome, useTreeDrag } from '@/components/KbShare';
// kb-import (8475): import, opt-in AI, analytics, search filters
import { DraftAi, PageAi } from '@/components/KbAi';
import KbImport from '@/components/KbImport';
import { KbInsightsPanel, NO_FILTERS, PageAnalytics, SearchFilterBar, SearchFilters, hasFilters, searchFiltered } from '@/components/KbInsights';
// end kb-import
import { KbEmbedLive } from '@/components/KbEmbeds';
import KbWhiteboard, { KbWhiteboardNew } from '@/components/KbWhiteboard'; // kb-whiteboard
import Icon from '@/components/Icon';
import Skeleton, { SkeletonText } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import Segmented from '@/components/ui/Segmented';
import Stat from '@/components/ui/Stat';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import d from '@/styles/docs.module.css';

export default function KnowledgeBase() {
  return <AppShell><KnowledgeApp /></AppShell>;
}

type Page = {
  id: string; parent_id: string | null; space_id: string | null; title: string; icon: string; roles: string[]; position: number; version: number;
  created_by: string; updated_by: string | null; created_at: string; updated_at: string; deleted_at: string | null; archived_at?: string | null;
  kind?: string; // kb-whiteboard
};
// A page nobody has touched in six months is worth a second look
const STALE_DAYS = 180;
const isStale = (p: Page) => Date.now() - new Date(p.updated_at).getTime() > STALE_DAYS * 86400000;
type HomeView = 'top' | 'favourites' | 'stale';
const COLUMNS = 'id,parent_id,space_id,title,icon,roles,position,version,created_by,updated_by,created_at,updated_at,deleted_at,archived_at,kind'; // kb-whiteboard: kind

// Search marks matches with << >>; turn them into highlights without trusting any HTML
function Snippet({ text }: { text: string }) {
  const parts = (text || '').split(/(<<|>>)/);
  let on = false;
  return (
    <span className={d.snippet}>
      {parts.map((part, n) => {
        if (part === '<<') { on = true; return null; }
        if (part === '>>') { on = false; return null; }
        return on ? <mark key={n}>{part}</mark> : <Fragment key={n}>{part}</Fragment>;
      })}
    </span>
  );
}

function KnowledgeApp() {
  const router = useRouter();
  const { canEdit } = useDocsAccess();
  const [pages, setPages] = useState<Page[] | null>(null);
  const [favourites, setFavourites] = useState<Set<string>>(new Set());
  const [people, setPeople] = useState<Map<string, string>>(new Map());
  const [body, setBody] = useState<string | null>(null);
  const [error, setError] = useState('');
  const [search, setSearch] = useState('');
  const [results, setResults] = useState<any[] | null>(null);
  const [mode, setMode] = useState<'view' | 'edit' | 'new'>('view');
  const [newParent, setNewParent] = useState<string | null>(null);
  const [history, setHistory] = useState(false);
  const [trash, setTrash] = useState<Page[] | null>(null);
  const [collapsed, setCollapsed] = useState<Set<string>>(new Set());
  const [homeView, setHomeView] = useState<HomeView>('top');
  const [spaces, setSpaces] = useState<Space[]>([]);
  const [space, setSpace] = useState('');
  const [template, setTemplate] = useState<Template | null | undefined>(undefined);
  const [commentsOpen, setCommentsOpen] = useState(false);
  const [quote, setQuote] = useState('');
  const [updatesOpen, setUpdatesOpen] = useState(false);
  // kb-import
  const [importOpen, setImportOpen] = useState(false);
  const [filters, setFilters] = useState<SearchFilters>(NO_FILTERS);
  // end kb-import
  const [unread, setUnread] = useInboxCount(router.asPath);
  const [archivedPages, setArchivedPages] = useState<Page[]>([]); // kb-share
  const [archiveOpen, setArchiveOpen] = useState(false); // kb-share
  const [taskKey, setTaskKey] = useState(0); // kb-whiteboard: refresh tasks after a sticky becomes a task

  const pageId = typeof router.query.page === 'string' ? router.query.page : '';
  const current = pages?.find((p) => p.id === pageId) || archivedPages.find((p) => p.id === pageId) || null;
  const isBoard = current?.kind === 'whiteboard'; // kb-whiteboard

  const loadSpaces = () => rpc<Space[]>('docs', 'kb_spaces_list').then(setSpaces).catch(() => setSpaces([]));

  const load = async () => {
    loadSpaces();
    try {
      const [list, favs] = await Promise.all([
        select<Page>('kb_pages', COLUMNS, (q) => q.is('deleted_at', null).order('position').order('title')),
        select<{ page_id: string }>('kb_favourites', 'page_id')
      ]);
      setPages(list.filter((p) => !p.archived_at)); // kb-share: archived pages stay out of the tree
      setArchivedPages(list.filter((p) => !!p.archived_at));
      setFavourites(new Set(favs.map((f) => f.page_id)));
      setError('');
    } catch (err: any) {
      setError(err.message);
      setPages([]);
    }
  };

  const loadBody = async (id: string) => {
    setBody(null);
    try {
      const [row] = await select<{ body_html: string }>('kb_pages', 'body_html', (q) => q.eq('id', id).limit(1));
      setBody(row?.body_html || '');
    } catch (err: any) {
      setError(err.message);
    }
  };

  useEffect(() => {
    load();
    rpc<any[]>('docs', 'members').then((list) => setPeople(new Map(list.map((m) => [m.id, m.is_me ? 'you' : m.email])))).catch(() => undefined);
  }, []);

  useEffect(() => {
    setMode((m) => (m === 'new' ? m : 'view'));
    if (pageId) loadBody(pageId);
  }, [pageId]);

  useEffect(() => {
    const words = search.trim();
    const filtered = hasFilters(filters); // kb-import
    if (!words && !filtered) return setResults(null);
    const timer = setTimeout(() => {
      (filtered ? searchFiltered(words, filters) : rpc<any[]>('docs', 'kb_search', { p_query: words, p_limit: 20 }))
        .then(setResults).catch((err) => setError(err.message));
    }, 250);
    return () => clearTimeout(timer);
  }, [search, filters]);

  const go = (id: string | null) => {
    setMode('view');
    router.push(id ? { pathname: '/dashboard/docs/knowledge', query: { page: id } } : '/dashboard/docs/knowledge', undefined, { shallow: true });
  };

  // kb editor kit (8472): pictures, contents list and page links in the reading view
  const proseRef = useRef<HTMLDivElement>(null);
  useKbView(proseRef, mode === 'view' ? body : null, (id) => go(id));

  const children = useMemo(() => {
    const map = new Map<string | null, Page[]>();
    for (const page of pages || []) {
      const key = page.parent_id && pages!.some((p) => p.id === page.parent_id) ? page.parent_id : null;
      map.set(key, [...(map.get(key) || []), page]);
    }
    return map;
  }, [pages]);

  const trail = useMemo(() => {
    const out: Page[] = [];
    let cursor = current?.parent_id ? pages?.find((p) => p.id === current.parent_id) : undefined;
    let guard = 0;
    while (cursor && guard++ < 10) {
      out.unshift(cursor);
      const parent: string | null = cursor.parent_id;
      cursor = parent ? pages?.find((p) => p.id === parent) : undefined;
    }
    return out;
  }, [current, pages]);

  const toggleFavourite = async (page: Page) => {
    const on = !favourites.has(page.id);
    const next = new Set(favourites);
    if (on) next.add(page.id); else next.delete(page.id);
    setFavourites(next);
    try {
      await rpc('docs', 'kb_favourite', { p_page: page.id, p_on: on });
      toast.success(on ? 'Added to favourites' : 'Removed from favourites', { detail: page.title });
    } catch (err: any) {
      setFavourites(favourites);
      toast.error('Not saved', { detail: err.message });
    }
  };

  const trashPage = async (page: Page) => {
    try {
      await rpc('docs', 'kb_trash', { p_page: page.id });
      toast.info('Page moved to Trash', {
        detail: page.title,
        action: { label: 'Undo', onClick: () => rpc('docs', 'kb_restore', { p_page: page.id }).then(load).then(() => go(page.id)).catch((err) => toast.error(err.message)) }
      });
      await load();
      go(page.parent_id);
    } catch (err: any) {
      toast.error('Not moved', { detail: err.message });
    }
  };

  const openTrash = async () => {
    try {
      setTrash(await select<Page>('kb_pages', COLUMNS, (q) => q.not('deleted_at', 'is', null).order('deleted_at', { ascending: false }).limit(100)));
    } catch (err: any) {
      toast.error(err.message);
    }
  };

  const restorePage = async (page: Page) => {
    try {
      await rpc('docs', 'kb_restore', { p_page: page.id });
      toast.success('Page restored', { detail: page.title });
      setTrash((list) => (list || []).filter((p) => p.id !== page.id));
      await load();
    } catch (err: any) {
      toast.error('Not restored', { detail: err.message });
    }
  };

  const startNew = (parent: string | null) => {
    setNewParent(parent);
    setTemplate(undefined);
    setMode('new');
  };

  const inSpace = (p: Page) => !space || p.space_id === space;
  const roots = (children.get(null) || []).filter(inSpace);

  const drag = useTreeDrag(canEdit && !search.trim(), load); // kb-share
  const tree = (parent: string | null, depth: number): React.JSX.Element[] =>
    (parent === null ? roots : children.get(parent) || []).map((page, index, siblings) => {
      const kids = children.get(page.id) || [];
      const closed = collapsed.has(page.id);
      const dragRow = drag.rowProps(page, parent, siblings[index + 1]?.id || null); // kb-share
      return (
        <li key={page.id}>
          <div className={d.treeRow} {...dragRow} style={{ paddingLeft: 4 + depth * 14, ...(dragRow.style || {}) }}>
            {kids.length > 0 ? (
              <button type="button" className={d.treeToggle} aria-label={closed ? `Show pages in ${page.title}` : `Hide pages in ${page.title}`} aria-expanded={!closed}
                onClick={() => { const next = new Set(collapsed); if (closed) next.delete(page.id); else next.add(page.id); setCollapsed(next); }}>
                <Icon name={closed ? 'chevron-right' : 'chevron-down'} size={12} />
              </button>
            ) : <span className={d.treeToggle} aria-hidden="true" />}
            <button type="button" className={d.treeItem} aria-current={page.id === pageId ? 'page' : undefined} onClick={() => go(page.id)}>
              <span className={d.treeIcon} aria-hidden="true">{page.icon || (page.kind === 'whiteboard' ? <WhiteboardGlyph /> : <DocsIcon name="file" size={16} />)}</span>{/* kb-whiteboard */}
              <span className={d.railName}>{page.title}</span>{page.kind === 'whiteboard' && <span className="sr-only"> (whiteboard)</span>}
              {page.roles.length > 0 && <DocsIcon name="lock" size={12} />}
            </button>
          </div>
          {kids.length > 0 && !closed && <ul className={d.tree}>{tree(page.id, depth + 1)}</ul>}
        </li>
      );
    });

  const favouritePages = (pages || []).filter((p) => favourites.has(p.id));
  const stale = (pages || []).filter(isStale).sort((a, b) => a.updated_at.localeCompare(b.updated_at));
  const thisMonth = (pages || []).filter((p) => Date.now() - new Date(p.updated_at).getTime() < 30 * 86400000).length;
  const homePages = homeView === 'favourites' ? favouritePages : homeView === 'stale' ? stale : roots;

  return (
    <div className={`stack ${d.page}`}>
      <DocsNav />
      <div className="page-head">
        <div>
          <h1>Knowledge base</h1>
          <p className="muted">How your company works, written down once: policies, how-tos and answers everyone can find.</p>
        </div>
        <div className={d.inlineActions}>
          <button type="button" onClick={() => setUpdatesOpen(true)} aria-label={`Updates for you${unread ? `, ${unread} new` : ''}`}>
            <Icon name="bell" size={16} /> Updates{unread ? <span className={d.countBadge}>{unread}</span> : null}
          </button>
          {canEdit && <button type="button" onClick={() => setImportOpen(true)}><DocsIcon name="layers" size={16} /> Import</button>}{/* kb-import */}
          {canEdit && <button className="primary" onClick={() => startNew(current?.id || null)}><Icon name="plus" size={16} /> New page</button>}
        </div>
      </div>

      <ErrorNotice message={error} onRetry={() => { load(); }} />

      <div className={d.split}>
        <aside className={`${d.rail} ${d.kbRail}`} aria-label="Pages">
          {(spaces.length > 0 || canEdit) && (
            <SpacePicker spaces={spaces} value={space} canEdit={canEdit} onChange={setSpace}
              onChanged={(id) => { loadSpaces(); if (id !== undefined) setSpace(id); }} />
          )}
          <input type="search" aria-label="Search the knowledge base" placeholder="Search pages" value={search} onChange={(e) => setSearch(e.target.value)} />
          <SearchFilterBar value={filters} onChange={setFilters} spaces={spaces} people={people} />{/* kb-import */}
          <span className="sr-only" role="status" aria-live="polite">{results ? `${results.length} ${results.length === 1 ? 'page' : 'pages'} found` : ''}</span>
          {results ? (
            results.length === 0 ? <div style={{ padding: '4px 8px' }}><p className="muted" style={{ margin: '0 0 6px' }}>{search.trim() ? `No page mentions “${search.trim()}”${hasFilters(filters) ? ' with these filters' : ''}.` : 'No page matches these filters.'}</p><button type="button" className="small" onClick={() => { setSearch(''); setFilters(NO_FILTERS); }}>Clear search</button></div> : (
              <ul className={d.tree}>
                {results.map((r) => (
                  <li key={r.id}>
                    <button type="button" className={`${d.treeItem} ${d.resultItem}`} aria-current={r.id === pageId ? 'page' : undefined} onClick={() => go(r.id)}>
                      <span className={d.resultTitle}><span aria-hidden="true">{r.icon || <DocsIcon name="file" size={16} />}</span> {r.title}</span>
                      <Snippet text={r.snippet} />
                    </button>
                  </li>
                ))}
              </ul>
            )
          ) : !pages ? (
            <div style={{ display: 'grid', gap: 8, padding: 8 }} aria-busy="true">{[1, 2, 3, 4].map((n) => <Skeleton key={n} height={16} />)}</div>
          ) : (
            <>
              {favouritePages.length > 0 && (
                <>
                  <div className={d.railHead}><span>Favourites</span></div>
                  <ul className={d.tree}>
                    {favouritePages.map((page) => (
                      <li key={page.id}>
                        <button type="button" className={d.treeItem} aria-current={page.id === pageId ? 'page' : undefined} onClick={() => go(page.id)}>
                          <span className={d.treeIcon} aria-hidden="true">{page.icon || <DocsIcon name="file" size={16} />}</span><span className={d.railName}>{page.title}</span>
                        </button>
                      </li>
                    ))}
                  </ul>
                </>
              )}
              <div className={d.railHead}>
                <span>All pages</span>
                {canEdit && <button type="button" className={d.iconButton} aria-label="New page" title="New page" onClick={() => startNew(null)}><Icon name="plus" size={15} /></button>}
              </div>
              {pages.length === 0 ? <p className="muted" style={{ padding: '4px 8px' }}>No pages yet.</p> : <ul className={d.tree}>{tree(null, 0)}</ul>}
              {canEdit && (
                <button type="button" className={d.railItem} onClick={openTrash}>
                  <DocsIcon name="trash" size={16} /><span className={d.railName}>Trash</span>
                </button>
              )}
              <button type="button" className={d.railItem} onClick={() => setArchiveOpen(true)}>
                <DocsIcon name="folder" size={16} /><span className={d.railName}>Archived{archivedPages.length ? ` (${archivedPages.length})` : ''}</span>
              </button>
            </>
          )}
        </aside>

        <section className={d.main}>
          {mode === 'new' && template === undefined ? (
            <div className="stack">{/* kb-whiteboard: the New page flow also offers a whiteboard */}
              <TemplatePicker onPick={setTemplate} onCancel={() => setMode('view')} />
              <KbWhiteboardNew parentId={newParent} onCreated={async (id) => {
                if (space && !newParent) await rpc('docs', 'kb_set_space', { p_page: id, p_space: space }).catch(() => undefined);
                await load(); setMode('view'); go(id);
              }} />
            </div>
          ) : mode === 'new' ? (
            <PageEditor key={`new-${newParent}-${template?.id || 'blank'}`} pages={pages || []} parentId={newParent}
              body={template?.body_html || ''} startIcon={template?.icon || ''} onCancel={() => setMode('view')}
              onSaved={async (id) => {
                if (space && !newParent) await rpc('docs', 'kb_set_space', { p_page: id, p_space: space }).catch(() => undefined);
                await load(); setMode('view'); go(id);
              }} />
          ) : !pages ? (
            <div className="card" aria-busy="true"><SkeletonText lines={6} /></div>
          ) : !current ? (
            pageId ? (
              <div className="card"><EmptyState icon="search" title="That page isn’t here" line="It may have been moved to Trash, or you may not have access." action={{ label: 'All pages', onClick: () => go(null) }} /></div>
            ) : pages.length === 0 ? (
              <div className="card">
                <EmptyState icon="sparkle" title="Write your first page" line="Start with the question people ask you most. Returns policy? How to raise a purchase order?"
                  action={canEdit ? { label: 'New page', onClick: () => startNew(null) } : undefined} />
              </div>
            ) : (
              <div className="stack">
                {space && <SpaceHome spaceId={space} pages={pages} onGo={go} />}
                <RecentlyViewed onGo={go} />
                <div className="stats">
                  <Stat label="Pages" value={pages.length} note={`${roots.length} at the top level`} />
                  <Stat label="Updated this month" value={thisMonth} tone={thisMonth ? 'good' : undefined} note="Kept fresh in the last 30 days" />
                  <Stat label="Needs a review" value={stale.length} tone={stale.length ? 'warn' : 'good'} note={stale.length ? 'Not changed in 6 months or more' : 'Every page is recent'} />
                </div>
                <KbInsightsPanel onGo={go} />{/* kb-import */}
                {stale.length > 0 && homeView !== 'stale' && (
                  <section className={`card ${d.attention}`} aria-labelledby="kb-attention">
                    <h2 id="kb-attention"><Icon name="warn" size={16} /> Might be out of date</h2>
                    <ul className={d.attentionList}>
                      {stale.slice(0, 3).map((page) => <li key={page.id}><span className={`${d.flag} ${d.flagWarn}`}>Last changed {formatDate(page.updated_at)}</span><button type="button" className={d.linkButton} onClick={() => go(page.id)}>{page.title}</button></li>)}
                    </ul>
                    {stale.length > 3 && <div><button type="button" className="small" onClick={() => setHomeView('stale')}>Show all {stale.length}</button></div>}
                  </section>
                )}
                <Segmented<HomeView> label="Show pages" value={homeView} onChange={setHomeView} options={[
                  { value: 'top', label: `Top level ${roots.length}` },
                  { value: 'favourites', label: `Favourites ${favouritePages.length}` },
                  { value: 'stale', label: `Needs a review ${stale.length}` }
                ]} />
                {homePages.length === 0 ? (
                  <div className="card"><EmptyState compact tone={homeView === 'stale' ? 'done' : 'plain'} icon={homeView === 'stale' ? 'check' : 'star'}
                    title={homeView === 'stale' ? 'Nothing out of date' : 'No favourites yet'}
                    line={homeView === 'stale' ? 'Every page changed in the last six months.' : 'Open a page and press Add to favourites to pin it here.'}
                    action={{ label: 'Show top-level pages', onClick: () => setHomeView('top') }} /></div>
                ) : (
                  <div className={d.cardGrid}>
                    {homePages.map((page) => (
                      <button key={page.id} type="button" className={d.pageCard} onClick={() => go(page.id)}>
                        <span className={d.pageCardIcon} aria-hidden="true">{page.icon || <DocsIcon name="file" size={20} />}</span>
                        <strong>{page.title}</strong>
                        <span className="muted">{(children.get(page.id) || []).length ? `${(children.get(page.id) || []).length} pages inside · ` : ''}Updated {ago(page.updated_at)}{isStale(page) ? ' · needs a review' : ''}</span>
                      </button>
                    ))}
                  </div>
                )}
                {!space && <ActivityFeed onGo={go} />}
              </div>
            )
          ) : mode === 'edit' ? (
            body === null ? <div className="card"><SkeletonText lines={6} /></div> : (
              <PageEditor key={`edit-${current.id}-${current.version}`} page={current} body={body} pages={pages} onCancel={() => setMode('view')}
                onSaved={async () => { await load(); await loadBody(current.id); setMode('view'); }} />
            )
          ) : (
            <article className={`card ${d.article}`}>
              <div className={d.crumbs}>
                <button type="button" onClick={() => go(null)}>Knowledge base</button>
                {trail.map((p) => (
                  <span key={p.id} className={d.crumbPart}><Icon name="chevron-right" size={12} /><button type="button" onClick={() => go(p.id)}>{p.title}</button></span>
                ))}
              </div>
              <header className={d.articleHead}>
                <div style={{ minWidth: 0 }}>
                  <h2 className={d.articleTitle}><span aria-hidden="true">{current.icon || <DocsIcon name="file" size={16} />}</span> {current.title}</h2>
                  {isStale(current) && <p className={`${d.flag} ${d.flagWarn}`} style={{ margin: '6px 0 0' }}><Icon name="warn" size={14} /> Not changed since {formatDate(current.updated_at)}: check it is still right.</p>}
                  <p className={d.articleMeta}>
                    Updated {ago(current.updated_at)}{people.get(current.updated_by || current.created_by) ? ` by ${people.get(current.updated_by || current.created_by)}` : ''} · Version {current.version}
                    {current.roles.length > 0 && <> · <DocsIcon name="lock" size={12} /> {audience(current.roles)}</>}
                  </p>
                </div>
                <div className={d.inlineActions}>
                  {!isBoard && <KbPresence key={current.id} pageId={current.id} version={current.version} />}{/* [kb-coedit]; kb-whiteboard: the board shows its own */}
                  <button type="button" className={favourites.has(current.id) ? d.starOn : ''} aria-pressed={favourites.has(current.id)} onClick={() => toggleFavourite(current)}>
                    <Icon name="star" size={15} /> {favourites.has(current.id) ? 'Favourite' : 'Add to favourites'}
                  </button>
                  {canEdit && !isBoard && <button type="button" onClick={() => setMode('edit')}><DocsIcon name="pen" size={15} /> Edit</button>}
                  <button type="button" onClick={() => setHistory(true)}><DocsIcon name="history" size={15} /> History</button>
                  <PageAnalytics pageId={current.id} pageTitle={current.title} people={people} />{/* kb-import */}
                  {!isBoard && <ExportMenu title={current.title} icon={current.icon} html={body}
                    meta={`Version ${current.version} · updated ${formatDate(current.updated_at)}`} />}
                  {canEdit && !isBoard && body !== null && <button type="button" onClick={() => saveAsTemplate(current.title, current.icon, body)}><DocsIcon name="layers" size={15} /> Save as template</button>}
                </div>
              </header>
              <PageMeta pageId={current.id} version={current.version} spaces={spaces} onMoved={load} onOpenComments={() => setCommentsOpen(true)} />
              <KbPageTools pageId={current.id} pageTitle={current.title} hasChildren={(children.get(current.id) || []).length > 0} canEdit={canEdit} onChanged={load} onGo={go} />
              {quote && !commentsOpen && (
                <div className={d.quoteBar} role="status">
                  <span>“{quote.length > 80 ? `${quote.slice(0, 80)}…` : quote}”</span>
                  <button type="button" className="small primary" onClick={() => setCommentsOpen(true)}><Icon name="discuss" size={14} /> Comment on this</button>
                  <button type="button" className="small" onClick={() => setQuote('')}>Clear</button>
                </div>
              )}
              {isBoard ? (/* kb-whiteboard */
                <KbWhiteboard pageId={current.id} title={current.title} canEdit={canEdit} onTaskAdded={() => setTaskKey((n) => n + 1)}
                  onPageCreated={async (id) => { await load(); go(id); }} />
              ) : body === null ? <SkeletonText lines={6} /> : body.trim() ? (
                <div ref={proseRef} className={d.prose} onMouseUp={() => {
                  const text = (window.getSelection()?.toString() || '').trim();
                  if (text.length >= 3) setQuote(text.slice(0, 500));
                }} dangerouslySetInnerHTML={{ __html: cleanHtml(body) }} />
              ) : <p className="muted">This page is empty. {canEdit ? 'Press Edit to write it.' : ''}</p>}
              <KbEmbedLive root={proseRef} html={body} />

              {!isBoard && <PageAi page={current} body={body} canEdit={canEdit} onSaved={async () => { await load(); await loadBody(current.id); }} />}{/* kb-import */}
              <PageTasks key={`${current.id}-${taskKey}`} pageId={current.id} />

              {((children.get(current.id) || []).length > 0 || canEdit) && (
                <div className={d.section}>
                  <h3>Pages inside</h3>
                  {(children.get(current.id) || []).length > 0 && (
                    <div className={d.cardGrid}>
                      {(children.get(current.id) || []).map((page) => (
                        <button key={page.id} type="button" className={d.pageCard} onClick={() => go(page.id)}>
                          <span className={d.pageCardIcon} aria-hidden="true">{page.icon || <DocsIcon name="file" size={16} />}</span>
                          <strong>{page.title}</strong>
                          <span className="muted">Updated {ago(page.updated_at)}</span>
                        </button>
                      ))}
                    </div>
                  )}
                  {canEdit && (
                    <div className={d.inlineActions}>
                      <button type="button" onClick={() => startNew(current.id)}><Icon name="plus" size={15} /> Add a page inside</button>
                      <button type="button" className="danger" onClick={() => trashPage(current)}><DocsIcon name="trash" size={15} /> Move to Trash</button>
                    </div>
                  )}
                </div>
              )}
            </article>
          )}
        </section>
      </div>

      {current && (
        <CommentsDrawer open={commentsOpen} pageId={current.id} pageTitle={current.title} quote={quote}
          onClose={() => setCommentsOpen(false)} onQuoteUsed={() => setQuote('')} />
      )}
      <ArchivedDrawer open={archiveOpen} onClose={() => setArchiveOpen(false)} onChanged={load} onGo={(id) => go(id)} />
      {/* kb-import */}
      <KbImport open={importOpen} pages={(pages || []).map((p) => ({ id: p.id, title: p.title }))} spaces={spaces} parentId={current?.id || null}
        onClose={() => setImportOpen(false)} onDone={async (first) => { await load(); if (first) { setImportOpen(false); go(first); } }} />
      {/* end kb-import */}
      <UpdatesDrawer open={updatesOpen} onClose={() => setUpdatesOpen(false)} onGo={go} onCount={setUnread} />
      {current && (
        <HistoryDrawer open={history} page={current} currentBody={body || ''} people={people} canEdit={canEdit} onClose={() => setHistory(false)}
          onReverted={async () => { setHistory(false); await load(); await loadBody(current.id); }} />
      )}

      <Drawer open={!!trash} title="Trash" subtitle="Pages moved to Trash can be brought back." onClose={() => setTrash(null)}>
        {trash && trash.length === 0 ? (
          <EmptyState compact tone="done" icon="paid" title="Trash is empty" line="Nothing to bring back." />
        ) : (
          <ul className={d.versionList}>
            {(trash || []).map((page) => (
              <li key={page.id}>
                <span aria-hidden="true">{page.icon || <DocsIcon name="file" size={16} />}</span>
                <div className={d.nameStack}><span>{page.title}</span><span className="muted">Moved {ago(page.deleted_at)}</span></div>
                <button type="button" aria-label={`Restore ${page.title}`} onClick={() => restorePage(page)}>Restore</button>
              </li>
            ))}
          </ul>
        )}
      </Drawer>
    </div>
  );
}

// kb-whiteboard: tree icon for whiteboard pages
const WhiteboardGlyph = () => (
  <svg width="16" height="16" viewBox="0 0 16 16" fill="none" stroke="currentColor" strokeWidth="1.4"><rect x="1.5" y="2.5" width="13" height="9" rx="1.5" /><path d="M4 9l2.5-3 2 2L11 5" /><path d="M8 11.5V14" /></svg>
);

// ---------- Write or edit a page ----------

function PageEditor({ page, body, startIcon, pages, parentId, onCancel, onSaved }: {
  page?: Page; body?: string; startIcon?: string; pages: Page[]; parentId?: string | null; onCancel: () => void; onSaved: (id: string) => void;
}) {
  const editor = useRef<EditorHandle>(null);
  const [title, setTitle] = useState(page?.title || '');
  const [icon, setIcon] = useState(page?.icon || startIcon || '');
  const [parent, setParent] = useState(page ? page.parent_id || '' : parentId || '');
  const [roles, setRoles] = useState<string[]>(page?.roles || []);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  // Saved drafts (8472)
  const meta = useRef({ title, icon });
  meta.current = { title, icon };
  const draft = useKbDraft(page?.id || (parentId ? `new:${parentId}` : 'new'), page?.version ?? null, { title: page?.title || '', icon: page?.icon || startIcon || '', body_html: body || '' },
    useCallback(() => ({ ...meta.current, body_html: editor.current?.html() || '' }), []));
  useEffect(() => { draft.changed(); }, [title, icon]);
  const cancel = async () => {
    if (draft.isDirty() && !window.confirm('Discard your changes to this page?')) return;
    await draft.clear();
    onCancel();
  };

  // A page cannot go inside itself or anything under it
  const blocked = useMemo(() => {
    const out = new Set<string>();
    if (!page) return out;
    const walk = (id: string) => {
      out.add(id);
      pages.filter((p) => p.parent_id === id).forEach((p) => walk(p.id));
    };
    walk(page.id);
    return out;
  }, [page, pages]);

  // [kb-coedit] live session for an existing page
  const editorRoot = () => editor.current?.root() || null;
  const live = useKbLive({ pageId: page?.id || '', version: page?.version || 0, initialHtml: body || '', editor: editorRoot });
  const [conflict, setConflict] = useState<Extract<LiveSaveResult, { status: 'conflict' }> | null>(null);
  const force = useRef(false);

  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        const data: any = { title, icon, body_html: editor.current?.html() || '', parent_id: parent || null, roles };
        // [kb-coedit] existing pages: versioned save that knows about the live session
        if (page) {
          const result = await saveLive(page.id, data, live, force.current);
          force.current = false;
          if (result.status === 'conflict') { setConflict(result); return; }
          setConflict(null);
          live.announceSaved(result.version);
          toast.success('Page saved', { detail: title });
          await draft.clear();
          await onSaved(result.id);
          return;
        }
        const saved = await rpc<{ id: string }>('docs', 'kb_save', { p_page: null, p_data: data });
        toast.success(page ? 'Page saved' : 'Page published', { detail: title });
        await draft.clear();
        await onSaved(saved.id);
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <form className={`card stack ${d.article}`} onSubmit={submit}>
      {draft.offer && (
        <DraftOffer when={draft.offer.updated_at}
          onRestore={() => {
            const o = draft.offer!;
            setTitle(o.title); setIcon(o.icon); editor.current?.setHtml(o.body_html); draft.dismissOffer();
          }}
          onDiscard={() => { draft.clear(); }} />
      )}
      <div className={d.titleRow}>
        <label className={d.iconField}>Icon<input value={icon} onChange={(e) => setIcon(e.target.value)} maxLength={16} placeholder="Optional" /></label>
        <label style={{ flex: 1 }}>Title<input required autoFocus={!page} maxLength={200} value={title} onChange={(e) => setTitle(e.target.value)} placeholder="Returns and refunds policy" /></label>
      </div>
      {page && <LiveAvatars live={live} />}{/* [kb-coedit] */}
      <div style={{ position: 'relative' }}>
        <DocsEditor ref={editor} initial={body || ''} label="Page text" onChange={draft.changed} />
        {page && <LiveTags live={live} editor={editorRoot} />}
      </div>
      {conflict && (
        <div className="card stack" role="alert" style={{ borderColor: 'var(--warning, #d97706)' }}>
          <strong>This page was changed by {conflict.changed_by} — review changes</strong>
          <span className="muted">They saved version {conflict.version} after you started editing, outside this live session. Compare, then choose.</span>
          <CompareView olderHtml={conflict.body_html} newerHtml={editor.current?.html() || ''} olderLabel={`v${conflict.version} (${conflict.changed_by})`} newerLabel="Your version" />
          <div className="form-actions">
            <button type="submit" className="primary" onClick={() => { force.current = true; }}>Save mine over theirs</button>
            <button type="button" onClick={() => { setConflict(null); force.current = false; }}>Keep editing</button>
          </div>
        </div>
      )}
      {/* kb-import: opt-in AI draft; inserted only when the person accepts it */}
      <DraftAi title={title} onInsert={(html) => { editor.current?.focus(); document.execCommand('insertHTML', false, cleanHtml(html)); }} />
      <details className={d.more}>
        <summary>Where it lives and who can read it</summary>
        <div className="stack" style={{ marginTop: 12 }}>
          <label>Inside
            <select value={parent} onChange={(e) => setParent(e.target.value)}>
              <option value="">Top level</option>
              {pages.filter((p) => !blocked.has(p.id)).map((p) => <option key={p.id} value={p.id}>{p.icon} {p.title}</option>)}
            </select>
          </label>
          <RoleChecks value={roles} onChange={setRoles} legend="Who can read this page" />
        </div>
      </details>
      <ErrorNotice message={error} />
      <div className="form-actions">
        <button disabled={busy} aria-busy={busy} className="primary">{busy ? 'Saving…' : page ? 'Save page' : 'Publish page'}</button>
        <button type="button" onClick={cancel}>Cancel</button>
        {draft.status && <span className="muted" role="status" style={{ alignSelf: 'center', fontSize: 12 }}>{draft.status}</span>}
      </div>
    </form>
  );
}

// ---------- Earlier versions ----------

function HistoryDrawer({ open, page, currentBody, people, canEdit, onClose, onReverted }: {
  open: boolean; page: Page; currentBody: string; people: Map<string, string>; canEdit: boolean; onClose: () => void; onReverted: () => void;
}) {
  const [revisions, setRevisions] = useState<any[] | null>(null);
  const [preview, setPreview] = useState<{ id: string; html: string; compare?: boolean } | null>(null);
  const { busy, run } = useSubmit();

  useEffect(() => {
    if (!open) return;
    setPreview(null);
    select('kb_revisions', 'id,version,title,edited_by,created_at', (q) => q.eq('page_id', page.id).order('version', { ascending: false }).limit(50))
      .then(setRevisions).catch(() => setRevisions([]));
  }, [open, page.id, page.version]);

  const show = async (id: string, compare = false) => {
    if (preview?.id === id && !!preview.compare === compare) return setPreview(null);
    const [row] = await select<{ body_html: string }>('kb_revisions', 'body_html', (q) => q.eq('id', id).limit(1));
    setPreview({ id, html: row?.body_html || '', compare });
  };

  const revert = (rev: any) => run(async () => {
    try {
      await rpc('docs', 'kb_revert', { p_page: page.id, p_revision: rev.id });
      toast.success('Earlier version brought back', { detail: `Version ${rev.version} of ${rev.title}` });
      onReverted();
    } catch (err: any) {
      toast.error('Not brought back', { detail: err.message });
    }
  });

  return (
    <Drawer open={open} title="Page history" subtitle={`${page.title} · now on version ${page.version}`} onClose={onClose}>
      {!revisions ? <div aria-busy="true"><SkeletonText lines={4} /></div> :
 revisions.length === 0 ? (
        <EmptyState compact icon="clock" title="No earlier versions" line="Each time someone saves a change, the version before it is kept here." />
      ) : (
        <ul className={d.revList}>
          {revisions.map((rev) => (
            <li key={rev.id}>
              <div className={d.revHead}>
                <span className={d.versionNo}>v{rev.version}</span>
                <div className={d.nameStack}>
                  <strong>{rev.title}</strong>
                  <span className="muted">{people.get(rev.edited_by) || 'Someone'} · {formatDate(rev.created_at)} · replaced {ago(rev.created_at)}</span>
                </div>
              </div>
              <div className={d.inlineActions}>
                <button type="button" aria-expanded={preview?.id === rev.id} onClick={() => show(rev.id).catch((err) => toast.error(err.message))}>{preview?.id === rev.id && !preview.compare ? 'Hide' : 'Preview'}</button>
                <button type="button" aria-expanded={preview?.id === rev.id && !!preview.compare} onClick={() => show(rev.id, true).catch((err) => toast.error(err.message))}>{preview?.id === rev.id && preview.compare ? 'Hide changes' : 'Compare with now'}</button>
                {canEdit && <button type="button" disabled={busy} aria-label={`Bring back version ${rev.version}`} onClick={() => revert(rev)}><DocsIcon name="restore" size={15} /> Bring back</button>}
              </div>
              {preview?.id === rev.id && (preview.compare
                ? <CompareView olderHtml={preview.html} newerHtml={currentBody} olderLabel={`v${rev.version}`} newerLabel={`v${page.version} (now)`} />
                : <div className={`${d.prose} ${d.revPreview}`} dangerouslySetInnerHTML={{ __html: cleanHtml(preview.html) }} />)}
            </li>
          ))}
        </ul>
      )}
    </Drawer>
  );
}
