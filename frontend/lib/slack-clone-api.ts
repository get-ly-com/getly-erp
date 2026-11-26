/**
 * Slack-like Team Chat API client
 * Handles threads, pins, presence, typing indicators, and advanced search
 */

import { api } from './api';

export interface Message {
  id: bigint;
  channel_id: string;
  user_id: string;
  author: string;
  kind: string;
  body: string;
  mentions: string[];
  attachments: any[];
  reactions: Record<string, any>;
  created_at: string;
  edited_at?: string;
  deleted_at?: string;
}

export interface Thread {
  id: number;
  message_id: bigint;
  channel_id: string;
  reply_count: number;
  last_reply_at: string;
  created_at: string;
}

export interface Channel {
  id: string;
  name: string;
  kind: 'public' | 'private' | 'dm';
  description: string;
  member_count: number;
  unread_count: number;
  last_message_at: string;
  created_at: string;
}

export interface PinnedMessage {
  id: string;
  message_id: bigint;
  body: string;
  author: string;
  pinned_by: string;
  pinned_at: string;
  note?: string;
}

export interface UserPresence {
  user_id: string;
  status: 'active' | 'idle' | 'away' | 'do_not_disturb';
  status_message?: string;
  last_seen_at: string;
}

export interface SearchFilters {
  query?: string;
  channel_id?: string;
  from_user?: string;
  since?: Date;
  until?: Date;
  has_attachments?: boolean;
}

