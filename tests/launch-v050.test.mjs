import { test, before, after } from 'node:test';
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { fixture } from './support/database.mjs';
import { catId, demoAdmin, demoAdopter, rescuerIds } from '../lib/seed.ts';

let w, app;
const owner = rescuerIds[0];
const run = (actor, payload) => w.as(actor, () => w.action(payload));
const sign = (id) => ({
  action: 'agreement',
  id,
  name: 'Example adopter',
  locale: 'ar',
  consent: true,
  version: 2,
});
async function reserve(db, cid, rescuer) {
  const a = await db.as(demoAdopter, () =>
    db.action({
      action: 'apply',
      cat_id: cid,
      answers: ['Our home is safe for cats.', 'We have made a quiet room.'],
    }),
  );
  await db.as(rescuer, () =>
    db.action({ action: 'change_application', id: a.id, status: 'approved' }),
  );
  return a;
}

before(async () => {
  w = await fixture();
  app = await reserve(w, catId(0), owner);
});
after(async () => w?.db.close());

test('real chat action masks both Arabic digit forms while keeping dates readable', async () => {
  const message = 'اتصل على ٠٥٠١٢٣٤٥٦٧ أو ۰۵۰۱۲۳۴۵۶۷. موعدنا ٠٥-١١-٢٠٢٦';
  await run(demoAdopter, { action: 'message', id: app.id, text: message });
  const stored = (await w.sql('select text from messages where application_id=$1', [app.id]))
    .rows[0].text;
  assert.equal(stored, 'اتصل على [•••] أو [•••]. موعدنا 05-11-2026');
});

test('contact and reservation terms in live copy stay in a masked review proposal', async () => {
  const cid = catId(5);
  const cat = (await w.sql('select cat_projection($1,true) d', [cid])).rows[0].d;
  const previousStory = cat.story_en;
  cat.story_en = 'AED 300 to reserve. Phone ٠٥٠١٢٣٤٥٦٧';
  const patch = await run(owner, { action: 'save_listing', cat, review: true });
  assert.equal(patch.queued, true);
  assert.equal(patch.email_queued, true);
  const page = (await w.sql("select qitta_catalogue('{}') d")).rows[0].d;
  assert.equal(page.cats.find((c) => c.id === cid).story_en, previousStory);
  const queue = await w.as(
    demoAdmin,
    async () => (await w.sql("select qitta_admin_queue('listingQueue') d")).rows[0].d,
  );
  const pending = queue.cats.find((c) => c.id === cid).pending_update;
  assert.equal(pending.data.story_en, 'AED 300 to reserve. Phone [•••]');
  const flagged = (await w.sql('select reason from reports where target_id=$1', [cid])).rows;
  assert(flagged.some((r) => r.reason === 'Listing copy needs review'));
  const restored = await run(owner, {
    action: 'save_listing',
    cat: { ...cat, story_en: previousStory },
    review: true,
  });
  assert.equal(restored.queued, false);
  assert.equal(
    (await w.sql('select 1 from listing_updates where cat_id=$1', [cid])).rows.length,
    0,
  );
});

test('new agreements require the owning rescuer before handover and PDF access', async () => {
  await run(demoAdopter, sign(app.id));
  const asAdopter = (fn) => w.as(demoAdopter, fn);
  await asAdopter(() =>
    assert.rejects(
      w.sql('select agreement_downloadable($1)', [app.id]),
      /agreementAwaitingRescuer/,
    ),
  );
  await assert.rejects(run(owner, { action: 'handover', id: app.id }), /healthGate/);
  const confirm = { action: 'confirm_agreement', id: app.id, name: 'محمد المنقذ', consent: true };
  await assert.rejects(run(demoAdmin, confirm), /securityError/);
  await assert.rejects(run(demoAdopter, confirm), /securityError/);
  await assert.rejects(run(rescuerIds[1], confirm), /securityError/);
  const result = await run(owner, confirm);
  assert.equal(result.patch.apps[0].agreement.rescuer_typed_name, confirm.name);
  assert(result.patch.apps[0].agreement.rescuer_confirmed_at);
  await asAdopter(async () =>
    assert.equal((await w.sql('select agreement_downloadable($1) ok', [app.id])).rows[0].ok, true),
  );
  const outbox = (
    await w.sql("select recipient_id from email_outbox where entity_id=$1 and kind='agreement'", [
      app.id,
    ])
  ).rows;
  assert.deepEqual(new Set(outbox.map((row) => row.recipient_id)), new Set([demoAdopter, owner]));
  await assert.rejects(run(owner, confirm), /agreementNotReady/);
  await run(owner, { action: 'handover', id: app.id });
});

