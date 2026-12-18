// kb-mobile (8484): language versions of a knowledge base page's CONTENT. The app interface stays English.
// Anyone who can read the page can read its translations; page editors can write one by hand in the normal editor.
// "Translate with AI" is opt-in (same aiFor gate as KbAi): it fills the editor with a draft marked as AI, and nothing
// is saved until the person reviews it and presses Save.
import Link from 'next/link';
import { useEffect, useRef, useState } from 'react';
import DocsEditor, { EditorHandle } from '@/components/DocsEditor';
import { cleanHtml } from '@/components/DocsUi';
import { useAiStatus } from '@/components/KbAi';
import { hydrateKbImages } from '@/components/KbEditorKit';
import { toast } from '@/components/Toast';
import { currentTenantId, rpc } from '@/lib/db';
import { KB_LANGS, langOf } from '@/lib/kbLangs';
import { getSupabase } from '@/lib/supabase';
import d from '@/styles/docs.module.css';

export type TranslationInfo = { lang: string; title: string; source_version: number; page_version: number; out_of_date: boolean; ai_drafted: boolean; updated_at: string };
type Full = TranslationInfo & { body_html: string };

async function aiTranslate(page: string, lang: string): Promise<{ title: string; html: string }> {
  const [{ data: session }, tenant] = await Promise.all([getSupabase().auth.getSession(), currentTenantId()]);
  const r = await fetch('/api/docs/kb-translate', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${session.session?.access_token || ''}` },
    body: JSON.stringify({ tenant, page, lang })
  });
  const json = await r.json().catch(() => null);
  if (!r.ok) throw new Error(json?.error || 'The AI translation did not work.');
  return { title: String(json?.title || ''), html: cleanHtml(String(json?.html || '')) };
}

// Translated page body, right-to-left for Arabic and Urdu
export function TranslatedBody({ html, lang }: { html: string; lang: string }) {
  const ref = useRef<HTMLDivElement>(null);
  useEffect(() => { hydrateKbImages(ref.current); }, [html]);
  const info = langOf(lang);
  return <div ref={ref} className={d.prose} lang={lang} dir={info?.rtl ? 'rtl' : 'ltr'} style={info?.rtl ? { textAlign: 'right' } : undefined}
    dangerouslySetInnerHTML={{ __html: cleanHtml(html) }} />;
}

export function OutOfDate({ t }: { t: { out_of_date: boolean; source_version: number; page_version: number } }) {
  if (!t.out_of_date) return null;
  return <span className={`${d.flag} ${d.flagWarn}`} title={`Written from version ${t.source_version}; the page is now version ${t.page_version}`}>Out of date</span>;
}

export default function KbTranslations({ page, canEdit, lang, onLang }: {
  page: { id: string; title: string; version: number }; canEdit: boolean; lang: string; onLang: (lang: string) => void;
}) {
  const [list, setList] = useState<TranslationInfo[]>([]);
  const [shown, setShown] = useState<Full | null>(null);
  const [editing, setEditing] = useState<string>('');
  const [error, setError] = useState('');

  const load = () => rpc<TranslationInfo[]>('docs', 'kb_translations_list', { p_page: page.id }).then(setList).catch(() => setList([]));
  useEffect(() => { setList([]); setShown(null); setEditing(''); setError(''); load(); }, [page.id, page.version]);
  useEffect(() => {
    setShown(null);
    if (!lang) return;
    rpc<Full | null>('docs', 'kb_translation_get', { p_page: page.id, p_lang: lang })
      .then((t) => { if (t) setShown(t); else onLang(''); })
      .catch((err) => setError(err.message));
  }, [lang, page.id, page.version]);

  return (
    <div className={d.section} style={{ marginTop: 0 }}>
      <div className={d.inlineActions} style={{ alignItems: 'center' }}>
        <label style={{ display: 'flex', gap: 6, alignItems: 'center', margin: 0 }}>
          <span className="muted">Read in</span>
          <select aria-label="Page language" value={lang} onChange={(e) => onLang(e.target.value)} disabled={list.length === 0} style={{ width: 'auto' }}>
            <option value="">English (original)</option>
            {list.map((t) => <option key={t.lang} value={t.lang}>{langOf(t.lang)?.name || t.lang}{t.out_of_date ? ' (out of date)' : ''}</option>)}
          </select>
        </label>
        {canEdit && !editing && (
          <button type="button" className="small" onClick={() => setEditing(lang || list.find((t) => t.out_of_date)?.lang || KB_LANGS.find((l) => !list.some((t) => t.lang === l.code))?.code || 'ar')}>
            {lang ? 'Edit this translation' : 'Add a translation'}
          </button>
        )}
      </div>
      {error && <p className="notice" role="alert">{error}</p>}
      {editing && (
        <TranslationEditor key={`${page.id}-${editing}`} page={page} startLang={editing} existing={list}
          onClose={() => setEditing('')}
          onSaved={(saved) => { setEditing(''); load(); onLang(saved); if (saved === lang) setShown(null); }} />
      )}
      {!editing && lang && shown && (
        <article aria-label={`${langOf(lang)?.name} version`} style={{ marginTop: 12 }}>
          <p className="muted" style={{ margin: '0 0 6px', display: 'flex', gap: 8, flexWrap: 'wrap', alignItems: 'center' }}>
            {langOf(lang)?.name} version · written from version {shown.source_version}
            <OutOfDate t={shown} />
            {shown.ai_drafted && <span className={d.flag}>AI draft, reviewed by a person</span>}
          </p>
          <h2 className={d.articleTitle} lang={lang} dir={langOf(lang)?.rtl ? 'rtl' : 'ltr'}>{shown.title}</h2>
          <TranslatedBody html={shown.body_html} lang={lang} />
        </article>
      )}
    </div>
  );
}

function TranslationEditor({ page, startLang, existing, onClose, onSaved }: {
  page: { id: string; title: string; version: number }; startLang: string; existing: TranslationInfo[];
  onClose: () => void; onSaved: (lang: string) => void;
}) {
  const ai = useAiStatus();
  const editor = useRef<EditorHandle>(null);
  const [lang, setLang] = useState(startLang);
  const [title, setTitle] = useState('');
  const [initial, setInitial] = useState<string | null>(null);
  const [aiDrafted, setAiDrafted] = useState(false);
  const [busy, setBusy] = useState('');
  const [error, setError] = useState('');
  const info = langOf(lang);

  useEffect(() => {
    setInitial(null); setAiDrafted(false); setError('');
    rpc<Full | null>('docs', 'kb_translation_get', { p_page: page.id, p_lang: lang })
      .then((t) => { setTitle(t?.title || ''); setInitial(t?.body_html || ''); setAiDrafted(!!t?.ai_drafted); })
      .catch((err) => { setError(err.message); setInitial(''); });
  }, [lang]);

  const translate = async () => {
    setBusy('ai'); setError('');
    try {
      const draft = await aiTranslate(page.id, lang);
      setTitle(draft.title || title);
      editor.current?.setHtml(draft.html);
      setAiDrafted(true);
      toast.success('AI draft ready. Read it through before you save.');
    } catch (err: any) { setError(err.message); }
    finally { setBusy(''); }
  };

  const save = async () => {
    setBusy('save'); setError('');
    try {
      await rpc('docs', 'kb_translation_save', { p_page: page.id, p_lang: lang, p_title: title, p_body_html: editor.current?.html() || '', p_ai_drafted: aiDrafted });
      toast.success(`${info?.name} version saved`);
      onSaved(lang);
    } catch (err: any) { setError(err.message); }
    finally { setBusy(''); }
  };

  const remove = async () => {
    if (!window.confirm(`Delete the ${info?.name} version of this page?`)) return;
    setBusy('delete');
    try { await rpc('docs', 'kb_translation_delete', { p_page: page.id, p_lang: lang }); onSaved(''); }
    catch (err: any) { setError(err.message); }
    finally { setBusy(''); }
  };

  const has = existing.some((t) => t.lang === lang);
  return (
    <section className="card stack" aria-label="Translation editor" style={{ marginTop: 12 }}>
      <div className={d.inlineActions} style={{ alignItems: 'end' }}>
        <label style={{ margin: 0 }}>Language
          <select value={lang} onChange={(e) => setLang(e.target.value)} disabled={!!busy}>
            {KB_LANGS.map((l) => <option key={l.code} value={l.code}>{l.name}{existing.some((t) => t.lang === l.code) ? ' (has a version)' : ''}</option>)}
          </select>
        </label>
        {ai && (ai.on
          ? <button type="button" className="small" disabled={!!busy} onClick={translate}>{busy === 'ai' ? 'Translating…' : 'Translate with AI'}</button>
          : <span className="muted" style={{ fontSize: 13 }}>AI translation is off for your company. {ai.canManage ? <Link href="/dashboard/setup/ai">Turn it on in Settings → AI</Link> : 'Ask an admin to turn it on in Settings → AI'}. You can still write it by hand.</span>)}
      </div>
      {aiDrafted && <p className="notice" style={{ margin: 0 }}>Written by AI. Check every line against the English page before you save.</p>}
      <label>Title ({info?.name})
        <input value={title} maxLength={200} onChange={(e) => setTitle(e.target.value)} lang={lang} dir={info?.rtl ? 'rtl' : 'ltr'} placeholder={page.title} />
      </label>
      {initial === null ? <p className="muted">Loading…</p> : (
        <div lang={lang} dir={info?.rtl ? 'rtl' : 'ltr'}>
          <DocsEditor key={lang} ref={editor} initial={initial} label={`${info?.name} page text`} />
        </div>
      )}
      <p className="muted" style={{ margin: 0, fontSize: 13 }}>Saving marks this version as matching page version {page.version}.</p>
      {error && <p className="notice" role="alert">{error}</p>}
      <div className={d.inlineActions}>
        <button type="button" className="primary" disabled={!!busy || !title.trim() || initial === null} onClick={save}>{busy === 'save' ? 'Saving…' : 'Save translation'}</button>
        <button type="button" disabled={!!busy} onClick={onClose}>Cancel</button>
        {has && <button type="button" className="danger" disabled={!!busy} onClick={remove}>Delete this version</button>}
      </div>
    </section>
  );
}

// Search hits inside translations (shown under the normal results)
export function TranslationHits({ query, onGo }: { query: string; onGo: (id: string, lang: string) => void }) {
  const [hits, setHits] = useState<any[]>([]);
  useEffect(() => {
    const words = query.trim();
    if (words.length < 2) { setHits([]); return; }
    const t = setTimeout(() => {
      rpc<any[]>('docs', 'kb_search_translations', { p_query: words, p_limit: 10 }).then(setHits).catch(() => setHits([]));
    }, 300);
    return () => clearTimeout(t);
  }, [query]);
  if (!hits.length) return null;
  return (
    <div>
      <div className={d.railHead}><span>In translations</span></div>
      <ul className={d.tree}>
        {hits.map((h) => (
          <li key={`${h.id}-${h.lang}`}>
            <button type="button" className={d.treeItem} onClick={() => onGo(h.id, h.lang)} lang={h.lang} dir={langOf(h.lang)?.rtl ? 'rtl' : 'ltr'}>
              <span className={d.railName}>{h.title}</span> <span className="muted" dir="ltr">({langOf(h.lang)?.name})</span>
            </button>
          </li>
        ))}
      </ul>
    </div>
  );
}
