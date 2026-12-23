import { money } from '@/lib/api';

// The extra accounts a bank rule shares a line between. Whatever they don't take goes to the rule's main account,
// so the entry always adds up to the bank line.
export type RuleSplit = { account_id: string; kind: 'percent' | 'amount'; value: number | string };

const EXAMPLE = 100;
const MAX_SPLITS = 20;

export const cleanSplits = (splits: RuleSplit[] | undefined) =>
  (splits || [])
    .filter((s) => s.account_id || String(s.value).trim() !== '')
    .map((s) => ({ ...s, value: String(s.value) }));

export default function BankRuleSplits({
  splits,
  accounts,
  onChange,
}: {
  splits: RuleSplit[];
  accounts: any[];
  onChange: (splits: RuleSplit[]) => void;
}) {
  const update = (index: number, patch: Partial<RuleSplit>) =>
    onChange(splits.map((s, i) => (i === index ? { ...s, ...patch } : s)));
  const taken = splits.reduce(
    (sum, s) => sum + (s.kind === 'percent' ? (EXAMPLE * Number(s.value || 0)) / 100 : Number(s.value || 0)),
    0,
  );
  const percent = splits.reduce((sum, s) => sum + (s.kind === 'percent' ? Number(s.value || 0) : 0), 0);

  return (
    <fieldset style={{ border: 0, padding: 0, margin: '12px 0' }}>
      <legend className="sr-only">Split between accounts</legend>
      {splits.map((split, index) => (
        <div key={index} className="row" style={{ gap: 8, flexWrap: 'wrap', marginBottom: 8 }}>
          <select
            required
            aria-label={`Split ${index + 1} account`}
            style={{ flex: '2 1 180px' }}
            value={split.account_id}
            onChange={(e) => update(index, { account_id: e.target.value })}
          >
            <option value="">Choose an account</option>
            {accounts.map((account) => (
              <option key={account.id} value={account.id}>
                {account.code} {account.name}
              </option>
            ))}
          </select>
          <input
            required
            aria-label={`Split ${index + 1} value`}
            style={{ flex: '1 1 90px' }}
            type="number"
            min="0.01"
            max={split.kind === 'percent' ? 100 : undefined}
            step="0.01"
            value={split.value}
            onChange={(e) => update(index, { value: e.target.value })}
          />
          <select
            aria-label={`Split ${index + 1} is a`}
            style={{ flex: '1 1 110px' }}
            value={split.kind}
            onChange={(e) => update(index, { kind: e.target.value as RuleSplit['kind'] })}
          >
            <option value="percent">% of the line</option>
            <option value="amount">Fixed amount</option>
          </select>
          <button type="button" onClick={() => onChange(splits.filter((_, i) => i !== index))}>
            Remove
          </button>
        </div>
      ))}
      {splits.length < MAX_SPLITS && (
        <button type="button" onClick={() => onChange([...splits, { account_id: '', kind: 'percent', value: '' }])}>
          {splits.length ? 'Add another split' : 'Split between accounts'}
        </button>
      )}
      {splits.length > 0 &&
        (percent > 100 ? (
          <p className="danger">The percentages add up to {percent}%. They can be at most 100%.</p>
        ) : (
          <p className="muted">
            On a line of {money(EXAMPLE)},{' '}
            {taken > EXAMPLE
              ? 'the splits come to more than the line, so it would be left for you to post by hand'
              : `the rest is ${money(EXAMPLE - taken)}`}
            .
          </p>
        ))}
    </fieldset>
  );
}
