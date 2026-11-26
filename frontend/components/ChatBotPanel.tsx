import { useState, useEffect } from 'react';
import { slackCloneAPI } from '@/lib/slack-clone-api';
import { toast } from './Toast';
import Icon from './Icon';
import s from '@/styles/chat-apps.module.css';

interface App {
  id: string;
  name: string;
  description: string;
  icon_url: string;
  verified: boolean;
  slash_commands: any[];
}

interface SlashCommand {
  id: string;
  command: string;
  description: string;
  parameters: any[];
}

export default function ChatBotPanel() {
  const [apps, setApps] = useState<App[]>([]);
  const [commands, setCommands] = useState<SlashCommand[]>([]);
  const [installedApps, setInstalledApps] = useState<Set<string>>(new Set());
  const [loading, setLoading] = useState(false);
  const [showApps, setShowApps] = useState(false);
  const [selectedApp, setSelectedApp] = useState<App | null>(null);

  useEffect(() => {
    const load = async () => {
      try {
        setLoading(true);
        const appData = await slackCloneAPI.listApps();
        const cmdData = await slackCloneAPI.listSlashCommands();

        setApps(appData);
        setCommands(cmdData);
        setInstalledApps(new Set(appData.map((a: any) => a.id)));
      } catch (err: any) {
        toast.error('Failed to load apps', { detail: err.message });
      } finally {
        setLoading(false);
      }
    };

    load();
  }, []);

  const handleInstallApp = async (appId: string) => {
    try {
      await slackCloneAPI.installApp(appId);
      setInstalledApps(prev => new Set([...prev, appId]));
      toast.success('App installed');
    } catch (err: any) {
      toast.error('Failed to install app', { detail: err.message });
    }
  };

  const handleUninstallApp = async (appId: string) => {
    try {
      await slackCloneAPI.uninstallApp(appId);
      setInstalledApps(prev => {
        const newSet = new Set(prev);
        newSet.delete(appId);
        return newSet;
      });
      toast.success('App uninstalled');
    } catch (err: any) {
      toast.error('Failed to uninstall app', { detail: err.message });
    }
  };

  return (
    <div className={s.botPanel}>
      <div className={s.header}>
        <h3>Apps & Integrations</h3>
        <button
          className={s.toggleBtn}
          onClick={() => setShowApps(!showApps)}
          title="Browse apps"
        >
          <Icon name="plus" />
        </button>
      </div>

      {showApps && (
        <div className={s.appBrowser}>
          {loading ? (
            <div className={s.loading}>Loading apps...</div>
          ) : (
            <div className={s.appGrid}>
              {apps.map(app => (
                <div key={app.id} className={s.appCard} onClick={() => setSelectedApp(app)}>
                  {app.icon_url && <img src={app.icon_url} alt={app.name} className={s.appIcon} />}
                  <div className={s.appInfo}>
                    <h4>{app.name}</h4>
                    <p>{app.description}</p>
                    {app.verified && <span className={s.verifiedBadge}>✓ Verified</span>}
                  </div>
                  <button
                    className={`${s.installBtn} ${installedApps.has(app.id) ? s.installed : ''}`}
                    onClick={(e) => {
                      e.stopPropagation();
                      if (installedApps.has(app.id)) {
                        handleUninstallApp(app.id);
                      } else {
                        handleInstallApp(app.id);
                      }
                    }}
                  >
                    {installedApps.has(app.id) ? 'Installed ✓' : 'Install'}
                  </button>
                </div>
              ))}
            </div>
          )}

          {selectedApp && (
            <div className={s.appDetail}>
              <button className={s.closeBtn} onClick={() => setSelectedApp(null)}>
                ← Back
              </button>
              <h4>{selectedApp.name}</h4>
              <p>{selectedApp.description}</p>

              <div className={s.commandsList}>
                <h5>Slash Commands</h5>
                {selectedApp.slash_commands && selectedApp.slash_commands.length > 0 ? (
                  selectedApp.slash_commands.map((cmd: any, idx: number) => (
                    <div key={idx} className={s.commandItem}>
                      <code>/{cmd.name}</code>
                      <p>{cmd.description}</p>
                    </div>
                  ))
                ) : (
                  <p className={s.noCommands}>No slash commands</p>
                )}
              </div>
            </div>
          )}
        </div>
      )}

      <div className={s.commandQuickAccess}>
        <h4>Quick Commands</h4>
        {commands.slice(0, 5).map(cmd => (
          <div key={cmd.id} className={s.quickCommand} title={cmd.description}>
            <code>/{cmd.command}</code>
          </div>
        ))}
      </div>

      <div className={s.commandHelp}>
        <h4>Command Tips</h4>
        <ul>
          <li>Type <code>/</code> to see all available commands</li>
          <li>Use <code>@mention</code> to notify people</li>
          <li>Use <code>#channel</code> to link to channels</li>
          <li>Search with <code>from:person has:attachments</code></li>
        </ul>
      </div>
    </div>
  );
}
