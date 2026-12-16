import { after, before, test } from 'node:test';
import assert from 'node:assert/strict';
import { fixture } from './support/database.mjs';
import { catId, demoAdmin, demoAdopter, rescuerIds, seedCats } from '../lib/seed.ts';
import { defaultSettings } from '../lib/domain.ts';
import { validateAction } from '../lib/validation.ts';

let w;
let adoption;
const rescuer = seedCats[0].rescuer_id;
const action = (actor, payload) => w.as(actor, () => w.action(validateAction(payload)));
const nextReminders = async () =>
  (await w.sql("select maintenance_next('reminders') result")).rows[0].result;

before(async () => {
  w = await fixture();
  const app = await action(demoAdopter, {
    action: 'apply',
    cat_id: catId(0),
    answers: ['I have a safe indoor home.', 'I can provide long-term care.'],
  });
  adoption = app.id;
  await action(rescuer, { action: 'change_application', id: adoption, status: 'approved' });
  await action(demoAdopter, {
    action: 'agreement',
    id: adoption,
    name: 'Sample adopter',
    consent: true,
    version: 2,
    locale: 'en',
  });
  await action(rescuer, {
    action: 'confirm_agreement',
    id: adoption,
    name: 'Sample rescuer',
    consent: true,
  });
  await action(rescuer, { action: 'handover', id: adoption });
});
after(async () => w?.db.close());

test('health reminders reach all 60 cats, finish the phase and deduplicate across cycles', async () => {
  // Give each cloned listing its own registered media and vet documents.
  await w.sql(
    `
    create temporary table due_cats as
    select ('41000000-0000-4000-8000-' || lpad(i::text,12,'0'))::uuid id,
      c.rescuer_id, c.data-'bonded_id' listing, h.data health, h.verified_at,
      c.rescuer_id::text || '/41000000-0000-4000-8000-' || lpad(i::text,12,'0') folder
    from generate_series(1,60) i cross join cats c join health_records h on h.cat_id=c.id
    where c.id=$1`,
    [catId(1)],
  );
  await w.sql(`
    insert into cats(id,rescuer_id,status,published_at,data)
    select id,rescuer_id,'available',now(),listing || jsonb_build_object('id',id,'photos',
      (select jsonb_agg(photo || jsonb_build_object('url',
        'https://project.supabase.co/storage/v1/object/public/cat-media/' || folder || '/sample.webp'))
       from jsonb_array_elements(listing->'photos') photo))
    from due_cats`);
  await w.sql(`
    insert into storage.objects(bucket_id,name)
    select 'cat-media', folder || '/sample.webp' from due_cats
    union all select 'vet-documents', folder || '/passport.pdf' from due_cats
    union all select 'vet-documents', folder || '/certificate.pdf' from due_cats`);
  await w.sql(`
    insert into media_assets(path,owner_id,cat_id,content_type,public_url)
    select folder || '/sample.webp', rescuer_id, id, 'image/webp',
      'https://project.supabase.co/storage/v1/object/public/cat-media/' || folder || '/sample.webp'
    from due_cats`);
  await w.sql(`
    insert into health_records(cat_id,data,verified_at)
    select id,health || jsonb_build_object(
      'booster_due', ((now() at time zone 'Asia/Dubai')::date + 13)::text,
      'passport_path', folder || '/passport.pdf',
      'certificate_path', folder || '/certificate.pdf'), verified_at
    from due_cats`);
  assert.equal(
    (await w.sql('select count(*) n from due_cats where cached_ready(id)')).rows[0].n,
    60,
  );

  await w.sql('select start_maintenance()');
  const first = await nextReminders();
  assert.equal(first.health_processed, 50);
  assert.equal(first.complete, false);
  assert.equal(first.cursor, '41000000-0000-4000-8000-000000000050');
  assert.equal(
    (await w.sql("select cursor_value from maintenance_state where step='reminders'")).rows[0]
      .cursor_value,
    first.cursor,
  );
  const second = await nextReminders();
  assert.equal(second.health_processed, 10);
  assert.equal(second.complete, true);
  assert.equal((await nextReminders()).skipped, true);

  const sent = async () =>
    (
      await w.sql(`
    select entity_id,kind from email_outbox e join due_cats d on d.id=e.entity_id
    where e.kind like 'health_reminder%' order by entity_id
  `)
    ).rows;
  const reminders = await sent();
  assert.equal(reminders.length, 60);
  assert.equal(new Set(reminders.map((r) => r.entity_id)).size, 60);
  assert(reminders.every((r) => r.kind === 'health_reminder'));

  await w.sql("update maintenance_state set cycle_day=cycle_day-1 where step='reminders'");
  await w.sql('select start_maintenance()');
  assert.equal((await nextReminders()).complete, false);
  assert.equal((await nextReminders()).complete, true);
  assert.deepEqual(await sent(), reminders);
});