export const slackCloneAPI = {
  // Channels
  async getChannels(): Promise<Channel[]> {
    return api.get('/api/chat/channels');
  },

  async getChannel(id: string): Promise<Channel> {
    return api.get(`/api/chat/channels/${id}`);
  },

  async createChannel(name: string, description?: string, is_private = false): Promise<Channel> {
    return api.post('/api/chat/channels', { name, description, is_private });
  },

  async updateChannel(id: string, data: Partial<Channel>): Promise<Channel> {
    return api.put(`/api/chat/channels/${id}`, data);
  },

  async archiveChannel(id: string): Promise<void> {
    return api.delete(`/api/chat/channels/${id}`);
  },

  // Messages
  async getMessages(channel_id: string, limit = 50, offset = 0): Promise<Message[]> {
    return api.get(`/api/chat/channels/${channel_id}/messages?limit=${limit}&offset=${offset}`);
  },

  async sendMessage(channel_id: string, body: string, attachments: any[] = []): Promise<Message> {
    return api.post(`/api/chat/channels/${channel_id}/messages`, { body, attachments });
  },

  async editMessage(message_id: bigint, body: string): Promise<Message> {
    return api.put(`/api/chat/messages/${message_id}`, { body });
  },

  async deleteMessage(message_id: bigint): Promise<void> {
    return api.delete(`/api/chat/messages/${message_id}`);
  },

  async addReaction(message_id: bigint, emoji: string): Promise<void> {
    return api.post(`/api/chat/messages/${message_id}/reactions`, { emoji });
  },

  async removeReaction(message_id: bigint, emoji: string): Promise<void> {
    return api.delete(`/api/chat/messages/${message_id}/reactions/${emoji}`);
  },

  // Threads
  async startThread(message_id: bigint): Promise<Thread> {
    return api.post('/api/chat/threads', { message_id });
  },

  async getThreadReplies(thread_id: number): Promise<Message[]> {
    return api.get(`/api/chat/threads/${thread_id}/replies`);
  },

  async addThreadReply(thread_id: number, body: string, attachments: any[] = []): Promise<Message> {
    return api.post(`/api/chat/threads/${thread_id}/replies`, { body, attachments });
  },

  async getThreads(channel_id: string): Promise<Thread[]> {
    return api.get(`/api/chat/channels/${channel_id}/threads`);
  },

  // Pinned Messages
  async pinMessage(message_id: bigint, note?: string): Promise<PinnedMessage> {
    return api.post(`/api/chat/messages/${message_id}/pin`, { note });
  },

  async unpinMessage(message_id: bigint): Promise<void> {
    return api.delete(`/api/chat/messages/${message_id}/pin`);
  },

  async getPinnedMessages(channel_id: string): Promise<PinnedMessage[]> {
    return api.get(`/api/chat/channels/${channel_id}/pinned`);
  },

  // Starred Messages
  async starMessage(message_id: bigint): Promise<void> {
    return api.post(`/api/chat/messages/${message_id}/star`, {});
  },

  async unstarMessage(message_id: bigint): Promise<void> {
    return api.delete(`/api/chat/messages/${message_id}/star`);
  },

  async getStarredMessages(): Promise<Message[]> {
    return api.get('/api/chat/starred');
  },

  // Bookmarks
  async bookmarkMessage(message_id: bigint, folder = 'default', note?: string): Promise<void> {
    return api.post(`/api/chat/messages/${message_id}/bookmark`, { folder, note });
  },

  async getBookmarks(folder = 'default'): Promise<Message[]> {
    return api.get(`/api/chat/bookmarks?folder=${folder}`);
  },

  // Search
  async searchMessages(filters: SearchFilters): Promise<Message[]> {
    const params = new URLSearchParams();
    if (filters.query) params.append('q', filters.query);
    if (filters.channel_id) params.append('channel', filters.channel_id);
    if (filters.from_user) params.append('from', filters.from_user);
    if (filters.since) params.append('since', filters.since.toISOString().split('T')[0]);
    if (filters.until) params.append('until', filters.until.toISOString().split('T')[0]);
    if (filters.has_attachments) params.append('has_attachments', 'true');

    return api.get(`/api/chat/search?${params.toString()}`);
  },

  // Presence
  async updatePresence(status: UserPresence['status'], message?: string): Promise<void> {
    return api.put('/api/chat/presence', { status, message });
  },

  async getPresence(channel_id: string): Promise<Record<string, UserPresence>> {
    return api.get(`/api/chat/channels/${channel_id}/presence`);
  },

  // Typing Indicators
  async sendTypingIndicator(channel_id: string, seconds = 3): Promise<void> {
    return api.post(`/api/chat/channels/${channel_id}/typing`, { seconds });
  },

  async getTypingUsers(channel_id: string): Promise<string[]> {
    return api.get(`/api/chat/channels/${channel_id}/typing`);
  },

  // Direct Messages
  async getDirectMessage(user_id: string): Promise<Channel> {
    return api.post('/api/chat/dms', { user_id });
  },

  async listDirectMessages(): Promise<Channel[]> {
    return api.get('/api/chat/dms');
  },

  // Notifications
  async updateNotificationSettings(
    channel_id: string,
    settings: {
      mute_all?: boolean;
      mute_mentions?: boolean;
      notify_on_all?: boolean;
      mute_keywords?: string[];
    }
  ): Promise<void> {
    return api.put(`/api/chat/channels/${channel_id}/notifications`, settings);
  },

  // Apps & Integrations
  async listApps(): Promise<any[]> {
    return api.get('/api/chat/apps');
  },

  async installApp(app_id: string): Promise<void> {
    return api.post(`/api/chat/apps/${app_id}/install`, {});
  },

  async uninstallApp(app_id: string): Promise<void> {
    return api.delete(`/api/chat/apps/${app_id}/install`);
  },

  async listSlashCommands(): Promise<any[]> {
    return api.get('/api/chat/slash-commands');
  },

  async executeSlashCommand(command: string, channel_id: string, args: string): Promise<any> {
    return api.post('/api/chat/slash-commands/execute', { command, channel_id, args });
  },

  // Webhooks
  async createWebhook(
    channel_id: string,
    url: string,
    event_types: string[] = ['message.created']
  ): Promise<any> {
    return api.post('/api/chat/webhooks', { channel_id, url, event_types });
  },

  async deleteWebhook(webhook_id: string): Promise<void> {
    return api.delete(`/api/chat/webhooks/${webhook_id}`);
  },

  // Analytics
  async getChatAnalytics(days = 7): Promise<any> {
    return api.get(`/api/chat/analytics?days=${days}`);
  },
};
