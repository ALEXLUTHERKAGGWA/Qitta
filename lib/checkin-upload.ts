import { safeError } from './notifications.ts';
const assert = (r: any) => {
  if (r.error) throw Error(r.error.message || String(r.error));
};
/** A durable intent precedes the upload. On an ambiguous RPC failure, a saved
 * reference protects the photo. Unknown network outcomes get a 24-hour grace
 * period so an in-flight database commit cannot lose its image. */
export async function discardUnattachedCheckin(admin: any, path: string, immediate = false) {
  try {
    const used = await admin.from('checkins').select('id').eq('photo', path).limit(1);
    assert(used);
    if (used.data?.length) {
      assert(await admin.from('checkin_uploads').delete().eq('path', path));
      return;
    }
    assert(
      await admin
        .from('storage_cleanup_jobs')
        .upsert(
          {
            bucket: 'checkins',
            path,
            next_attempt_at: new Date(
              Date.now() + (immediate ? 0 : 24 * 60 * 60 * 1000),
            ).toISOString(),
          },
          { onConflict: 'bucket,path', ignoreDuplicates: true },
        ),
    );
    if (!immediate) return;
    const removed = await admin.storage.from('checkins').remove([path]);
    assert(removed);
    assert(await admin.from('checkin_uploads').delete().eq('path', path));
    assert(
      await admin.from('storage_cleanup_jobs').delete().eq('bucket', 'checkins').eq('path', path),
    );
  } catch (error) {
    console.error('qitta_checkin_cleanup_pending', { path, error: safeError(error) });
  }
}
export async function withCheckinUpload<T>(
  admin: any,
  input: { path: string; actorId: string; applicationId: string; bytes: Uint8Array; mime: string },
  save: () => Promise<T>,
): Promise<T> {
  assert(
    await admin
      .from('checkin_uploads')
      .insert({ path: input.path, owner_id: input.actorId, application_id: input.applicationId }),
  );
  try {
    assert(
      await admin.storage
        .from('checkins')
        .upload(input.path, input.bytes, { contentType: input.mime }),
    );
    const result = await save();
    // Failure to delete the journal must not turn a committed application into an error.
    const cleared = await admin.from('checkin_uploads').delete().eq('path', input.path);
    if (cleared.error)
      console.error('qitta_checkin_journal_pending', { error: safeError(cleared.error) });
    return result;
  } catch (error) {
    const code = (error as { code?: string })?.code;
    await discardUnattachedCheckin(admin, input.path, !!code && /^[0-9A-Z]{5}$/.test(code));
    throw error;
  }
}