test('scheduler sends a throttled unread alert after handover once the cooldown expires', async () => {
  const send = (text) => action(demoAdopter, { action: 'message', id: adoption, text });
  const queued = async () =>
    (
      await w.sql(
        `
    select id,payload from email_outbox
    where entity_id=$1 and recipient_id=$2 and kind='unread_chat'
      and sent_at is null and cancelled_at is null
  `,
        [adoption, rescuer],
      )
    ).rows;
  assert.equal(
    (await w.sql('select status from applications where id=$1', [adoption])).rows[0].status,
    'completed',
  );

  await send('The first evening went well.');
  const [first] = await queued();
  assert(first);
  await w.sql('select mark_email_delivered($1)', [first.id]);
  await send('She has stopped eating.');
  await w.sql('select queue_due_chats()');
  assert.deepEqual(await queued(), []);

  await w.sql(
    `
    update application_reads set last_delivered_at=now()-interval '31 minutes'
    where application_id=$1 and user_id=$2
  `,
    [adoption, rescuer],
  );
  await w.sql('select queue_due_chats()');
  const [late] = await queued();
  assert(late);
  assert.notEqual(late.id, first.id);
  assert.equal(late.payload.application_id, adoption);
  assert.equal(
    (await w.sql('select chat_email_pending($1) pending', [late.id])).rows[0].pending,
    true,
  );
  await w.sql('select queue_due_chats()');
  assert.deepEqual(await queued(), [late]);
});

test('a returned adoption retains the original document for both parties', async () => {
  const path = adoption + '/original.pdf';
  const hash = 'a'.repeat(64);
  await w.sql('update agreements set document_path=$2,document_sha256=$3 where application_id=$1', [
    adoption,
    path,
    hash,
  ]);
  await w.sql("insert into storage.objects(bucket_id,name) values('agreements',$1)", [path]);

  assert.throws(() => validateAction({ action: 'return_cat', id: adoption, reason: '  Move  ' }));
  await action(rescuer, { action: 'return_cat', id: adoption, reason: '  Housing changed.  ' });
  const row = (
    await w.sql(
      `
    select g.document_path,g.document_sha256,g.ended_at,g.voided_at,a.status,a.note
    from agreements g join applications a on a.id=g.application_id where a.id=$1
  `,
      [adoption],
    )
  ).rows[0];
  assert(row.ended_at);
  assert.equal(row.voided_at, null);
  assert.equal(row.status, 'returned');
  assert.equal(row.note, 'Housing changed.');
  assert.equal(row.document_path, path);
  assert.equal(row.document_sha256, hash);

  for (const participant of [demoAdopter, rescuer]) {
    await w.as(participant, async () => {
      assert.equal(
        (await w.sql('select agreement_downloadable($1) ok', [adoption])).rows[0].ok,
        true,
      );
      assert.deepEqual(
        (await w.sql("select name from storage.objects where bucket_id='agreements'")).rows,
        [{ name: path }],
      );
    });
  }
  await w.as(w.other, async () => {
    await assert.rejects(w.sql('select agreement_downloadable($1)', [adoption]), /securityError/);
    assert.deepEqual(
      (await w.sql("select name from storage.objects where bucket_id='agreements'")).rows,
      [],
    );
  });
});

