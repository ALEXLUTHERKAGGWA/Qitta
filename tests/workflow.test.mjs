import { test, before, after } from 'node:test';
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { fixture } from './support/database.mjs';
import { demoAdopter, demoAdmin, catId, rescuerIds } from '../lib/seed.ts';
let w, app;
before(async () => {
  w = await fixture();
  app = await w.as(demoAdopter, () =>
    w.action({
      action: 'apply',
      cat_id: catId(0),
      answers: ['A loving lifelong home.', 'A calm settling room is ready.'],
    }),
  );
});
after(async () => w?.db.close());
test('server terms match canonical English and Arabic and signed snapshots exactly', async () => {
  const terms = JSON.parse(
    await readFile(new URL('../contracts/adoption-v2.json', import.meta.url)),
  );
  assert.deepEqual((await w.sql('select qitta_agreement_terms() d')).rows[0].d, terms);
  await w.as(rescuerIds[0], () =>
    w.action({ action: 'change_application', id: app.id, status: 'approved' }),
  );
  await w.as(demoAdopter, () =>
    assert.rejects(
      w.action({
        action: 'agreement',
        id: app.id,
        name: 'Алекс محمد',
        consent: true,
        locale: 'ar',
        version: 1,
      }),
      /agreementChanged/,
    ),
  );
  await w.as(demoAdopter, () =>
    w.action({
      action: 'agreement',
      id: app.id,
      name: 'Алекс محمد',
      consent: true,
      locale: 'ar',
      version: 2,
    }),
  );
  const stored = (
    await w.sql('select clauses,version from agreements where application_id=$1', [app.id])
  ).rows[0];
  assert.deepEqual(stored.clauses, terms.ar);
  assert.equal(stored.version, 2);
  await assert.rejects(w.sql("update agreement_versions set en='[]'"), /Immutable/);
});
test('language preference persists after signup for either account capability', async () => {
  await w.as(demoAdopter, () => w.action({ action: 'set_locale', locale: 'ar' }));
  assert.equal(
    (await w.sql('select locale from profiles where id=$1', [demoAdopter])).rows[0].locale,
    'ar',
  );
  await w.as(rescuerIds[0], () => w.action({ action: 'set_locale', locale: 'ar' }));
  assert.equal(
    (await w.sql('select locale from profiles where id=$1', [rescuerIds[0]])).rows[0].locale,
    'ar',
  );
});
test('unread counts and delayed email do not include nonparticipant admins', async () => {
  await w.as(demoAdopter, () =>
    w.action({ action: 'message', id: app.id, text: 'Hello, may we arrange a meeting?' }),
  );
  const tasks = (
    await w.sql("select * from email_outbox where kind='unread_chat' and entity_id=$1", [app.id])
  ).rows;
  assert.equal(tasks.length, 1);
  assert.equal(tasks[0].recipient_id, rescuerIds[0]);
  assert(new Date(tasks[0].next_attempt_at) > new Date());
  assert.equal(
    Number((await w.sql('select unread_count($1,$2) n', [app.id, rescuerIds[0]])).rows[0].n),
    1,
  );
  assert.equal(
    Number((await w.sql('select unread_count($1,$2) n', [app.id, demoAdmin])).rows[0].n),
    0,
  );
  await w.as(demoAdopter, () =>
    w.action({ action: 'message', id: app.id, text: 'We have a carrier ready too.' }),
  );
  assert.equal(
    Number(
      (
        await w.sql(
          "select count(*) n from email_outbox where kind='unread_chat' and entity_id=$1",
          [app.id],
        )
      ).rows[0].n,
    ),
    1,
  );
  const through = Number(
    (await w.sql('select max(message_no) n from messages where application_id=$1', [app.id]))
      .rows[0].n,
  );
  await w.as(rescuerIds[0], () =>
    w.action({ action: 'mark_read', id: app.id, through_no: through }),
  );
  assert.equal((await w.sql('select chat_email_pending($1) d', [tasks[0].id])).rows[0].d, false);
});
test('pending renewal keeps reserved record live, publishes after exact revision review', async () => {
  const c = (await w.sql('select cat_projection($1,true) c', [catId(0)])).rows[0].c;
  const old = c.health.verified_at;
  c.health.vet += ' Updated';
  await w.as(rescuerIds[0], () => w.action({ action: 'save_listing', cat: c, review: true }));
  assert.equal(
    (await w.sql('select status from cats where id=$1', [c.id])).rows[0].status,
    'reserved',
  );
  assert.equal(
    new Date(
      (await w.sql('select verified_at from health_records where cat_id=$1', [c.id])).rows[0]
        .verified_at,
    ).getTime(),
    new Date(old).getTime(),
  );
  await w.as(demoAdmin, () =>
    assert.rejects(
      w.action({ action: 'publish', id: c.id, reviewed: true, revisions: {} }),
      /updateConflict/,
    ),
  );
  await w.as(demoAdmin, () => w.action({ action: 'publish', id: c.id, reviewed: true }));
  assert.equal(
    (await w.sql('select data from health_records where cat_id=$1', [c.id])).rows[0].data.vet,
    c.health.vet,
  );
});
test('admin pause and publication affect the whole bonded pair', async () => {
  await w.as(demoAdmin, () => w.action({ action: 'pause_listing', id: catId(6) }));
  assert(
    (await w.sql('select status from cats where id=any($1)', [[catId(6), catId(7)]])).rows.every(
      (c) => c.status === 'paused',
    ),
  );
  await w.as(demoAdmin, () => w.action({ action: 'publish', id: catId(6), reviewed: true }));
  assert(
    (await w.sql('select status from cats where id=any($1)', [[catId(6), catId(7)]])).rows.every(
      (c) => c.status === 'available',
    ),
  );
});
test('missed health reminder day is caught in the next 14 day window, deduplicated', async () => {
  await w.sql(
    "update health_records set data=jsonb_set(data,'{booster_due}',to_jsonb((current_date+13)::text)) where cat_id=$1",
    [catId(4)],
  );
  await w.sql('select run_maintenance()');
  await w.sql('select run_maintenance()');
  assert.equal(
    Number(
      (
        await w.sql(
          "select count(*) n from email_outbox where kind='health_reminder' and entity_id=$1 and payload->>'due_at'=(current_date+13)::text",
          [catId(4)],
        )
      ).rows[0].n,
    ),
    1,
  );
});
test('browse reads cached health without re-running gates', async () => {
  const original = (
    await w.sql("select pg_get_functiondef('public.health_errors(uuid,boolean)'::regprocedure) ddl")
  ).rows[0].ddl;
  await w.sql(
    "create or replace function public.health_errors(cid uuid,publish_check boolean default true) returns text[] language plpgsql as $$begin raise exception 'uncached';end$$;",
  );
  try {
    assert((await w.sql('select browse_cats() d')).rows[0].d.cats.length > 0);
  } finally {
    await w.db.exec(original);
  }
});
test('nightly cleanup queues only unreferenced old assets and removes old email payloads', async () => {
  const path = rescuerIds[0] + '/orphan/photo.jpg';
  await w.sql(
    "insert into media_assets(path,owner_id,cat_id,content_type,public_url,created_at) values($1,$2,$3,'image/jpeg',$4,now()-interval '2 days')",
    [path, rescuerIds[0], catId(0), 'https://project.supabase.co/' + path],
  );
  await w.sql(
    "insert into email_outbox(recipient_id,kind,payload,created_at) values($1,'status','{\"note\":\"personal note\"}',now()-interval '7 months')",
    [demoAdopter],
  );
  await w.sql('select run_maintenance()');
  assert.equal(
    (await w.sql('select * from storage_cleanup_jobs where path=$1', [path])).rows.length,
    1,
  );
  assert.equal(
    (await w.sql("select * from email_outbox where payload->>'note'='personal note'")).rows.length,
    0,
  );
});
test('rescuers can adopt another rescuer cat and keep outgoing applications', async () => {
  const profile = (await w.sql('select data from adopter_profiles where id=$1', [demoAdopter]))
    .rows[0].data;
  await w.as(rescuerIds[1], () => w.action({ action: 'save_profile', profile }));
  const application = await w.as(rescuerIds[1], () =>
    w.action({
      action: 'apply',
      cat_id: catId(9),
      answers: ['A safe loving home awaits.', 'We have experience caring for rescue cats.'],
    }),
  );
  await w.as(rescuerIds[1], async () =>
    assert(
      (await w.sql('select qitta_workspace() d')).rows[0].d.apps.some(
        (a) => a.id === application.id,
      ),
    ),
  );
  await w.as(rescuerIds[1], () =>
    assert.rejects(
      w.action({
        action: 'apply',
        cat_id: catId(1),
        answers: ['A safe loving home awaits.', 'We have experience caring for rescue cats.'],
      }),
      /selfAdoption/,
    ),
  );
});

