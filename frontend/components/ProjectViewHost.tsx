import ProjectCalendar from '@/components/ProjectCalendar';
import ProjectTable, { GROUP_LABELS, GroupBy, SortKey } from '@/components/ProjectTable';
import v from '@/styles/ProjectViews.module.css';

export type ViewLayout = { group: GroupBy; sort: SortKey; dir: 1 | -1 };
export const DEFAULT_LAYOUT: ViewLayout = { group: 'none', sort: 'due_date', dir: 1 };

// Renders the calendar and table views added in wave 1, so the project page stays small
export default function ProjectViewHost({ view, tasks, stages, people, names, editable, layout, onLayout, onOpen, onChanged }: {
  view: 'calendar' | 'table'; tasks: any[]; stages: any[]; people: any[]; names: Map<string, string>; editable: boolean;
  layout: ViewLayout; onLayout: (next: ViewLayout) => void; onOpen: (id: string) => void; onChanged: () => Promise<void>;
}) {
  if (view === 'calendar') return <ProjectCalendar tasks={tasks} editable={editable} onOpen={onOpen} onChanged={onChanged} />;
  const onSort = (key: SortKey) => onLayout({ ...layout, sort: key, dir: layout.sort === key && layout.dir === 1 ? -1 : 1 });
  return (
    <>
      <div className={v.viewsBar}>
        <label>Group by{' '}
          <select value={layout.group} onChange={(e) => onLayout({ ...layout, group: e.target.value as GroupBy })}>
            {(Object.keys(GROUP_LABELS) as GroupBy[]).map((k) => <option key={k} value={k}>{GROUP_LABELS[k]}</option>)}
          </select>
        </label>
        <small>Click a column heading to sort.</small>
      </div>
      <ProjectTable tasks={tasks} stages={stages} people={people} names={names} editable={editable} groupBy={layout.group}
        sortKey={layout.sort} sortDir={layout.dir} onSort={onSort} onOpen={onOpen} onChanged={onChanged} />
    </>
  );
}
