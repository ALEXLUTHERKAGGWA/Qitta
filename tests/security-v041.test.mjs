import { test, before, after } from 'node:test';
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { fixture } from './support/database.mjs';
import { validateAction } from '../lib/validation.ts';
import { demoAdopter, demoAdmin, catId, rescuerIds, seedRescuers } from '../lib/seed.ts';
let w, openApp, completedApp;
before(async () => {
  w = await fixture();
  openApp = await w.as(demoAdopter, () =>
    w.action({
      action: 'apply',
      cat_id: catId(0),
      answers: ['A safe lifelong home awaits.', 'I have prepared a quiet settling room.'],
    }),
  );
  completedApp = (
    await w.sql(
      "insert into applications(cat_id,adopter_id,status,profile,answers) values($1,$2,'completed','{}','[]') returning id",
      [catId(8), demoAdopter],
    )
  ).rows[0].id;
});
after(async () => w?.db.close());
async function role(name, fn) {
  await w.db.exec('set role ' + name);
  try {
    return await fn();
  } finally {
    await w.db.exec('reset role');
  }
}
const action = (actor, p) => w.as(actor, () => w.action(validateAction(p)));
test('harness models Supabase default grants before app migrations', async () => {
  await w.sql('create table public.grant_probe(id integer)');
  try {
    const r = (
      await w.sql(
        "select has_table_privilege('anon','public.grant_probe','INSERT') writable,has_table_privilege('authenticated','public.grant_probe','UPDATE') editable",
      )
    ).rows[0];
    assert.equal(r.writable, true);
    assert.equal(r.editable, true);
  } finally {
    await w.sql('drop table public.grant_probe');
  }
});
test('every public application table has RLS enabled', async () => {
  const rows = (
    await w.sql(
      "select c.relname from pg_class c join pg_namespace n on n.oid=c.relnamespace where n.nspname='public' and c.relkind in ('r','p') and not c.relrowsecurity",
    )
  ).rows;
  assert.deepEqual(rows, []);
});
test('anonymous and signed-in users cannot insert contract versions or change the active version', async () => {
  for (const name of ['anon', 'authenticated'])
    await role(name, async () => {
      await assert.rejects(
        w.sql(
          'insert into agreement_versions(version,en,ar) values(999,\'["Forged"]\',\'["مزور"]\')',
        ),
        /permission denied/,
      );
      await assert.rejects(
        w.sql('update agreement_configuration set current_version=999'),
        /permission denied/,
      );
      assert.equal((await w.sql('select qitta_agreement_terms() d')).rows[0].d.version, 2);
    });
  const privileges = (
    await w.sql(
      "select has_table_privilege('anon','agreement_versions','INSERT') a,has_table_privilege('authenticated','agreement_versions','UPDATE') b",
    )
  ).rows[0];
  assert.equal(privileges.a, false);
  assert.equal(privileges.b, false);
});
test('a higher version inserted by the trusted operator is inactive until explicitly selected', async () => {
  await w.sql(
    'insert into agreement_versions(version,en,ar) values(999,\'["Future reviewed draft"]\',\'["مسودة"]\')',
  );
  assert.equal((await w.sql('select qitta_agreement_terms() d')).rows[0].d.version, 2);
  await w.sql('update agreement_configuration set current_version=999');
  assert.equal((await w.sql('select qitta_agreement_terms() d')).rows[0].d.version, 999);
  await w.sql('update agreement_configuration set current_version=2');
});
test('live and reserved renewals cannot borrow another cat passport or certificate', async () => {
  const c = (await w.sql('select cat_projection($1,true) c', [catId(5)])).rows[0].c;
  const foreign = (await w.sql('select data from health_records where cat_id=$1', [catId(0)]))
    .rows[0].data;
  for (const state of ['available', 'reserved']) {
    await w.sql('update cats set status=$2::cat_status where id=$1', [c.id, state]);
    for (const field of ['passport_path', 'certificate_path']) {
      const bad = structuredClone(c);
      bad.health[field] = foreign[field];
      await w.as(rescuerIds[0], () =>
        assert.rejects(w.action({ action: 'save_listing', cat: bad, review: true }), /documents/),
      );
    }
    assert.equal(
      (await w.sql('select * from listing_updates where cat_id=$1', [c.id])).rows.length,
      0,
    );
  }
  await w.sql("update cats set status='available' where id=$1", [c.id]);
});
test('admin publication independently rejects cross-cat documents in an injected proposal', async () => {
  const c = (await w.sql('select cat_projection($1,true) c', [catId(5)])).rows[0].c;
  const original = structuredClone(c.health);
  c.health.certificate_path = (
    await w.sql('select data from health_records where cat_id=$1', [catId(0)])
  ).rows[0].data.certificate_path;
  const exists = (
    await w.sql("select 1 from storage.objects where bucket_id='vet-documents' and name=$1", [
      c.health.certificate_path,
    ])
  ).rows;
  assert.equal(exists.length, 1);
  await w.sql('insert into listing_updates(cat_id,data,health) values($1,$2,$3)', [
    c.id,
    JSON.stringify(c),
    JSON.stringify(c.health),
  ]);
  await w.as(demoAdmin, () =>
    assert.rejects(w.action({ action: 'publish', id: c.id, reviewed: true }), /documents/),
  );
  assert.equal(
    (await w.sql('select data from health_records where cat_id=$1', [c.id])).rows[0].data
      .certificate_path,
    original.certificate_path,
  );
  await w.sql('delete from listing_updates where cat_id=$1', [c.id]);
});
test('message schema min/max/trim boundaries match the real SQL action', async () => {
  for (const text of ['x', 'x'.repeat(2000), '🙂'.repeat(2000), '  hello  ']) {
    await action(demoAdopter, { action: 'message', id: openApp.id, text });
    const value = (
      await w.sql(
        'select text from messages where application_id=$1 order by message_no desc limit 1',
        [openApp.id],
      )
    ).rows[0].text;
    assert.equal(value, text.trim());
  }
  for (const text of ['', '   ', '\n\t', 'x'.repeat(2001)]) {
    assert.throws(() => validateAction({ action: 'message', id: openApp.id, text }));
    await w.as(demoAdopter, () =>
      assert.rejects(w.action({ action: 'message', id: openApp.id, text }), /validationError/),
    );
  }
});
test('check-in schema min/max boundaries match the real SQL action', async () => {
  for (const body of ['x'.repeat(10), 'x'.repeat(5000), '🙂'.repeat(5000)])
    await action(demoAdopter, { action: 'checkin', id: completedApp, body, public: false });
  for (const body of ['x'.repeat(9), ' '.repeat(10), 'x'.repeat(5001)]) {
    assert.throws(() =>
      validateAction({ action: 'checkin', id: completedApp, body, public: false }),
    );
    await w.as(demoAdopter, () =>
      assert.rejects(
        w.action({ action: 'checkin', id: completedApp, body, public: false }),
        /validationError/,
      ),
    );
  }
});
test('all supported report targets and reason boundaries match the table', async () => {
  for (const target_type of ['cat', 'rescuer', 'application', 'user'])
    for (const reason of ['abc', 'x'.repeat(5000)])
      await action(demoAdopter, { action: 'report', target_type, target_id: openApp.id, reason });
  for (const p of [
    { target_type: 'message', reason: 'Valid report' },
    { target_type: 'cat', reason: 'ab' },
    { target_type: 'cat', reason: '   ' },
    { target_type: 'cat', reason: 'x'.repeat(5001) },
  ]) {
    assert.throws(() => validateAction({ action: 'report', target_id: openApp.id, ...p }));
    await w.as(demoAdopter, () =>
      assert.rejects(
        w.action({ action: 'report', target_id: openApp.id, ...p }),
        /validationError/,
      ),
    );
  }
});
test('queue only visits open, unread, newly messaged and unthrottled receipts', async () => {
  const eligible = (
    await w.sql(
      "insert into applications(cat_id,adopter_id,status,profile,answers) values($1,$2,'pending','{}','[]') returning id",
      [catId(2), w.other],
    )
  ).rows[0].id;
  await w.sql('insert into messages(application_id,sender_id,text) values($1,$2,$3)', [
    eligible,
    rescuerIds[0],
    'A new message',
  ]);
  await w.sql("delete from email_outbox where kind='unread_chat' and entity_id=$1", [eligible]);
  await w.sql(
    "update application_reads set notified_no=0,last_read_no=0,last_delivered_at=now()-interval '31 minutes' where application_id=$1",
    [eligible],
  );
  // Closed threads and completed threads without unread messages skip enqueue.
  for (let i = 0; i < 150; i++) {
    const aid = (
      await w.sql(
        "insert into applications(cat_id,adopter_id,status,profile,answers) values($1,$2,'withdrawn','{}','[]') returning id",
        [catId(8), demoAdopter],
      )
    ).rows[0].id;
    await w.sql('insert into application_reads(application_id,user_id) values($1,$2)', [
      aid,
      demoAdopter,
    ]);
  }
  await w.sql(
    'insert into application_reads(application_id,user_id) values($1,$2) on conflict do nothing',
    [completedApp, demoAdopter],
  );
  await w.sql('create temporary table queue_visits(aid uuid,recipient uuid)');
  await w.sql(
    'create or replace function public.enqueue_unread_email(aid uuid,recipient uuid) returns void language plpgsql security definer set search_path=public as $$begin insert into pg_temp.queue_visits values(aid,recipient);end$$;',
  );
  try {
    await w.sql('select queue_due_chats()');
    const rows = (await w.sql('select * from pg_temp.queue_visits')).rows;
    assert.equal(rows.length, 1);
    assert.equal(rows[0].aid, eligible);
    assert.equal(rows[0].recipient, w.other);
  } finally {
    const src = await readFile(
      new URL('../supabase/revisions/v042/messaging.sql', import.meta.url),
      'utf8',
    );
    await w.db.exec(
      src.match(/CREATE OR REPLACE FUNCTION public.enqueue_unread_email[\s\S]*?\$\$;/)[0],
    );
  }
});
test('voided agreements block new download URLs and original storage reads', async () => {
  await w.as(rescuerIds[0], () =>
    w.action({ action: 'change_application', id: openApp.id, status: 'approved' }),
  );
  await action(demoAdopter, {
    action: 'agreement',
    id: openApp.id,
    name: 'Test Adopter',
    consent: true,
    locale: 'en',
    version: 2,
  });
  await action(rescuerIds[0], {
    action: 'confirm_agreement',
    id: openApp.id,
    name: 'Sample rescuer',
    consent: true,
  });
  const path = openApp.id + '/original.pdf';
  await w.sql('update agreements set document_path=$2 where application_id=$1', [openApp.id, path]);
  await w.sql("insert into storage.objects(bucket_id,name) values('agreements',$1)", [path]);
  await w.as(demoAdopter, async () => {
    assert.equal(
      (await w.sql('select agreement_downloadable($1) ok', [openApp.id])).rows[0].ok,
      true,
    );
    assert.equal(
      (await w.sql("select name from storage.objects where bucket_id='agreements'")).rows.length,
      1,
    );
  });
  await w.sql('update agreements set voided_at=now() where application_id=$1', [openApp.id]);
  await w.as(demoAdopter, async () => {
    await assert.rejects(
      w.sql('select agreement_downloadable($1)', [openApp.id]),
      /agreementInactive/,
    );
    assert.equal(
      (await w.sql("select name from storage.objects where bucket_id='agreements'")).rows.length,
      0,
    );
  });
});
test('approved identity edits retain service but queue a review flag and admin mail', async () => {
  const before = Number(
    (await w.sql("select count(*) n from email_outbox where kind='admin_report'")).rows[0].n,
  );
  const rescuer = {
    ...seedRescuers[0],
    name: 'New identity',
    clinic: 'Changed clinic',
    whatsapp: '+971501234567',
    whatsapp_public: true,
  };
  await action(rescuer.id, { action: 'save_rescuer', rescuer });
  assert.equal(
    (await w.sql('select status from rescuers where id=$1', [rescuer.id])).rows[0].status,
    'approved',
  );
  assert.equal(
    (
      await w.sql(
        "select * from reports where target_id=$1 and reason='Identity changed after approval'",
        [rescuer.id],
      )
    ).rows.length,
    1,
  );
  assert.equal(
    Number(
      (await w.sql("select count(*) n from email_outbox where kind='admin_report'")).rows[0].n,
    ),
    before + 1,
  );
});
test('a user who never applied cannot be granted the rescuer role', async () => {
  await w.as(demoAdmin, () =>
    assert.rejects(
      w.action({ action: 'approve_rescuer', id: w.other, approve: true }),
      /rescuerApplicationMissing/,
    ),
  );
  assert.equal(
    (await w.sql('select role from profiles where id=$1', [w.other])).rows[0].role,
    'adopter',
  );
});
test('media quotas are enforced per rescuer and cannot be called from browser roles', async () => {
  for (const name of ['anon', 'authenticated'])
    await role(name, () =>
      assert.rejects(w.sql('select consume_media_rate($1)', [rescuerIds[0]]), /permission denied/),
    );
  for (let i = 0; i < 32; i++) await w.sql('select consume_media_rate($1)', [rescuerIds[2]]);
  await assert.rejects(w.sql('select consume_media_rate($1)', [rescuerIds[2]]), /rateLimit/);
  await w.sql("delete from rate_buckets where user_id=$1 and kind='media_hour'", [rescuerIds[2]]);
  await w.sql("update rate_buckets set count=64 where user_id=$1 and kind='media_day'", [
    rescuerIds[2],
  ]);
  await assert.rejects(w.sql('select consume_media_rate($1)', [rescuerIds[2]]), /rateLimit/);
  await w.sql('select consume_media_rate($1)', [rescuerIds[0]]);
});
test('expired Coming-soon cards disappear immediately and maintenance pauses the pair', async () => {
  const settings = (await w.sql('select data from settings')).rows[0].data;
  await w.as(demoAdmin, () =>
    w.action({ action: 'set_settings', settings: { ...settings, coming_soon: true } }),
  );
  await w.sql(
    "update cats set status='coming_soon',data=jsonb_set(data,'{ready_from}',to_jsonb((current_date-1)::text)) where id=$1",
    [catId(6)],
  );
  await w.sql(
    "update cats set status='coming_soon',data=jsonb_set(data,'{ready_from}',to_jsonb((current_date+1)::text)) where id=$1",
    [catId(7)],
  );
  const before = (await w.sql('select browse_cats() d')).rows[0].d;
  assert(!before.cats.some((c) => [catId(6), catId(7)].includes(c.id)));
  await w.sql('select maintenance_health(null,50)');
  assert(
    (await w.sql('select status from cats where id=any($1)', [[catId(6), catId(7)]])).rows.every(
      (c) => c.status === 'paused',
    ),
  );
  assert(
    (
      await w.sql("select payload from email_outbox where entity_id=$1 and kind='health_update'", [
        catId(6),
      ])
    ).rows.some((e) => e.payload.failing_items.includes('comingSoonExpired')),
  );
});
test('maintenance bounds health batches and continues past a corrupt record', async () => {
  const small = (await w.sql('select maintenance_health(null,2) d')).rows[0].d;
  assert.equal(small.processed, 2);
  assert.equal(small.complete, false);
  await w.sql('alter table health_records disable trigger health_cache_record');
  await w.sql(
    "update health_records set data=jsonb_set(data,'{checked_at}','\"not-a-date\"') where cat_id=$1",
    [catId(2)],
  );
  await w.sql('alter table health_records enable trigger health_cache_record');
  await w.sql(
    "update health_records set data=jsonb_set(data,'{booster_due}',to_jsonb((current_date-1)::text)) where cat_id=$1",
    [catId(4)],
  );
  await w.sql('select maintenance_health(null,50)');
  assert.equal(
    (await w.sql('select status from cats where id=$1', [catId(2)])).rows[0].status,
    'paused',
  );
  assert.equal(
    (await w.sql('select status from cats where id=$1', [catId(4)])).rows[0].status,
    'paused',
  );
  assert.equal(
    (
      await w.sql("select * from maintenance_failures where step='health' and entity_key=$1", [
        catId(2),
      ])
    ).rows.length,
    1,
  );
  const mail = (
    await w.sql(
      "select recipient_id,payload from email_outbox where kind='health_update' and entity_id=$1",
      [catId(2)],
    )
  ).rows;
  assert.equal(mail.length, 1);
  assert.equal(mail[0].recipient_id, seedRescuers[0].id);
  assert.deepEqual(mail[0].payload.failing_items, ['recordsNeedCorrection']);
  const flagged = (
    await w.sql(
      `select e.recipient_id from reports r join email_outbox e on e.entity_id=r.id
      where r.target_id=$1 and r.reason='Health record check failed' and e.kind='admin_report'`,
      [catId(2)],
    )
  ).rows;
  assert.deepEqual(flagged, [{ recipient_id: demoAdmin }]);
});
test('crashed check-in upload intents enter cleanup while referenced photos remain protected', async () => {
  const prefix = demoAdopter + '/' + completedApp + '/';
  for (const file of ['abandoned.jpg', 'saved.jpg'])
    await w.sql(
      "insert into checkin_uploads(path,owner_id,application_id,created_at) values($1,$2,$3,now()-interval '2 days')",
      [prefix + file, demoAdopter, completedApp],
    );
  await w.sql(
    "insert into checkins(application_id,body,photo) values($1,'A happy photo update',$2)",
    [completedApp, prefix + 'saved.jpg'],
  );
  await w.sql('select maintenance_media(null,50)');
  const jobs = (
    await w.sql("select path from storage_cleanup_jobs where bucket='checkins'")
  ).rows.map((x) => x.path);
  assert(jobs.includes(prefix + 'abandoned.jpg'));
  assert(!jobs.includes(prefix + 'saved.jpg'));
});
test('nightly durable cursors start once, complete, and do not rescan completed phases', async () => {
  await w.sql('select start_maintenance()');
  let result;
  do {
    result = (await w.sql("select maintenance_next('health') d")).rows[0].d;
  } while (!result.complete);
  assert.equal((await w.sql("select maintenance_next('health') d")).rows[0].d.skipped, true);
  await w.sql('select start_maintenance()');
  assert.equal((await w.sql("select maintenance_next('health') d")).rows[0].d.skipped, true);
});
