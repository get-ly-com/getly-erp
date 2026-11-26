import { FormEvent, useEffect, useRef, useState } from 'react';
import Link from 'next/link';
import AppShell from '@/components/AppShell';
import Icon from '@/components/Icon';
import { toast } from '@/components/Toast';
import { api } from '@/lib/api';
import useSubmit from '@/lib/useSubmit';
import ErrorNotice from '@/components/ErrorNotice';
import s from '@/styles/discuss.module.css';

type Message = {
  id: bigint;
  channel_id: string;
  user_id: string;
  author: string;
  kind: string;
  body: string;
  mentions: string[];
  attachments: any[];
  reactions: any;
  created_at: string;
  edited_at?: string;
  deleted_at?: string;
};

type Channel = {
  id: string;
  name: string;
  kind: 'public' | 'private' | 'dm';
  description: string;
  member_count: number;
  unread_count: number;
  last_message_at: string;
  created_at: string;
};

type Thread = {
  id: number;
  message_id: bigint;
  reply_count: number;
  last_reply_at: string;
  created_at: string;
};

export default function TeamChat() {
  return <AppShell><TeamChatApp /></AppShell>;
}

function TeamChatApp() {
  const [channels, setChannels] = useState<Channel[]>([]);
  const [messages, setMessages] = useState<Message[]>([]);
  const [currentChannel, setCurrentChannel] = useState<string | null>(null);
  const [currentThread, setCurrentThread] = useState<Thread | null>(null);
  const [threadReplies, setThreadReplies] = useState<Message[]>([]);
  const [searchQuery, setSearchQuery] = useState('');
  const [userPresence, setUserPresence] = useState<Record<string, any>>({});
  const [typingUsers, setTypingUsers] = useState<string[]>([]);
  const [pinnedMessages, setPinnedMessages] = useState<Message[]>([]);
  const [showPinned, setShowPinned] = useState(false);
  const [showSearch, setShowSearch] = useState(false);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState('');
  const { busy: messageBusy, run: submitMessage } = useSubmit();
  const { busy: typingBusy, run: submitTyping } = useSubmit();
  const messageInputRef = useRef<HTMLTextAreaElement>(null);
  const messagesEndRef = useRef<HTMLDivElement>(null);
  const typingTimeoutRef = useRef<NodeJS.Timeout>();

  // Load channels on mount
  useEffect(() => {
    const load = async () => {
      try {
        setLoading(true);
        const data = await api.get('/api/chat/channels');
        setChannels(data);
        setError('');
        // Select first channel by default
        if (data.length > 0) {
          setCurrentChannel(data[0].id);
        }
      } catch (err: any) {
        setError(err.message);
      } finally {
        setLoading(false);
      }
    };
    load();
  }, []);

  // Load messages for current channel
  useEffect(() => {
    if (!currentChannel) return;

    const loadMessages = async () => {
      try {
        const data = await api.get(`/api/chat/channels/${currentChannel}/messages`);
        setMessages(data);
        setCurrentThread(null);
        setThreadReplies([]);
      } catch (err: any) {
        toast.error('Could not load messages', { detail: err.message });
      }
    };

    loadMessages();
    const interval = setInterval(loadMessages, 3000); // Poll every 3 seconds
    return () => clearInterval(interval);
  }, [currentChannel]);

  // Load pinned messages
  useEffect(() => {
    if (!currentChannel) return;

    const loadPinned = async () => {
      try {
        const data = await api.get(`/api/chat/channels/${currentChannel}/pinned`);
        setPinnedMessages(data);
      } catch (err: any) {
        // Silently fail for pinned messages
      }
    };

    loadPinned();
  }, [currentChannel]);

  // Update presence
  useEffect(() => {
    const updatePresence = async () => {
      try {
        await api.put('/api/chat/presence', {
          status: 'active',
          message: 'Working on Get-ly',
        });
      } catch (err) {
        // Silently fail
      }
    };

    updatePresence();
    const interval = setInterval(updatePresence, 30000); // Update every 30 seconds
    return () => clearInterval(interval);
  }, []);

  // Auto-scroll to latest message
  useEffect(() => {
    messagesEndRef.current?.scrollIntoView({ behavior: 'smooth' });
  }, [messages, threadReplies]);

  const sendMessage = async (e: FormEvent) => {
    e.preventDefault();
    const body = messageInputRef.current?.value.trim();
    if (!body || !currentChannel) return;

    submitMessage(async () => {
      try {
        if (currentThread) {
          // Send as thread reply
          await api.post(`/api/chat/threads/${currentThread.id}/replies`, { body });
          messageInputRef.current!.value = '';
          // Reload thread replies
          const data = await api.get(`/api/chat/threads/${currentThread.id}/replies`);
          setThreadReplies(data);
        } else {
          // Send as channel message
          await api.post(`/api/chat/channels/${currentChannel}/messages`, { body });
          messageInputRef.current!.value = '';
          // Reload messages
          const data = await api.get(`/api/chat/channels/${currentChannel}/messages`);
          setMessages(data);
        }
        toast.success('Message sent');
      } catch (err: any) {
        toast.error('Could not send message', { detail: err.message });
      }
    });
  };

  const handleTyping = () => {
    if (!currentChannel) return;

    // Clear existing timeout
    if (typingTimeoutRef.current) {
      clearTimeout(typingTimeoutRef.current);
    }

    // Send typing indicator
    submitTyping(async () => {
      try {
        await api.post(`/api/chat/channels/${currentChannel}/typing`, {
          seconds: 3,
        });
      } catch (err) {
        // Silently fail
      }
    });

    // Hide typing indicator after 3 seconds of inactivity
    typingTimeoutRef.current = setTimeout(() => {
      // Clear typing indicator
    }, 3000);
  };

  const startThread = async (messageId: bigint) => {
    try {
      const data = await api.post(`/api/chat/threads`, { message_id: messageId });
      setCurrentThread(data);
      const replies = await api.get(`/api/chat/threads/${data.id}/replies`);
      setThreadReplies(replies);
      toast.success('Thread started');
    } catch (err: any) {
      toast.error('Could not start thread', { detail: err.message });
    }
  };

  const pinMessage = async (messageId: bigint, note: string = '') => {
    try {
      await api.post(`/api/chat/messages/${messageId}/pin`, { note });
      toast.success('Message pinned');
      // Reload pinned messages
      if (currentChannel) {
        const data = await api.get(`/api/chat/channels/${currentChannel}/pinned`);
        setPinnedMessages(data);
      }
    } catch (err: any) {
      toast.error('Could not pin message', { detail: err.message });
    }
  };

  const searchMessages = async (e: FormEvent) => {
    e.preventDefault();
    if (!searchQuery) return;

    try {
      const data = await api.get(`/api/chat/search?q=${encodeURIComponent(searchQuery)}`);
      setMessages(data);
      toast.success(`Found ${data.length} messages`);
    } catch (err: any) {
      toast.error('Search failed', { detail: err.message });
    }
  };

  if (loading) {
    return (
      <div className="stack">
        <div className="page-head"><h1>Team Chat</h1></div>
        <div>Loading team chat...</div>
      </div>
    );
  }

  if (error) {
    return (
      <div className="stack">
        <div className="page-head"><h1>Team Chat</h1></div>
        <ErrorNotice title="Could not load Team Chat" message={error} onRetry={() => window.location.reload()} />
      </div>
    );
  }

  const selectedChannel = channels.find(c => c.id === currentChannel);

  return (
    <div className={s.chatContainer}>
      {/* Sidebar */}
      <div className={s.sidebar}>
        <div className={s.sidebarHeader}>
          <h2>Messages</h2>
          <div className={s.sidebarActions}>
            <button title="Start direct message" className={s.iconBtn}>
              <Icon name="plus" />
            </button>
            <button title="Search" className={s.iconBtn} onClick={() => setShowSearch(!showSearch)}>
              <Icon name="search" />
            </button>
          </div>
        </div>

        {showSearch && (
          <form onSubmit={searchMessages} className={s.searchBox}>
            <input
              type="text"
              placeholder="Search messages..."
              value={searchQuery}
              onChange={(e) => setSearchQuery(e.target.value)}
            />
          </form>
        )}

        <div className={s.channelsList}>
          <div className={s.channelGroup}>
            <div className={s.groupLabel}>Channels</div>
            {channels.filter(c => c.kind === 'public').map(channel => (
              <div
                key={channel.id}
                className={`${s.channelItem} ${currentChannel === channel.id ? s.active : ''}`}
                onClick={() => setCurrentChannel(channel.id)}
              >
                <span className={s.channelName}>#{channel.name}</span>
                {channel.unread_count > 0 && <span className={s.badge}>{channel.unread_count}</span>}
              </div>
            ))}
          </div>

          <div className={s.channelGroup}>
            <div className={s.groupLabel}>Direct Messages</div>
            {channels.filter(c => c.kind === 'dm').map(channel => (
              <div
                key={channel.id}
                className={`${s.channelItem} ${currentChannel === channel.id ? s.active : ''}`}
                onClick={() => setCurrentChannel(channel.id)}
              >
                <span className={s.channelName}>{channel.name}</span>
                {channel.unread_count > 0 && <span className={s.badge}>{channel.unread_count}</span>}
              </div>
            ))}
          </div>
        </div>
      </div>

      {/* Main Chat Area */}
      <div className={s.chatArea}>
        {/* Header */}
        {selectedChannel && (
          <div className={s.chatHeader}>
            <div className={s.channelInfo}>
              <h1>{selectedChannel.kind === 'dm' ? selectedChannel.name : `#${selectedChannel.name}`}</h1>
              {selectedChannel.description && <p className={s.description}>{selectedChannel.description}</p>}
            </div>
            <div className={s.headerActions}>
              <button
                title="Pinned messages"
                className={s.iconBtn}
                onClick={() => setShowPinned(!showPinned)}
              >
                <Icon name="pin" />
                {pinnedMessages.length > 0 && <span className={s.badge}>{pinnedMessages.length}</span>}
              </button>
              <button title="Add people" className={s.iconBtn}>
                <Icon name="user-plus" />
              </button>
              <button title="Channel settings" className={s.iconBtn}>
                <Icon name="settings" />
              </button>
            </div>
          </div>
        )}

        {/* Pinned Messages Panel */}
        {showPinned && pinnedMessages.length > 0 && (
          <div className={s.pinnedPanel}>
            <h3>Pinned Messages ({pinnedMessages.length})</h3>
            {pinnedMessages.slice(0, 5).map(msg => (
              <div key={msg.id} className={s.pinnedMessage}>
                <div className={s.pinnedAuthor}>{msg.author}</div>
                <div className={s.pinnedBody}>{msg.body}</div>
              </div>
            ))}
          </div>
        )}

        {/* Messages */}
        <div className={s.messagesContainer}>
          {currentThread ? (
            // Thread view
            <>
              <div className={s.threadHeader}>
                <button className={s.backBtn} onClick={() => { setCurrentThread(null); setThreadReplies([]); }}>
                  ← Back to channel
                </button>
                <h3>Thread ({currentThread.reply_count} replies)</h3>
              </div>
              {messages.find(m => m.id === currentThread.message_id) && (
                <div className={s.threadOriginal}>
                  <div className={s.message}>
                    <div className={s.messageAuthor}>{messages.find(m => m.id === currentThread.message_id)!.author}</div>
                    <div className={s.messageBody}>{messages.find(m => m.id === currentThread.message_id)!.body}</div>
                  </div>
                </div>
              )}
              {threadReplies.map(reply => (
                <div key={reply.id} className={s.message}>
                  <div className={s.messageAuthor}>{reply.author}</div>
                  <div className={s.messageBody}>{reply.body}</div>
                  <div className={s.messageTime}>{new Date(reply.created_at).toLocaleTimeString()}</div>
                </div>
              ))}
            </>
          ) : (
            // Channel view
            messages.map(msg => (
              <div key={msg.id} className={s.messageGroup}>
                <div className={s.message}>
                  <div className={s.messageAuthor}>{msg.author}</div>
                  <div className={s.messageBody}>{msg.body}</div>
                  {msg.attachments && msg.attachments.length > 0 && (
                    <div className={s.attachments}>
                      {msg.attachments.map((att, i) => (
                        <a key={i} href={att.url} target="_blank" rel="noopener noreferrer" className={s.attachment}>
                          {att.name}
                        </a>
                      ))}
                    </div>
                  )}
                  <div className={s.messageActions}>
                    <button
                      className={s.actionBtn}
                      title="Start thread"
                      onClick={() => startThread(msg.id)}
                    >
                      <Icon name="message-square" />
                    </button>
                    <button
                      className={s.actionBtn}
                      title="Pin message"
                      onClick={() => pinMessage(msg.id)}
                    >
                      <Icon name="pin" />
                    </button>
                    <button className={s.actionBtn} title="React">
                      <Icon name="smile" />
                    </button>
                  </div>
                </div>
              </div>
            ))
          )}
          <div ref={messagesEndRef} />
        </div>

        {/* Input Area */}
        <form onSubmit={sendMessage} className={s.inputArea}>
          <textarea
            ref={messageInputRef}
            placeholder={currentThread ? 'Reply in thread...' : 'Message #' + selectedChannel?.name}
            className={s.messageInput}
            onKeyDown={(e) => {
              if (e.key === 'Enter' && e.ctrlKey) {
                sendMessage(e as unknown as FormEvent);
              }
              handleTyping();
            }}
            disabled={messageBusy}
          />
          <button type="submit" disabled={messageBusy} className={s.sendBtn}>
            <Icon name={messageBusy ? 'loader' : 'send'} />
          </button>
        </form>
      </div>
    </div>
  );
}
