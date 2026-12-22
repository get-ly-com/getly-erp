// Server only: the one door to every network. Picks the adapter by network and refuses any it doesn't
// know, so one network's key can never be sent to another.
import * as apps from './socialNetworks';
import * as keys from './socialKeyNetworks';
import { publicFetch } from './socialFetch';
import { KEY_NETWORKS, isKeyNetwork } from './socialText';

export const ALL_NETWORKS: string[] = [...apps.NETWORK_IDS, ...KEY_NETWORKS];
export type AnyConn = Omit<apps.Conn, 'network' | 'platform'> & { network: string; platform: string };

const VIDEO_BYTES = apps.YT_MAX_BYTES + 1024;
const typed = publicFetch();
const video = publicFetch({ maxBytes: VIDEO_BYTES, redirects: 3 });

const route = <T>(c: AnyConn, key: (c: keys.KeyConn) => T, app: (c: apps.Conn) => T): T => {
  if (isKeyNetwork(c.network) && c.platform === c.network) return key(c as keys.KeyConn);
  if (apps.isNetwork(c.network)) return app(c as apps.Conn);
  throw new apps.NetError('ErpJoy doesn’t know that network yet.');
};

export const refreshIfNeeded = (c: AnyConn, f: apps.Fetch = fetch) => route(c, (k) => keys.refreshKey(k, f), (a) => apps.refreshIfNeeded(a, f));
// `key` is the same every time one post is tried, for networks that use it to avoid posting twice
export const publish = (c: AnyConn, d: apps.Draft, key: string | null, f: apps.Fetch = fetch, t: apps.Fetch = typed) =>
  route(c, (k) => keys.publishKey(k, d, key, f, t), (a) => apps.publish(a, d, f, video));
export const followUp = (c: AnyConn, post: { root_id: string; parent_id: string }, text: string, key: string | null, f: apps.Fetch = fetch, t: apps.Fetch = typed) =>
  route(c, (k) => keys.followUpKey(k, post, text, key, f, t), (a) => apps.followUp(a, post, text, f));
export const reply = (c: AnyConn, comment: { comment_id: string; parent_id: string | null }, text: string, f: apps.Fetch = fetch, t: apps.Fetch = typed) =>
  route(c, (k) => keys.replyKey(k, comment, text, f, t), (a) => apps.reply(a, comment, text, f));
export const fetchComments = (c: AnyConn, posts: { external_post_id: string; url?: string | null }[], since: string | null, f: apps.Fetch = fetch, t: apps.Fetch = typed) =>
  route(c, (k) => keys.commentsKey(k, posts, since, f, t), (a) => apps.fetchComments(a, posts, since, f));
export const fetchStats = (c: AnyConn, ids: string[], f: apps.Fetch = fetch, t: apps.Fetch = typed) =>
  route(c, (k) => keys.statsKey(k, ids, f, t), (a) => apps.fetchStats(a, ids, f));
export const connectKey = (network: string, fields: keys.KeyFields, f: apps.Fetch = fetch, t: apps.Fetch = typed) => {
  if (!isKeyNetwork(network)) throw new apps.NetError('Choose Bluesky, Mastodon, Telegram, Discord or Slack');
  return keys.connectKey(network, fields, f, t);
};