test('workspace excludes unrelated catalogue rows and admin flag queues paginate', async () => {
  const own = await w.as(
    demoAdopter,
    async () => (await w.sql('select qitta_workspace() d')).rows[0].d,
  );
  assert.deepEqual(
    own.cats.map((cat) => cat.id),
    [catId(0)],
  );
  assert.equal(own.apps.length, 1);
  assert.equal(own.apps[0].messages.length, 0);
  assert(!('reports' in own));
  await w.sql(
    `insert into reports(reporter_id,target_id,target_type,reason)
    select $1,$2,'cat','Fixture report ' || n from generate_series(1,25) n`,
    [demoAdopter, catId(5)],
  );
  await w.as(demoAdopter, () =>
    assert.rejects(w.sql("select qitta_admin_queue('flags')"), /securityError/),
  );
  await w.as(demoAdmin, async () => {
    const first = (await w.sql("select qitta_admin_queue('flags') d")).rows[0].d;
    assert.equal(first.reports.length, 20);
    const next = (
      await w.sql("select qitta_admin_queue('flags',$1,$2) d", [
        first.next.before_at,
        first.next.before_id,
      ])
    ).rows[0].d;
    assert(next.reports.length >= 5);
    assert.equal(next.next, null);
    assert.equal(
      new Set([...first.reports, ...next.reports].map((report) => report.id)).size,
      20 + next.reports.length,
    );
  });
});

test('account deletion code is service-only, session-bound, single-use and retry-safe', async () => {
  const session = '54000000-0000-4000-8000-000000000001';
  const otherSession = '54000000-0000-4000-8000-000000000002';
  const digest = 'a'.repeat(64);
  const tryCode = async (key, code) =>
    (await w.sql('select authorize_account_deletion($1,$2,$3) ok', [w.other, key, code])).rows[0]
      .ok;
  await w.as(w.other, () =>
    assert.rejects(
      w.sql('select authorize_account_deletion($1,$2,$3)', [w.other, session, digest]),
      /permission denied/,
    ),
  );
  assert.equal(await tryCode(session, null), false);
  await w.sql('select issue_deletion_challenge($1,$2,$3)', [w.other, session, digest]);
  assert.equal(await tryCode(otherSession, digest), false);
  assert.equal(await tryCode(session, 'b'.repeat(64)), false);
  assert.equal(await tryCode(session, digest), true);
  assert.equal(
    (await w.sql('select 1 from account_deletion_challenges where actor_id=$1', [w.other])).rows
      .length,
    0,
  );
  assert.equal(
    (
      await w.sql('select 1 from account_deletions where actor_id=$1 and completed_at is null', [
        w.other,
      ])
    ).rows.length,
    1,
  );
  assert.equal(await tryCode(session, null), true);
});

test('rescuer phone lookups are capped per signed-in user', async () => {
  await w.sql("update rescuers set whatsapp_public=true,whatsapp='+971501234567' where id=$1", [
    owner,
  ]);
  await w.as(demoAdopter, async () => {
    for (let i = 0; i < 20; i++) await w.sql('select qitta_rescuer_contact($1)', [owner]);
    await assert.rejects(w.sql('select qitta_rescuer_contact($1)', [owner]), /rateLimit/);
  });
});

test('the upgrade keeps a pre-existing agreement accessible', async () => {
  const old = await fixture({ historical: true });
  try {
    const a = await reserve(old, catId(0), owner);
    await old.as(demoAdopter, () => old.action(sign(a.id)));
    const path = a.id + '/original.pdf';
    await old.sql('update agreements set document_path=$2 where application_id=$1', [a.id, path]);
    await old.db.exec(
      await readFile(
        new URL('../supabase/upgrade/202611080002_upgrade_from_v042.sql', import.meta.url),
        'utf8',
      ),
    );
    const row = (
      await old.sql(
        'select document_path,requires_rescuer_confirmation from agreements where application_id=$1',
        [a.id],
      )
    ).rows[0];
    assert.deepEqual(row, { document_path: path, requires_rescuer_confirmation: false });
    await old.as(demoAdopter, async () =>
      assert.equal(
        (await old.sql('select agreement_downloadable($1) ok', [a.id])).rows[0].ok,
        true,
      ),
    );
  } finally {
    await old.db.close();
  }
});
