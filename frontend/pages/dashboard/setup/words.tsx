import { useCallback, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import { confirmDialog } from '@/components/ConfirmDialog';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import {
  call,
  loadCatalogue,
  many,
  withDrafts,
  type Catalogue,
  type Change,
  type Draft,
  type EditorData,
} from '@/components/words/data';
import { AddDialog, ReplaceDialog } from '@/components/words/Dialogs';
import { Drafts, People, publishQuestion, Versions } from '@/components/words/Panels';
import WordList from '@/components/words/WordList';
import useSubmit from '@/lib/useSubmit';
import { applyWords, isPreviewing, startPreview, type LiveWords } from '@/lib/words/live';

// Words and language (migration 9140): a company changes ErpJoy's own wording, with drafts, publishing and going back
export default function WordsPage() {
  return (
    <AppShell>
      <WordsApp />
    </AppShell>
  );
}

type Tab = 'words' | 'drafts' | 'versions' | 'people';

function WordsApp() {
  const tenant = useAccount()?.tenantId || '';
  const [data, setData] = useState<EditorData | null>(null);
  const [catalogue, setCatalogue] = useState<Catalogue | null>(null);
  const [error, setError] = useState('');
  const [tab, setTab] = useState<Tab>('words');
  const [area, setArea] = useState('');
  const [dialog, setDialog] = useState<{ kind: 'replace' | 'add'; text: string } | null>(null);
  const { busy, run } = useSubmit();

  const load = useCallback(
    () =>
      call<EditorData>('editor')
        .then((d) => {
          setData(d);
          setError('');
        })
        .catch((e) => setError(e.message)),
    [],
  );
  const loadAll = useCallback(() => {
    load();
    loadCatalogue()
      .then(setCatalogue)
      .catch((e) => setError(e.message));
  }, [load]);
  useEffect(() => {
    loadAll();
  }, [loadAll]);

  const act = (work: () => Promise<unknown>, failed: string) =>
    run(async () => {
      try {
        await work();
      } catch (e: any) {
        toast.error(failed, { detail: e.message });
      }
      await load();
    });
  const save = (changes: Change[], done: string) =>
    act(async () => {
      await call('draft_save', { p_items: changes });
      setDialog(null);
      toast.success(done, { detail: 'Publish when you’re ready. Until then only the draft changes.' });
    }, 'Could not save');
  const discard = async (drafts: Draft[] | null) => {
    if (!drafts && !(await confirmDialog(`Remove all ${many(data!.drafts.length, 'draft')}? This can’t be undone.`)))
      return;
    act(async () => {
      await call('draft_discard', {
        p_items: drafts && drafts.map(({ area: where, source }) => ({ area: where, source })),
      });
      toast.success(drafts ? 'Draft removed' : 'Drafts removed');
    }, 'Could not remove');
  };
  const nowLive = (result: LiveWords, title: string) => {
    applyWords(tenant, result);
    toast.success(title, { detail: 'Your team sees it from the next page they open.' });
  };
  const publish = async () => {
    if (!(await confirmDialog(publishQuestion(data!), { confirmLabel: 'Publish', danger: false }))) return;
    act(
      async () =>
        nowLive(await call<LiveWords>('publish', { p_mark: data!.mark, p_note: null }), 'New wording published'),
      'Could not publish',
    );
  };
  const restore = async (number: number) => {
    const question = number
      ? `Go back to version ${number}? It becomes the wording everyone sees.`
      : 'Use ErpJoy’s own wording? Your changes stay in the list of versions, so you can bring them back.';
    if (!(await confirmDialog(question, { confirmLabel: number ? 'Go back' : 'Use ErpJoy’s wording', danger: false })))
      return;
    act(
      async () =>
        nowLive(
          await call<LiveWords>('restore', { p_number: number }),
          number ? `Version ${number} is back` : 'Back to ErpJoy’s wording',
        ),
      'Could not go back',
    );
  };
  const savePeople = (edit: string[], publishers: string[]) =>
    act(async () => {
      await call('settings_save', { p_edit_roles: edit, p_publish_roles: publishers });
      toast.success('Saved');
    }, 'Could not save');

  const count = data?.drafts.length || 0;
  const tabs: [Tab, string][] = [
    ['words', 'Words'],
    ['drafts', count ? `Drafts (${count.toLocaleString()})` : 'Drafts'],
    ['versions', 'Versions'],
    ...(data?.owner ? [['people', 'Who can change wording'] as [Tab, string]] : []),
  ];

  return (
    <div className="stack">
      <div className="page-head">
        <div>
          <h1>Words and language</h1>
          <p className="muted">
            Change what ErpJoy calls things on your screens. Names, notes and amounts you’ve entered are never changed.
            PDFs, emails and customer pages keep their own wording.
          </p>
        </div>
        {data && count > 0 && (
          <div className="row-actions">
            {!isPreviewing() && (
              <button
                type="button"
                disabled={busy}
                onClick={() => startPreview(tenant, withDrafts(data.live.words, data.drafts))}
              >
                Preview
              </button>
            )}
            {data.can_publish && (
              <button type="button" className="primary" disabled={busy} onClick={publish}>
                Publish {many(count, 'change')}
              </button>
            )}
          </div>
        )}
      </div>
      <ErrorNotice message={error} onRetry={loadAll} />
      {!error && (!data || !catalogue) && <SkeletonTable rows={8} columns={3} />}
      {data && catalogue && (
        <>
          <div className="tabs" role="group" aria-label="Words and language">
            {tabs.map(([key, name]) => (
              <button
                key={key}
                type="button"
                className={tab === key ? 'active' : ''}
                aria-pressed={tab === key}
                onClick={() => setTab(key)}
              >
                {name}
              </button>
            ))}
          </div>
          {tab === 'words' && (
            <WordList
              data={data}
              catalogue={catalogue}
              area={area}
              setArea={setArea}
              busy={busy}
              save={save}
              openReplace={(text) => setDialog({ kind: 'replace', text })}
              openAdd={(text) => setDialog({ kind: 'add', text })}
            />
          )}
          {tab === 'drafts' && <Drafts data={data} busy={busy} discard={discard} />}
          {tab === 'versions' && <Versions data={data} busy={busy} restore={restore} />}
          {tab === 'people' && data.owner && <People data={data} busy={busy} save={savePeople} />}
          {dialog?.kind === 'replace' && (
            <ReplaceDialog
              data={data}
              catalogue={catalogue}
              area={area}
              from={dialog.text}
              busy={busy}
              onClose={() => setDialog(null)}
              save={save}
            />
          )}
          {dialog?.kind === 'add' && (
            <AddDialog
              data={data}
              catalogue={catalogue}
              area={area}
              text={dialog.text}
              busy={busy}
              onClose={() => setDialog(null)}
              save={save}
            />
          )}
        </>
      )}
    </div>
  );
}
