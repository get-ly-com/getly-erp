// What a post will say on each network once its link is added. Used by the form, the preview and the
// server, so what people see is what goes out. Pure, no imports.

export const PLATFORM_LIMITS: Record<string, { name: string; limit: number }> = {
  x: { name: 'X', limit: 280 },
  linkedin: { name: 'LinkedIn', limit: 3000 },
  facebook: { name: 'Facebook', limit: 63206 },
  instagram: { name: 'Instagram', limit: 2200 },
  tiktok: { name: 'TikTok', limit: 2200 },
  youtube: { name: 'YouTube', limit: 5000 },
  pinterest: { name: 'Pinterest', limit: 500 },
  bluesky: { name: 'Bluesky', limit: 300 },
  mastodon: { name: 'Mastodon', limit: 500 },
  telegram: { name: 'Telegram', limit: 4096 },
  discord: { name: 'Discord', limit: 2000 },
  slack: { name: 'Slack', limit: 3000 }
};

export const KEY_NETWORKS = ['bluesky', 'mastodon', 'telegram', 'discord', 'slack'] as const;
export type KeyNetwork = (typeof KEY_NETWORKS)[number];
export const isKeyNetwork = (value: unknown): value is KeyNetwork => KEY_NETWORKS.includes(value as KeyNetwork);

// Where a follow-up can go under our own post
export const takesFollowups = (platform: string) => platform !== 'tiktok' && platform !== 'pinterest';

export type Content = { body: string; link?: string | null; image?: boolean };

// Networks that show the link as its own card or field, so it isn't added to the words
const linkIsSeparate = (platform: string, image?: boolean) =>
  platform === 'linkedin' || platform === 'pinterest' || platform === 'youtube' || ((platform === 'facebook' || platform === 'bluesky') && !image);

export function finalText(platform: string, { body, link, image }: Content): string {
  const text = body || '';
  // Instagram captions can't hold a working link, so it is left out
  if (!link || platform === 'instagram' || text.includes(link) || linkIsSeparate(platform, image)) return text;
  return `${text}\n\n${link}`.trim();
}

const LINK = /https?:\/\/[^\s]+/g;
export function countFor(platform: string, text: string): number {
  // X and Mastodon count every link as 23 characters
  const counted = platform === 'x' || platform === 'mastodon' ? text.replace(LINK, 'x'.repeat(23)) : text;
  return Array.from(counted).length;
}

export function textProblem(platform: string, content: Content): string | null {
  const info = PLATFORM_LIMITS[platform];
  if (!info) return null;
  const used = countFor(platform, finalText(platform, content));
  if (used <= info.limit) return null;
  return `${info.name} allows ${info.limit.toLocaleString('en')} characters and this is ${used.toLocaleString('en')}${content.link ? ' with the link' : ''}.`;
}

// What won't make it to the network, in words for the person writing
export function contentNote(platform: string, content: Content): string | null {
  const name = PLATFORM_LIMITS[platform]?.name;
  if (content.image && (platform === 'x' || platform === 'linkedin')) return `Pictures aren’t sent to ${name} automatically yet. The words and link go out without it.`;
  if (!content.image && (platform === 'instagram' || platform === 'pinterest')) return `${name} needs a picture.`;
  if (content.link && platform === 'instagram') return 'Instagram doesn’t show links in captions, so the link is left out.';
  return null;
}
