// Sub-accounts: puts accounts under their parents for the chart of accounts and the financial statements.

export type TreeAccount = { id: string; parent_id?: string | null; code: string; name: string };
export type ReportRow = {
  account_id?: string;
  code?: string;
  name: string;
  amount: number | string;
  previous?: number;
};
// A line is an account's own figure; a total closes a parent that has sub-accounts shown above it
export type ReportLine = { kind: 'heading' | 'line' | 'total'; depth: number; row: ReportRow };

const byCode = (a: { code?: string; name: string }, b: { code?: string; name: string }) =>
  String(a.code || a.name).localeCompare(String(b.code || b.name));

const childrenOf = <T extends TreeAccount>(accounts: T[]) => {
  const ids = new Set(accounts.map((a) => a.id));
  const children = new Map<string, T[]>();
  accounts.forEach((a) => {
    // A parent that isn't in the list (filtered out) leaves its sub-accounts at the top
    const key = a.parent_id && ids.has(a.parent_id) ? a.parent_id : '';
    children.set(key, [...(children.get(key) || []), a]);
  });
  return children;
};

// Every account in reading order with how deep it sits
export function flattenAccounts<T extends TreeAccount>(accounts: T[]): { account: T; depth: number }[] {
  const children = childrenOf(accounts);
  const walk = (parent: string, depth: number): { account: T; depth: number }[] =>
    [...(children.get(parent) || [])]
      .sort(byCode)
      .flatMap((account) => [{ account, depth }, ...walk(account.id, depth + 1)]);
  return walk('', 0);
}

// The account and everything under it, which can't become its parent
export function selfAndBelow(accounts: TreeAccount[], id: string): Set<string> {
  const children = childrenOf(accounts);
  const walk = (at: string): string[] => [at, ...(children.get(at) || []).flatMap((a) => walk(a.id))];
  return new Set(walk(id));
}

const COST_OF_SALES = ['5000', '5100'];
// Matches accounting.cost_of_sales_codes in the database: 5000, 5100 and every account under them
export function costOfSalesCodes(accounts: TreeAccount[]): Set<string> {
  const byId = new Map(accounts.map((a) => [a.id, a]));
  const below = accounts
    .filter((a) => COST_OF_SALES.includes(a.code))
    .flatMap((a) => Array.from(selfAndBelow(accounts, a.id)));
  return new Set([...COST_OF_SALES, ...below.map((id) => byId.get(id)!.code)]);
}

const cents = (value: unknown) => Math.round(Number(value || 0) * 100);

// Report rows with sub-accounts under their parent and a total for each parent. Rows keep their own figures, so the
// lines still add up to the report's total. With no sub-accounts the rows come back as they were.
export function treeRows(rows: ReportRow[], accounts: TreeAccount[]): ReportLine[] {
  const plain = rows.map((row): ReportLine => ({ kind: 'line', depth: 0, row }));
  if (!accounts.some((a) => a.parent_id)) return plain;
  const byId = new Map(accounts.map((a) => [a.id, a]));
  const rowOf = new Map(rows.filter((r) => r.account_id).map((r) => [r.account_id!, r]));

  // Accounts with a figure, plus the parents above them
  const needed = new Set<string>();
  rowOf.forEach((_, id) => {
    for (let at = byId.get(id); at && !needed.has(at.id); at = at.parent_id ? byId.get(at.parent_id) : undefined)
      needed.add(at.id);
  });
  const children = childrenOf(accounts.filter((a) => needed.has(a.id)));

  const walk = (account: TreeAccount, depth: number): { lines: ReportLine[]; now: number; then: number } => {
    const own = rowOf.get(account.id);
    const below = [...(children.get(account.id) || [])].sort(byCode).map((a) => walk(a, depth + 1));
    const now = cents(own?.amount) + below.reduce((t, b) => t + b.now, 0);
    const then = cents(own?.previous) + below.reduce((t, b) => t + b.then, 0);
    const blank = { account_id: account.id, code: account.code, name: account.name, amount: 0, previous: 0 };
    if (!below.length) return { lines: [{ kind: 'line', depth, row: own || blank }], now, then };
    return {
      lines: [
        own ? { kind: 'line', depth, row: own } : { kind: 'heading', depth, row: blank },
        ...below.flatMap((b) => b.lines),
        { kind: 'total', depth, row: { name: `Total ${account.name}`, amount: now / 100, previous: then / 100 } },
      ],
      now,
      then,
    };
  };
  // Rows with no account of their own, such as earnings, stay as they are after the rest
  const loose = plain.filter(({ row }) => !row.account_id || !byId.has(row.account_id));
  return [...[...(children.get('') || [])].sort(byCode).flatMap((a) => walk(a, 0).lines), ...loose];
}
