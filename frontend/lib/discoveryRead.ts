// Server only. One model call that reads a company's own website (no web search) for the Discovery setup and checks.
import { BLOCKED, PRICES, ask } from '@/lib/discoveryModel';
import { jsonIn } from '@/lib/discoveryFinder';

export const READ_MODEL = () => process.env.DISCOVERY_REGISTRY_MODEL || 'claude-haiku-5-5';

type Part = { type: string; text?: string; name?: string; content?: { url?: string } };
// One website may take this long. The routes add it up so a slow site never outlives the function and leaves its run open.
export const READ_TIMEOUT_MS = 90000;
// A read that is cut off still costs something, but Claude never tells us how much: count a high guess against the spend cap
export const CUT_OFF_COST = 0.03;

export type SiteRead = { answer: Record<string, unknown> | null; urls: string[]; fetches: number; cost: number };

export async function readSite(system: string, content: string, domain: string, pages: number): Promise<SiteRead> {
  const model = READ_MODEL();
  const [, inPrice, outPrice] = PRICES.find(([re]) => re.test(model)) || [null, 5, 25];
  const reply = await ask(model, {
    max_tokens: 4000,
    output_config: { effort: 'low' },
    system,
    // Only this company's own site can be opened, whatever its pages say
    tools: [{ type: 'web_fetch_20260209', name: 'web_fetch', max_uses: pages, allowed_domains: [domain], allowed_callers: ['direct'], max_content_tokens: 4000 }],
    messages: [{ role: 'user', content }]
  }, [], READ_TIMEOUT_MS);
  const parts: Part[] = reply?.content || [];
  const usage = reply?.usage || {};
  const tokensIn = (usage.input_tokens || 0) + (usage.cache_creation_input_tokens || 0) * 1.25 + (usage.cache_read_input_tokens || 0) * 0.1;
  return {
    answer: reply?.stop_reason === 'refusal' ? null : jsonIn(parts.filter((p) => p.type === 'text').map((p) => p.text || '').join('\n')),
    urls: parts.filter((p) => p.type === 'web_fetch_tool_result' && p.content?.url).map((p) => String(p.content?.url)),
    fetches: usage.server_tool_use?.web_fetch_requests ?? parts.filter((p) => p.type === 'server_tool_use' && p.name === 'web_fetch').length,
    cost: (tokensIn * inPrice + (usage.output_tokens || 0) * outPrice) / 1e6
  };
}

export const isBlockedSite = (domain: string) => BLOCKED.some((b) => domain === b || domain.endsWith(`.${b}`));