test('Happy Tails reads bounded keyset pages and browse downloads no tails', async () => {
  const a = (
    await w.sql(
      "insert into applications(cat_id,adopter_id,status,profile,answers) values($1,$2,'completed','{}','[]') returning id",
      [catId(8), w.other],
    )
  ).rows[0].id;
  for (let i = 0; i < 15; i++)
    await w.sql(
      "insert into checkins(application_id,body,public,publication_requested,moderation_status,created_at) values($1,$2,true,true,'approved',now()+$3*interval '1 second')",
      [a, 'A happy update ' + i, i],
    );
  const first = (await w.sql('select qitta_tails() d')).rows[0].d;
  assert.equal(first.happy_tails.length, 6);
  assert.equal(first.has_more, true);
  const last = first.happy_tails.at(-1);
  const second = (await w.sql('select qitta_tails(6,$1,$2) d', [last.created_at, last.id])).rows[0]
    .d;
  assert.equal(second.happy_tails.length, 6);
  assert(!second.happy_tails.some((a) => first.happy_tails.some((b) => b.id === a.id)));
  assert.equal((await w.sql('select browse_cats() d')).rows[0].d.happy_tails, undefined);
});

test('rescuer rejection frees application slots, voids agreement, pauses cats and removes role', async () => {
  await w.as(demoAdmin, () =>
    w.action({ action: 'approve_rescuer', id: rescuerIds[0], approve: false }),
  );
  assert.equal(
    (await w.sql('select role from profiles where id=$1', [rescuerIds[0]])).rows[0].role,
    'adopter',
  );
  assert.equal(
    (await w.sql('select status from applications where id=$1', [app.id])).rows[0].status,
    'cancelled',
  );
  assert(
    (await w.sql('select voided_at from agreements where application_id=$1', [app.id])).rows[0]
      .voided_at,
  );
  assert(
    (await w.sql('select status from cats where rescuer_id=$1', [rescuerIds[0]])).rows.every(
      (c) => c.status === 'paused',
    ),
  );
  assert(
    (
      await w.sql(
        "select * from email_outbox where recipient_id=$1 and entity_id=$2 and kind='status'",
        [demoAdopter, app.id],
      )
    ).rows.length,
  );
});
test('malformed coming soon values fail at database boundary', async () => {
  await assert.rejects(
    w.sql("update settings set data=jsonb_set(data,'{coming_soon}','\"maybe\"')"),
    /boolean_coming_soon/,
  );
});
test('account deletion has idempotent service-tracked retries', async () => {
  await w.sql('select prepare_account_deletion($1)', [w.other]);
  await w.sql('select prepare_account_deletion($1)', [w.other]);
  const job = (await w.sql('select * from account_deletions where actor_id=$1', [w.other])).rows[0];
  assert(job);
  assert.equal(job.completed_at, null);
});
