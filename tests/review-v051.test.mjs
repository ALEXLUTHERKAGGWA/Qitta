import { after, before, test } from 'node:test';
import assert from 'node:assert/strict';
import { fixture } from './support/database.mjs';
import { catId, demoAdmin, demoAdopter, seedCats } from '../lib/seed.ts';
import { validateAction } from '../lib/validation.ts';

let w;
let application;
const rescuer = seedCats[0].rescuer_id;
const action = (actor, payload) => w.as(actor, () => w.action(validateAction(payload)));
before(async () => {
  w = await fixture();
  application = await action(demoAdopter, {
    action: 'apply',
    cat_id: catId(0),
    answers: ['A safe indoor home is ready.', 'We have prepared a room for the cat.'],
  });
});
after(async () => w?.db.close());

test('one open chat auto-flag queues one admin email until the flag is resolved', async () => {
  const flags = async () =>
    (
      await w.sql("select id,resolved from reports where target_id=$1 and reason='Auto flag'", [
        application.id,
      ])
    ).rows;
  const mailCount = async () =>
    (
      await w.sql(
        "select count(*) n from email_outbox e join reports r on e.entity_id=r.id where r.target_id=$1 and e.kind='admin_report'",
        [application.id],
      )
    ).rows[0].n;
  const message = (actor, text) => action(actor, { action: 'message', id: application.id, text });
  await message(demoAdopter, 'Someone asked for a deposit.');
  await message(rescuer, 'No deposit needed.');
  await message(demoAdopter, 'لا تدفع عربون');
  const open = await flags();
  assert.equal(open.length, 1);
  assert.equal(await mailCount(), 1);
  await action(demoAdmin, { action: 'resolve', id: open[0].id });
  await message(rescuer, 'Never pay a deposit.');
  assert.equal((await flags()).filter((r) => !r.resolved).length, 1);
  assert.equal(await mailCount(), 2);
});

test('share-contact boundaries agree and a whitespace cancellation uses the default reason', async () => {
  const id = application.id;
  await action(rescuer, { action: 'change_application', id, status: 'approved' });
  assert.throws(() => validateAction({ action: 'share_contact', id, contact: '  ab  ' }));
  await w.as(rescuer, () =>
    assert.rejects(
      w.action({ action: 'share_contact', id, contact: 'ab' }),
      /required|validationError/,
    ),
  );
  await action(rescuer, { action: 'share_contact', id, contact: '  abc  ' });
  assert.equal(
    (await w.sql('select contact_text from applications where id=$1', [id])).rows[0].contact_text,
    'abc',
  );
  await action(demoAdopter, {
    action: 'agreement',
    id,
    name: 'Example adopter',
    consent: true,
    locale: 'en',
    version: 2,
  });
  await action(demoAdopter, { action: 'cancel_adoption', id, reason: '   ' });
  assert.equal(
    (await w.sql('select void_reason from agreements where application_id=$1', [id])).rows[0]
      .void_reason,
    'Cancelled before handover',
  );
});

test('unmet neuter deadlines notify available and reserved cats once', async () => {
  for (const [i, status, neutered] of [
    [2, 'available', false],
    [3, 'reserved', false],
    [4, 'available', true],
  ]) {
    await w.sql('update cats set status=$2::cat_status where id=$1', [catId(i), status]);
    await w.sql(
      `update health_records set data=data || jsonb_build_object(
      'neutered',$2::boolean, 'exception_signed', true,
      'spay_by', ((now() at time zone 'Asia/Dubai')::date+10)::text)
      where cat_id=$1`,
      [catId(i), neutered],
    );
  }
  await w.sql('select maintenance_reminders_page(null,50)');
  await w.sql('select maintenance_reminders_page(null,50)');
  const result = (
    await w.sql(`
    select entity_id,payload->>'due_at' due,recipient_id from email_outbox
    where kind='health_reminder' and payload->'failing_items'='["neutered"]'
    order by entity_id
  `)
  ).rows;
  const due = (await w.sql("select ((now() at time zone 'Asia/Dubai')::date+10)::text due")).rows[0]
    .due;
  assert.deepEqual(
    result,
    [2, 3].map((i) => ({ entity_id: catId(i), due, recipient_id: seedCats[i].rescuer_id })),
  );
});

test('a malformed bonded ID is quarantined and the same health page processes the next cat', async () => {
  const broken = catId(0);
  const next = catId(1);
  await w.sql('alter table cats disable trigger health_cache_cat');
  try {
    await w.sql("update cats set data=jsonb_set(data,'{bonded_id}','\"not-a-uuid\"') where id=$1", [
      broken,
    ]);
  } finally {
    await w.sql('alter table cats enable trigger health_cache_cat');
  }
  await w.sql(
    `update health_records set data=jsonb_set(data,'{booster_due}',
    to_jsonb(((now() at time zone 'Asia/Dubai')::date-1)::text)) where cat_id=$1`,
    [next],
  );
  const first = (await w.sql('select maintenance_health(null,2) result')).rows[0].result;
  assert.equal(first.processed, 2);
  assert.equal(first.paused, 2);
  assert.equal(first.cursor, next);
  const cats = (
    await w.sql('select status from cats where id=any($1::uuid[]) order by id', [[broken, next]])
  ).rows;
  assert.deepEqual(cats, [{ status: 'paused' }, { status: 'paused' }]);
  const failure = (
    await w.sql(
      "select last_error from maintenance_failures where step='health' and entity_key=$1",
      [broken],
    )
  ).rows[0];
  assert.match(failure.last_error, /invalid input syntax for type uuid/);
  assert.equal(
    (
      await w.sql(
        "select count(*) n from reports where target_id=$1 and reason='Health record check failed'",
        [broken],
      )
    ).rows[0].n,
    1,
  );
  assert.equal(
    (
      await w.sql(
        "select count(*) n from email_outbox where entity_id=$1 and kind='health_update' and payload->'failing_items'='[\"recordsNeedCorrection\"]'",
        [broken],
      )
    ).rows[0].n,
    1,
  );
  const rest = (await w.sql('select maintenance_health($1,50) result', [first.cursor])).rows[0]
    .result;
  assert.equal(rest.complete, true);
  assert(rest.processed > 0);
});
