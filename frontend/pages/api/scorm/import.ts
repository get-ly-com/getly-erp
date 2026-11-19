import type { NextApiRequest, NextApiResponse } from 'next';
import { RouteError, limit, sendError, signedIn, subOf } from '@/lib/serverDb';
import { SCORM_BUCKET, contentType, readManifest } from '@/lib/scorm';
import { ZipError, safePath, unzip } from '@/lib/unzip';

// POST /api/scorm/import  { tenant, path, title?, course_id? }
// The browser uploads the package zip to the private scorm bucket first (<company>/uploads/...).
// This route reads it as the signed-in person, finds the launch page in imsmanifest.xml, creates the
// course (owners and admins only, checked in the database), stores every file under
// <company>/<course>/<file> and deletes the zip. The files are then served from this site by
// /api/scorm/<company>/<course>/<file>, so the course can reach the SCORM API on the launch page.

export const config = { maxDuration: 300 };

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  if (req.method !== 'POST') return res.status(405).json({ error: 'Use POST' });
  try {
    const { token, tenant, db } = signedIn(req);
    const path = String(req.body?.path || '');
    if (!path.startsWith(`${tenant}/uploads/`) || path.includes('..') || path.length > 300) throw new RouteError('Upload the package again');
    limit(`scorm-import:${subOf(token) || token.slice(-16)}`, 3);

    const bucket = db.storage.from(SCORM_BUCKET);
    const { data: blob, error: downloadError } = await bucket.download(path);
    if (downloadError || !blob) throw new RouteError('That package couldn’t be found. Upload it again.', 404);
    const zip = Buffer.from(await blob.arrayBuffer());

    try {
      let entries;
      try { entries = unzip(zip); } catch (err: any) {
        throw new RouteError(err instanceof ZipError ? err.message : 'That zip file couldn’t be opened');
      }
      // The manifest normally sits at the top; some tools wrap everything in one folder
      const manifest = entries
        .filter((e) => /(^|\/)imsmanifest\.xml$/i.test(e.name))
        .sort((a, b) => a.name.split('/').length - b.name.split('/').length)[0];
      if (!manifest) throw new RouteError('This isn’t a SCORM package: there’s no imsmanifest.xml inside');
      const root = manifest.name.slice(0, manifest.name.length - 'imsmanifest.xml'.length);
      let info;
      try { info = readManifest(manifest.data.toString('utf8')); } catch (err: any) { throw new RouteError(err.message); }
      if (/^2004/.test(info.version) || /CAM 1\.3|2004/i.test(info.version)) {
        throw new RouteError('This is a SCORM 2004 package. Export the course as SCORM 1.2 and upload that.');
      }
      const launch = safePath(info.launch.split('?')[0]);
      if (!launch) throw new RouteError('The package’s launch page isn’t valid');
      const query = info.launch.includes('?') ? info.launch.slice(info.launch.indexOf('?')) : '';

      const files = entries
        .filter((e) => e.name.startsWith(root))
        .map((e) => ({ path: safePath(e.name.slice(root.length)), data: e.data }))
        .filter((f) => f.path && !/^__MACOSX\//.test(f.path));
      if (!files.some((f) => f.path === launch)) throw new RouteError(`The launch page (${launch}) isn’t in the package`);
      const bytes = files.reduce((sum, f) => sum + f.data.length, 0);

      const { data: course, error: registerError } = await db.schema('learning').rpc('scorm_register', {
        p_tenant: tenant,
        p_data: {
          course_id: req.body?.course_id || null,
          title: String(req.body?.title || '').trim() || info.title || 'SCORM course',
          summary: req.body?.summary || null,
          launch_path: launch + query, version: info.version, files: files.length, bytes
        }
      });
      if (registerError) throw new RouteError(registerError.message, registerError.code === '42501' ? 403 : 400);
      const courseId = (course as any).course_id as string;

      // A few uploads at a time
      let next = 0;
      const failed: string[] = [];
      const worker = async () => {
        while (next < files.length) {
          const file = files[next++];
          const { error } = await bucket.upload(`${tenant}/${courseId}/${file.path}`, file.data, { contentType: contentType(file.path), upsert: true });
          if (error) failed.push(file.path);
        }
      };
      await Promise.all(Array.from({ length: 8 }, worker));
      if (failed.length) throw new RouteError(`${failed.length} of the package’s files couldn’t be stored (for example ${failed[0]}). Upload it again to replace them.`, 502);

      res.status(200).json({ course_id: courseId, title: (course as any).title, files: files.length, launch });
    } finally {
      await bucket.remove([path]).catch(() => null);
    }
  } catch (err) {
    sendError(res, err);
  }
}
