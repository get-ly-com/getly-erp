// Words, set-up steps and the key test for the AI connections screen. Browser only.

type Guide = { name: string; steps: string[]; config?: (address: string) => string };
const json = (value: unknown) => JSON.stringify(value, null, 2);
const KEY_PLACE = 'Bearer YOUR_KEY';

export const GUIDES: Guide[] = [
  { name: 'Claude', steps: ['In Claude, open Settings, then Connectors.', 'Choose Add custom connector and paste the address above.', 'Press Connect, then sign in to ErpJoy and press Allow.'] },
  { name: 'ChatGPT', steps: ['In ChatGPT, open Settings and find Apps or Connectors. Custom ones may need developer mode, depending on your plan.', 'Create a new one, paste the address above and choose OAuth for signing in.', 'Connect it, then sign in to ErpJoy and press Allow.'] },
  { name: 'Claude Code', steps: ['Run this in your terminal, then type /mcp in Claude Code and sign in.'], config: (a) => `claude mcp add --transport http erpjoy ${a}` },
  { name: 'Cursor', steps: ['Add this to the file .cursor/mcp.json in your home folder.', 'Open Cursor settings, find erpjoy under MCP and sign in.'], config: (a) => json({ mcpServers: { erpjoy: { url: a } } }) },
  { name: 'VS Code', steps: ['Add this to the file .vscode/mcp.json in your project.', 'Press Start above it, then sign in to ErpJoy.'], config: (a) => json({ servers: { erpjoy: { type: 'http', url: a } } }) },
  { name: 'Another tool, with a key', steps: ['Make a personal key below.', 'Add this to your tool’s MCP settings, with your key in place of YOUR_KEY. Some tools use slightly different names.'], config: (a) => json({ mcpServers: { erpjoy: { type: 'http', url: a, headers: { Authorization: KEY_PLACE } } } }) }
];

// These say which record or person a change is about. The database turns them into names, shown above the rest.
const NAMED = ['lead_id', 'contact_id', 'company_id', 'deal_id', 'activity_id', 'task_id', 'project_id', 'ticket_id', 'customer_id', 'stage_id', 'owner_id', 'assigned_to', 'assignees'];

const words = (value: unknown): string => {
  if (Array.isArray(value)) return value.map(words).join('\n');
  if (value && typeof value === 'object') return Object.entries(value).sort(([a], [b]) => Number(b === 'description') - Number(a === 'description')).map(([key, item]) => `${label(key)}: ${words(item)}`).join(', ');
  return String(value);
};
const label = (key: string) => key.charAt(0).toUpperCase() + key.slice(1).replace(/_/g, ' ');

// Everything a change would save, so nothing is hidden from the person approving it
export const argLines = (args: Record<string, unknown>) =>
  Object.entries(args || {}).filter(([key]) => !NAMED.includes(key)).map(([key, value]) => ({ label: label(key), value: words(value) }));

// Uses the new key the way an AI tool would, so a problem shows here and not later
export async function testKey(address: string, key: string): Promise<string> {
  try {
    const res = await fetch(address, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json', Accept: 'application/json, text/event-stream', Authorization: `Bearer ${key}` },
      body: JSON.stringify({ jsonrpc: '2.0', id: 1, method: 'tools/list' })
    });
    const count = (await res.json())?.result?.tools?.length;
    if (res.ok && count) return `Tested just now: it works and can use ${count} tools.`;
  } catch { /* said below */ }
  return 'We could not test this key just now. It is saved, but check it in your AI tool.';
}
