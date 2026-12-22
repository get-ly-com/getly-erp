// Shapes and words shared by the Backups screens and the backup worker. Safe in the browser.
export type StoreKind = 'erpjoy' | 'ftp' | 'sftp' | 'webdav' | 's3' | 'email';
export type StoreConfig = Record<string, string | number | boolean>;
export type RestoreMode = 'add' | 'rewind';

export type Destination = { id: string; kind: StoreKind; name: string; config: StoreConfig; secret: string | null; host_key: string | null };
export type StoredCopy = { path: string; destination: Destination };

export type TableDoc = { tbl: string; module: string; mode: string; rows: number; columns: string[]; left_out: string[] | null };
export type FileDoc = { bucket: string; path: string; size: number; type: string | null };

export const STORE_KINDS: { kind: StoreKind; label: string; hint: string }[] = [
  { kind: 'erpjoy', label: 'ErpJoy storage', hint: 'Ready to use. Keeps the last 5 backups, up to 50 MB each.' },
  { kind: 'ftp', label: 'FTP', hint: 'Any FTP server, with a secure connection where it has one.' },
  { kind: 'sftp', label: 'SFTP', hint: 'A server you reach over SSH.' },
  { kind: 'webdav', label: 'WebDAV', hint: 'Nextcloud, ownCloud, Synology and others.' },
  { kind: 's3', label: 'Amazon S3', hint: 'Amazon S3, or storage that works the same way, like Cloudflare R2, Wasabi or Backblaze B2.' },
  { kind: 'email', label: 'Email', hint: 'Sent as an attachment. For small companies: up to 7 MB.' },
];
export const kindLabel = (kind: string) => STORE_KINDS.find((k) => k.kind === kind)?.label || kind;

export const FREQUENCIES: { value: string; label: string }[] = [
  { value: 'off', label: 'Only when I ask' }, { value: '2h', label: 'Every 2 hours' }, { value: '4h', label: 'Every 4 hours' }, { value: '8h', label: 'Every 8 hours' },
  { value: '12h', label: 'Every 12 hours' }, { value: 'daily', label: 'Every day' }, { value: 'weekly', label: 'Every week' },
  { value: 'fortnightly', label: 'Every two weeks' }, { value: 'monthly', label: 'Every month' },
];

const MB = 1024 * 1024;
export const LIMITS = { data: 300 * MB, files: 250 * MB, email: 7 * MB, erpjoy: 50 * MB, upload: 50 * MB, archive: 480 * MB };

export const sizeText = (bytes: number | null | undefined) => {
  const n = Number(bytes || 0);
  if (n < 1024) return `${n} B`;
  if (n < MB) return `${Math.round(n / 1024)} KB`;
  return `${(n / MB).toFixed(n < 10 * MB ? 1 : 0)} MB`;
};
