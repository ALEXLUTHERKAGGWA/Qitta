import { test } from 'node:test';
import assert from 'node:assert/strict';
import { withCheckinUpload } from '../lib/checkin-upload.ts';
import { runMaintenance } from '../lib/maintenance.ts';
function backend({ attached = false, removeFails = false, uploadFails = false } = {}) {
  const calls: string[] = [];
  const admin = {
    from(table: string) {
      let operation = '';
      const q: any = {
        insert() {
          operation = 'insert';
          return q;
        },
        upsert() {
          operation = 'upsert';
          return q;
        },
        delete() {
          operation = 'delete';
          return q;
        },
        select() {
          operation = 'select';
          return q;
        },
        eq() {
          return q;
        },
        limit() {
          return q;
        },
        then(resolve: any) {
          calls.push(table + ':' + operation);
          return Promise.resolve({
            error: null,
            data: table === 'checkins' && attached ? [{ id: 'saved' }] : [],
          }).then(resolve);
        },
      };
      return q;
    },
    storage: {
      from() {
        return {
          async upload() {
            calls.push('upload');
            return { error: uploadFails ? { message: 'storage unavailable' } : null };
          },
          async remove() {
            calls.push('remove');
            return { error: removeFails ? { message: 'storage unavailable' } : null };
          },
        };
      },
    },
  };
  return { admin, calls };
}
const input = {
  path: 'owner/app/photo.jpg',
  actorId: 'owner',
  applicationId: 'app',
  bytes: new Uint8Array([1, 2]),
  mime: 'image/jpeg',
};
test('failed check-in actions delete the unattached upload after recording intent', async () => {
  const { admin, calls } = backend();
  await assert.rejects(
    withCheckinUpload(admin, input, async () => {
      calls.push('save');
      throw Object.assign(Error('rateLimit'), { code: 'P0001' });
    }),
    /rateLimit/,
  );
  assert.deepEqual(calls.slice(0, 3), ['checkin_uploads:insert', 'upload', 'save']);
  assert(calls.includes('storage_cleanup_jobs:upsert'));
  assert(calls.includes('remove'));
});
test('an ambiguous committed action never deletes a referenced photo', async () => {
  const { admin, calls } = backend({ attached: true });
  await assert.rejects(
    withCheckinUpload(admin, input, async () => {
      throw Error('network timeout');
    }),
    /network timeout/,
  );
  assert(!calls.includes('remove'));
  assert(!calls.includes('storage_cleanup_jobs:upsert'));
});
test('failed Storage removal retains durable cleanup work', async () => {
  const { admin, calls } = backend({ removeFails: true });
  await assert.rejects(
    withCheckinUpload(admin, input, async () => {
      throw Object.assign(Error('action failed'), { code: 'P0001' });
    }),
    /action failed/,
  );
  assert(calls.includes('storage_cleanup_jobs:upsert'));
  assert(!calls.includes('checkin_uploads:delete'));
});
test('successful check-ins clear their upload intent without deleting the image', async () => {
  const { admin, calls } = backend();
  assert.equal(await withCheckinUpload(admin, input, async () => 42), 42);
  assert(calls.includes('checkin_uploads:delete'));
  assert(!calls.includes('remove'));
});
test('nightly coordination uses separate bounded calls and resumes partial steps', async () => {
  const calls: string[] = [];
  let health = 0;
  const admin = {
    async rpc(name: string, p?: { step_name: string }) {
      calls.push(p?.step_name || name);
      return {
        error: null,
        data:
          name === 'start_maintenance'
            ? null
            : { complete: p?.step_name === 'health' ? ++health >= 2 : true },
      };
    },
  };
  const result = await runMaintenance(admin, true);
  assert.deepEqual(calls, [
    'start_maintenance',
    'health',
    'health',
    'media',
    'reminders',
    'retention',
  ]);
  assert(result.health.complete);
});

test('unknown in-flight action outcomes defer physical cleanup', async () => {
  const { admin, calls } = backend();
  await assert.rejects(
    withCheckinUpload(admin, input, async () => {
      throw Error('network timeout');
    }),
    /network timeout/,
  );
  assert(calls.includes('storage_cleanup_jobs:upsert'));
  assert(!calls.includes('remove'));
  assert(!calls.includes('checkin_uploads:delete'));
});
