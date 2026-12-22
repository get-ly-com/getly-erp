import { useAccount } from '@/components/AppShell';
import { useTeam } from '@/components/CrmForms';

// Who gets the credit for an invoice (migration 8900). A new invoice credits the person saving it unless they choose someone else.
export default function SalespersonSelect({ value, isNew, disabled, bare, label, onChange }: {
  value?: string | null; isNew?: boolean; disabled?: boolean; bare?: boolean; label?: string; // bare: just the box, for a table cell
  onChange: (value: string) => void;
}) {
  const members = useTeam();
  const myEmail = useAccount()?.me.user.email;
  const me = members.find(({ email }) => email === myEmail)?.user_id || '';
  const chosen = value || (isNew ? me : '');
  const select = (
      <select aria-label={bare ? label : undefined} value={chosen} disabled={disabled} onChange={(e) => onChange(e.target.value)}>
        {!isNew && <option value="">Nobody yet</option>}
        {isNew && !chosen && <option value="">You</option>}
        {chosen && !members.some(({ user_id }) => user_id === chosen) && <option value={chosen}>{members.length ? 'Former member' : 'Loading…'}</option>}
        {members.map(({ user_id, email }) => <option key={user_id} value={user_id}>{email}{user_id === me ? ' (you)' : ''}</option>)}
      </select>
  );
  return bare ? select : <label>Salesperson{select}</label>;
}
