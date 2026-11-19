import type { NextApiRequest, NextApiResponse } from 'next';
import { RouteError, limit, sendError, signedIn, subOf } from '@/lib/serverDb';

// POST /api/meetings/transcribe  { tenant, path, keep? }
// Turns a meeting recording into text with Deepgram, which charges per minute of audio and has
// no monthly fee. The browser uploads the file to the private meeting-audio bucket first (one folder
// per company, guarded by storage policies); this route makes a short-lived link to it as the signed-in
// user, so it can only reach files that person may read, sends that link to Deepgram, and then
// deletes the recording. Only the text is kept, and only once the person saves the meeting notes.

export const config = { maxDuration: 300 };

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  if (req.method !== 'POST') return res.status(405).json({ error: 'Use POST' });
  try {
    const { token, tenant, db } = signedIn(req);
    const path = String(req.body?.path || '');
    if (!path.startsWith(`${tenant}/`) || path.includes('..') || path.length > 300) throw new RouteError('Upload the recording again');
    limit(`transcribe:${subOf(token) || token.slice(-16)}`, 4);
    const key = process.env.DEEPGRAM_API_KEY;
    if (!key) throw new RouteError('Transcribing recordings isn’t switched on yet. Paste the transcript instead, or ask your admin to add a Deepgram key.', 503);

    const { data: signed, error } = await db.storage.from('meeting-audio').createSignedUrl(path, 900);
    if (error || !signed?.signedUrl) throw new RouteError('That recording couldn’t be found. Upload it again.', 404);

    const response = await fetch('https://api.deepgram.com/v1/listen?model=nova-3&smart_format=true&diarize=true&punctuate=true&paragraphs=true&detect_language=true', {
      method: 'POST',
      headers: { Authorization: `Token ${key}`, 'Content-Type': 'application/json' },
      body: JSON.stringify({ url: signed.signedUrl })
    });
    const json: any = await response.json().catch(() => null);
    // The recording is not kept, whatever happened, unless the person chose to keep it on the meeting
    if (req.body?.keep !== true) await db.storage.from('meeting-audio').remove([path]).catch(() => null);
    if (!response.ok) {
      if (response.status === 401 || response.status === 403) throw new RouteError('The speech-to-text key on this server needs replacing', 503);
      if (response.status === 402) throw new RouteError('The speech-to-text account is out of credit', 503);
      throw new RouteError('The recording couldn’t be transcribed. Try a different file.', 502);
    }
    const alt = json?.results?.channels?.[0]?.alternatives?.[0];
    const text: string = alt?.paragraphs?.transcript || alt?.transcript || '';
    if (!text.trim()) throw new RouteError('No speech was found in that recording', 422);
    const minutes = Math.round(Number(json?.metadata?.duration || 0) / 6) / 10;
    res.status(200).json({ transcript: text.trim().slice(0, 200000), minutes });
  } catch (err) {
    sendError(res, err);
  }
}