test('participants can report a conversation for admin review', async () => {
  const report = {
    action: 'report',
    target_type: 'application',
    target_id: adoption,
    reason: '  Asked for a deposit in chat.  ',
  };
  await assert.rejects(action(w.other, report), /securityError/);
  const { id } = await action(demoAdopter, report);
  assert.deepEqual(
    (await w.sql('select target_id,target_type,reason from reports where id=$1', [id])).rows,
    [
      {
        target_id: adoption,
        target_type: 'application',
        reason: report.reason.trim(),
      },
    ],
  );
  assert.deepEqual(
    (
      await w.sql(
        "select recipient_id from email_outbox where kind='admin_report' and entity_id=$1",
        [id],
      )
    ).rows,
    [{ recipient_id: demoAdmin }],
  );
});

test('admin upload quotas control the service rate limit and survive old settings clients', async () => {
  const settings = { ...defaultSettings, media_hour_limit: 48, media_day_limit: 100 };
  await assert.rejects(action(rescuer, { action: 'set_settings', settings }), /securityError/);
  await action(demoAdmin, { action: 'set_settings', settings });
  for (let i = 0; i < 48; i++) await w.sql('select consume_media_rate($1)', [rescuerIds[2]]);
  await assert.rejects(w.sql('select consume_media_rate($1)', [rescuerIds[2]]), /rateLimit/);
  const { media_hour_limit, media_day_limit, ...legacy } = settings;
  await action(demoAdmin, { action: 'set_settings', settings: legacy });
  assert.deepEqual((await w.sql('select data from settings')).rows[0].data, settings);
  const invalid = { ...settings, media_day_limit: 40 };
  assert.throws(() => validateAction({ action: 'set_settings', settings: invalid }));
  await w.as(demoAdmin, () =>
    assert.rejects(w.action({ action: 'set_settings', settings: invalid }), /validationError/),
  );
});

test('WhatsApp opt-in is exposed in browse, and only signed-in callers can fetch the number', async () => {
  const phone = '+971501234567';
  const contact = rescuerIds[1];
  await w.sql('update rescuers set whatsapp_public=true,whatsapp=$2 where id=$1', [contact, phone]);
  await w.db.exec('set role anon');
  try {
    const catalogue = (await w.sql('select browse_cats() result')).rows[0].result;
    assert.equal(catalogue.rescuers.find((r) => r.id === contact).whatsapp_public, true);
    assert(!JSON.stringify(catalogue).includes(phone));
    await assert.rejects(w.sql('select qitta_rescuer_contact($1)', [contact]), /permission denied/);
    await assert.rejects(w.sql('select whatsapp from rescuers'), /permission denied/);
  } finally {
    await w.db.exec('reset role');
  }
  await w.as(demoAdopter, async () => {
    await assert.rejects(w.sql('select whatsapp from rescuers'), /permission denied/);
    const { result } = (await w.sql('select qitta_rescuer_contact($1) result', [contact])).rows[0];
    assert.equal(result.whatsapp, phone);
  });
  await w.sql('update rescuers set whatsapp_public=false where id=$1', [contact]);
  await w.as(demoAdopter, () =>
    assert.rejects(w.sql('select qitta_rescuer_contact($1)', [contact]), /contactUnavailable/),
  );
});

test('catalogue pagination and search reach cats outside the first page', async () => {
  const first = (await w.sql("select qitta_catalogue('{}') d")).rows[0].d;
  assert.equal(first.cats.length, 12);
  assert.equal(first.next_offset, 12);
  const second = (await w.sql('select qitta_catalogue(\'{"offset":12}\') d')).rows[0].d;
  assert.equal(second.cats.length, 12);
  assert.equal(new Set([...first.cats, ...second.cats].map((cat) => cat.id)).size, 24);
  const cid = second.cats[0].id;
  await w.sql(
    "update cats set data=jsonb_set(data,'{name}',to_jsonb('Second page special cat'::text)) where id=$1",
    [cid],
  );
  const search = (await w.sql('select qitta_catalogue(\'{ "query": "second page special" }\') d'))
    .rows[0].d;
  assert.deepEqual(
    search.cats.map((cat) => cat.id),
    [cid],
  );
});
