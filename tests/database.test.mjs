import { supabaseDefaultGrants } from './support/default-grants.mjs';
import { test, before, after } from 'node:test';
import assert from 'node:assert/strict';
import { readdir, readFile } from 'node:fs/promises';
import { PGlite } from '@electric-sql/pglite';
import { seedCats, seedRescuers, demoAdopter, demoAdmin, catId, rescuerIds } from '../lib/seed.ts';
const db = new PGlite();
const other = '10000000-0000-4000-8000-000000000006';
const sql = (s, p = []) => db.query(s, p);
let actor;
async function as(id, fn) {
  actor = id;
  await db.exec(`set role authenticated;set request.jwt.claim.sub='${id}';`);
  try {
    return await fn();
  } finally {
    await db.exec('reset role;reset request.jwt.claim.sub;');
  }
}
const action = async (p) => {
  await db.exec('set role service_role');
  if (p.action === 'agreement' && p.version === undefined) p = { ...p, version: 2 };
  if (p.action === 'coming_soon') p = { reviewed: true, ...p };
  if (p.action === 'publish' && !p.revisions) {
    const row = (
      await sql(
        'select u.cat_id,u.revision from listing_updates u where u.cat_id=any(bond_ids($1))',
        [p.id],
      )
    ).rows;
    p = { ...p, revisions: Object.fromEntries(row.map((r) => [r.cat_id, r.revision])) };
  }
  await db.exec('set role service_role');
  try {
    return (
      await sql('select qitta_action_as($1::uuid,$2::jsonb) result', [actor, JSON.stringify(p)])
    ).rows[0].result;
  } finally {
    await db.exec('set role authenticated');
  }
};
let appId;
before(async () => {
  await db.exec(
    `create role anon;create role authenticated;create role service_role bypassrls;create schema auth;create schema storage;create table auth.users(id uuid primary key,raw_user_meta_data jsonb default '{}',phone text,phone_confirmed_at timestamptz,email_confirmed_at timestamptz);create function auth.uid() returns uuid language sql stable as $$select nullif(current_setting('request.jwt.claim.sub',true),'')::uuid$$;grant usage on schema auth,storage to authenticated,anon,service_role;grant execute on function auth.uid() to authenticated,anon,service_role;create table storage.buckets(id text primary key,name text,public boolean,file_size_limit bigint,allowed_mime_types text[]);create table storage.objects(id uuid default gen_random_uuid(),bucket_id text,name text,primary key(bucket_id,name));alter table storage.objects enable row level security;create function storage.foldername(text) returns text[] language sql immutable as $$select string_to_array($1,'/')$$;create publication supabase_realtime;`,
  );
  await supabaseDefaultGrants(db);
  const migrations = new URL('../supabase/migrations/', import.meta.url);
  for (const file of (await readdir(migrations)).filter((name) => name.endsWith('.sql')).sort()) {
    const migration = await readFile(new URL(file, migrations), 'utf8');
    await db.exec(migration.replace(/create extension if not exists pgcrypto;/i, ''));
  }
  for (const id of [...rescuerIds, demoAdmin, demoAdopter, other])
    await sql(
      'insert into auth.users(id,raw_user_meta_data,phone,phone_confirmed_at,email_confirmed_at) values($1,\'{"adult":true,"consent_at":"2026-11-03","full_name":"Sample person"}\', \'971501234567\',now(),now())',
      [id],
    );
  await sql("update profiles set role='admin' where id=$1", [demoAdmin]);
  for (const r of seedRescuers) {
    await sql(
      'insert into rescuers(id,name,name_ar,kind,emirates,clinic,status) values($1,$2,$3,$4,$5,$6,$7)',
      [r.id, r.name, r.name_ar, r.kind, r.emirates, r.clinic, r.status],
    );
    await sql("update profiles set role='rescuer' where id=$1", [r.id]);
  }
  for (const c of seedCats) {
    const d = { ...c };
    delete d.health;
    const path = c.rescuer_id + '/' + c.id + '/sample.webp';
    const url = 'https://project.supabase.co/storage/v1/object/public/cat-media/' + path;
    d.photos = c.photos.map((p) => ({ ...p, url }));
    await sql("insert into storage.objects(bucket_id,name) values('cat-media',$1)", [path]);
    await sql(
      "insert into media_assets(path,owner_id,cat_id,content_type,public_url) values($1,$2,$3,'image/webp',$4)",
      [path, c.rescuer_id, c.id, url],
    );
    const h = {
      ...c.health,
      passport_path: c.rescuer_id + '/' + c.id + '/passport.pdf',
      certificate_path: c.rescuer_id + '/' + c.id + '/certificate.pdf',
    };
    delete h.verified_at;
    await sql(
      "insert into cats(id,rescuer_id,status,data,created_at) values($1,$2,'in_review',$3,$4)",
      [c.id, c.rescuer_id, JSON.stringify(d), c.created_at],
    );
    await sql('insert into health_records(cat_id,data) values($1,$2)', [c.id, JSON.stringify(h)]);
    for (const name of [h.passport_path, h.certificate_path])
      await sql("insert into storage.objects(bucket_id,name) values('vet-documents',$1)", [name]);
  }
  for (const c of seedCats)
    await as(demoAdmin, () => action({ action: 'publish', id: c.id, reviewed: true }));
  const profile = {
    full_name: 'Sample adopter',
    emirate: 'dubai',
    area: 'Al Barsha',
    housing: 'apartment',
    floor: 3,
    netted: true,
    pets_allowed: true,
    other_pets: 'None',
    kids: 'None',
    hours_alone: 5,
    experience: 'I have cared for cats for years.',
    relocation_plan: 'I will take my cat with me whenever I relocate.',
    adult: true,
    consent: true,
  };
  await as(demoAdopter, () => action({ action: 'save_profile', profile }));
  await as(other, () => action({ action: 'save_profile', profile }));
});
after(async () => await db.close());
test('public projection excludes private microchips, vet files and adopter profiles', async () => {
  const r = await sql('select browse_cats() d');
  assert.equal(r.rows[0].d.cats.length, 12);
  const text = JSON.stringify(r.rows[0].d);
  assert(!text.includes('passport_path'));
  assert(!text.includes('microchip"'));
  assert(!text.includes('relocation_plan'));
});
test('RLS isolates adopter data and blocks direct role escalation', async () => {
  await as(demoAdopter, async () => {
    assert.equal((await sql('select * from health_records')).rows.length, 0);
    assert.equal((await sql('select * from profiles')).rows.length, 1);
    await assert.rejects(sql("update profiles set role='admin'"), /permission denied/);
    await assert.rejects(sql('select run_maintenance()'), /permission denied/);
  });
});
test('email-only registration: confirmed email applies without phone, unconfirmed cannot', async () => {
  const answers = [
    'This cat seems lovely.',
    'A quiet room for settling in.',
    'I can offer lifelong care.',
  ];
  const emailOnly = '10000000-0000-4000-8000-000000000007';
  await sql(
    'insert into auth.users(id,raw_user_meta_data,phone,phone_confirmed_at,email_confirmed_at) values($1,\'{"adult":true,"consent_at":"2026-11-03","full_name":"Email only"}\',null,null,null)',
    [emailOnly],
  );
  const profile = {
    full_name: 'Email only adopter',
    emirate: 'dubai',
    area: 'Al Barsha',
    housing: 'apartment',
    floor: 3,
    netted: true,
    pets_allowed: true,
    other_pets: 'None',
    kids: 'None',
    hours_alone: 5,
    experience: 'I have cared for cats for years.',
    relocation_plan: 'I will take my cat with me whenever I relocate.',
    adult: true,
    consent: true,
    contact_phone: '+971501234567',
  };
  await as(emailOnly, () => action({ action: 'save_profile', profile }));
  await as(emailOnly, () =>
    assert.rejects(action({ action: 'apply', cat_id: catId(4), answers }), /securityError/),
  );
  await sql('update auth.users set email_confirmed_at=now() where id=$1', [emailOnly]);
  const applied = await as(emailOnly, () =>
    action({ action: 'apply', cat_id: catId(4), answers }),
  );
  assert(applied.id);
  const stored = (
    await sql('select profile from applications where id=$1', [applied.id])
  ).rows[0];
  assert.equal(stored.profile.contact_phone, '+971501234567');
});
test('contact phone is optional but validated when present', async () => {
  const emailOnly = '10000000-0000-4000-8000-000000000007';
  const profile = {
    full_name: 'Email only adopter',
    emirate: 'dubai',
    area: 'Al Barsha',
    housing: 'apartment',
    floor: 3,
    netted: true,
    pets_allowed: true,
    other_pets: 'None',
    kids: 'None',
    hours_alone: 5,
    experience: 'I have cared for cats for years.',
    relocation_plan: 'I will take my cat with me whenever I relocate.',
    adult: true,
    consent: true,
  };
  await as(emailOnly, async () => {
    await assert.rejects(
      action({ action: 'save_profile', profile: { ...profile, contact_phone: '12345' } }),
      /phoneError/,
    );
    await action({ action: 'save_profile', profile: { ...profile, contact_phone: '' } });
    await action({ action: 'save_profile', profile });
  });
});
test('application limit is enforced in Postgres', async () => {
  await as(demoAdopter, async () => {
    for (let i = 0; i < 3; i++) {
      const r = await action({
        action: 'apply',
        cat_id: catId(i),
        answers: [
          'This cat seems lovely.',
          'A quiet room for settling in.',
          'I can offer lifelong care.',
        ],
      });
      if (i === 0) appId = r.id;
    }
    await assert.rejects(
      action({
        action: 'apply',
        cat_id: catId(3),
        answers: ['This cat seems lovely.', 'A quiet room for settling in.'],
      }),
      /applicationCap/,
    );
  });
});
test('other adopters cannot read, message or approve another application', async () => {
  await as(other, async () => {
    assert.equal((await sql('select * from applications where id=$1', [appId])).rows.length, 0);
    await assert.rejects(
      action({ action: 'message', id: appId, text: 'Hello there' }),
      /securityError/,
    );
    await assert.rejects(
      action({ action: 'change_application', id: appId, status: 'approved' }),
      /securityError/,
    );
  });
});
test('chat redacts contact details before a rescuer explicitly shares', async () => {
  await as(demoAdopter, () =>
    action({ action: 'message', id: appId, text: 'Call +971 50 123 4567 or hello@example.com' }),
  );
  const m = (await sql('select text from messages where application_id=$1', [appId])).rows[0].text;
  assert(!m.includes('example.com'));
  assert(!m.includes('123 4567'));
});
test('rescuer sees only applications to their own cats', async () => {
  await as(rescuerIds[1], async () =>
    assert.equal((await sql('select * from applications')).rows.length, 1),
  );
  await as(rescuerIds[0], async () =>
    assert.equal((await sql('select * from applications')).rows.length, 2),
  );
});
test('admin publish rejects missing records and stale boosters', async () => {
  await sql("update cats set status='in_review' where id=$1", [catId(3)]);
  await sql(
    "update health_records set data=jsonb_set(data,'{booster_due}',to_jsonb((current_date-1)::text)) where cat_id=$1",
    [catId(3)],
  );
  await as(demoAdmin, () =>
    assert.rejects(action({ action: 'publish', id: catId(3), reviewed: true }), /healthGate/),
  );
});
test('reservation notifies other applicants, and only adopter can sign', async () => {
  await as(other, () =>
    action({
      action: 'apply',
      cat_id: catId(0),
      answers: ['This cat seems lovely.', 'A quiet room for settling in.'],
    }),
  );
  await as(rescuerIds[0], () =>
    action({ action: 'change_application', id: appId, status: 'approved' }),
  );
  assert.equal(
    (await sql('select status from cats where id=$1', [catId(0)])).rows[0].status,
    'reserved',
  );
  assert.equal(
    (await sql('select status from applications where adopter_id=$1', [other])).rows[0].status,
    'declined',
  );
  await as(rescuerIds[0], () =>
    assert.rejects(
      action({ action: 'agreement', id: appId, name: 'Someone Else', consent: true, locale: 'en' }),
      /securityError/,
    ),
  );
  await as(demoAdopter, () =>
    action({ action: 'agreement', id: appId, name: 'Sample Adopter', consent: true, locale: 'en' }),
  );
});
test('handover is gated, generates check-ins and annual reminder', async () => {
  await as(rescuerIds[0], () =>
    action({ action: 'confirm_agreement', id: appId, name: 'Sample rescuer', consent: true }),
  );
  await as(rescuerIds[0], () => action({ action: 'handover', id: appId }));
  assert.equal(
    (await sql('select status from cats where id=$1', [catId(0)])).rows[0].status,
    'adopted',
  );
  const kinds = (await sql('select kind from reminders where application_id=$1', [appId])).rows.map(
    (x) => x.kind,
  );
  assert(kinds.includes('day3'));
  assert(kinds.includes('week2'));
  assert(kinds.includes('month3'));
  assert(kinds.includes('annual_care'));
});
test('maintenance pauses expired listings and purges declined applications after six months', async () => {
  await sql(
    "update health_records set data=jsonb_set(data,'{booster_due}',to_jsonb((current_date-1)::text)) where cat_id=$1",
    [catId(4)],
  );
  await sql(
    "update applications set declined_at=now()-interval '7 months' where adopter_id=$1 and status='declined'",
    [other],
  );
  await sql('select run_maintenance()');
  assert.equal(
    (await sql('select status from cats where id=$1', [catId(4)])).rows[0].status,
    'paused',
  );
  assert.equal(
    (await sql('select * from applications where adopter_id=$1', [other])).rows.length,
    0,
  );
});
test('bonded reservation is atomic and both cats appear in the signed agreement', async () => {
  const id = await as(other, () =>
    action({
      action: 'apply',
      cat_id: catId(6),
      answers: ['We can welcome both cats.', 'A quiet home and patient introductions.'],
    }),
  );
  await as(rescuerIds[1], () =>
    action({ action: 'change_application', id: id.id, status: 'approved' }),
  );
  const cats = (
    await sql('select status from cats where id=any($1::uuid[])', [[catId(6), catId(7)]])
  ).rows;
  assert(cats.every((c) => c.status === 'reserved'));
  await as(other, () =>
    action({
      action: 'agreement',
      id: id.id,
      name: 'Sample Pair Adopter',
      consent: true,
      locale: 'ar',
    }),
  );
  const g = (await sql('select cat_snapshot from agreements where application_id=$1', [id.id]))
    .rows[0];
  assert.equal(g.cat_snapshot.length, 2);
  const copy = (await sql('select cat_projection($1,true) c', [catId(6)])).rows[0].c;
  copy.story_en += ' We love our bonded companion.';
  await as(rescuerIds[1], () => action({ action: 'save_listing', cat: copy, review: true }));
  assert.equal(
    (await sql('select status from cats where id=$1', [catId(6)])).rows[0].status,
    'reserved',
  );
  const before = (await sql('select * from agreements where application_id=$1', [id.id])).rows[0];
  assert.equal(before.rescuer_snapshot.name, seedRescuers[1].name);
  assert(before.cat_snapshot.every((c) => /^\d{15}$/.test(c.microchip)));
  assert.equal(Number(before.fee_snapshot), seedCats[6].fee + seedCats[7].fee);
  await as(rescuerIds[1], () =>
    action({ action: 'confirm_agreement', id: id.id, name: 'Bonded rescuer', consent: true }),
  );
  await as(rescuerIds[1], () => action({ action: 'handover', id: id.id }));
  assert(
    (
      await sql('select status from cats where id=any($1::uuid[])', [[catId(6), catId(7)]])
    ).rows.every((c) => c.status === 'adopted'),
  );
  const reminders = (
    await sql("select * from reminders where application_id=$1 and kind='booster'", [id.id])
  ).rows;
  assert.equal(reminders.length, 2);
  assert.equal(String(reminders[0].due_at), String(reminders[1].due_at));
  assert.notEqual(reminders[0].cat_id, reminders[1].cat_id);
  await assert.rejects(
    sql(
      'insert into reminders(recipient_id,application_id,cat_id,kind,due_at) select recipient_id,application_id,cat_id,kind,due_at from reminders where id=$1',
      [reminders[0].id],
    ),
    /reminder_per_cat/,
  );
  await as(rescuerIds[1], () =>
    action({ action: 'return_cat', id: id.id, reason: 'Both cats returned to their rescuer.' }),
  );
  for (const cid of [catId(6), catId(7)])
    await as(demoAdmin, () => action({ action: 'publish', id: cid, reviewed: true }));
  const again = await as(other, () =>
    action({
      action: 'apply',
      cat_id: catId(6),
      answers: ['We can welcome both cats.', 'Our home is now ready for both.'],
    }),
  );
  await as(rescuerIds[1], () =>
    action({ action: 'change_application', id: again.id, status: 'approved' }),
  );
  await as(other, () =>
    action({
      action: 'agreement',
      id: again.id,
      name: 'Sample Pair Adopter',
      consent: true,
      locale: 'en',
    }),
  );
});
test('Coming soon is off by default and never bypasses the handover gate', async () => {
  const id = catId(11);
  await sql(
    "update cats set status='in_review',data=jsonb_set(data,'{ready_from}',to_jsonb((current_date+60)::text)) where id=$1",
    [id],
  );
  await sql(
    "update health_records set data=jsonb_set(data,'{fvrcp_dates}','[]'),verified_at=null where cat_id=$1",
    [id],
  );
  await as(demoAdmin, () =>
    assert.rejects(action({ action: 'coming_soon', id }), /reservationOnly/),
  );
  await as(demoAdmin, () =>
    action({
      action: 'set_settings',
      settings: {
        min_age_weeks: 16,
        health_valid_days: 30,
        recheck_days: 183,
        fee_cap: 750,
        application_cap: 3,
        coming_soon: true,
        waiting_days: 60,
      },
    }),
  );
  await as(demoAdmin, () => action({ action: 'coming_soon', id }));
  const app = await as(other, () =>
    action({
      action: 'apply',
      cat_id: id,
      answers: ['We will wait until ready.', 'We have a quiet safe home for this cat.'],
    }),
  );
  await as(rescuerIds[0], () =>
    action({ action: 'change_application', id: app.id, status: 'approved' }),
  );
  await as(other, () =>
    assert.rejects(
      action({
        action: 'agreement',
        id: app.id,
        name: 'Sample Waiting Adopter',
        consent: true,
        locale: 'en',
      }),
      /agreementNotReady/,
    ),
  );
  await as(rescuerIds[0], () =>
    assert.rejects(action({ action: 'handover', id: app.id }), /healthGate/),
  );
});
test('own application cats remain accessible when paused or Coming soon is disabled, without leaking vet files', async () => {
  const a = (
    await sql(
      "select * from applications where adopter_id=$1 and cat_id=$2 and status='approved'",
      [other, catId(11)],
    )
  ).rows[0];
  // Reproduce an approved application with no signed agreement.
  await sql('delete from agreements where application_id=$1', [a.id]);
  for (const mode of ['disabled', 'admin', 'health']) {
    if (mode === 'disabled')
      await sql("update settings set data=jsonb_set(data,'{coming_soon}','false')");
    else if (mode === 'admin')
      await as(demoAdmin, () => action({ action: 'pause_listing', id: catId(11) }));
    else {
      await sql(
        "update health_records set data=jsonb_set(data,'{fvrcp_dates}',$2::jsonb),verified_at=now() where cat_id=$1",
        [catId(11), JSON.stringify(seedCats[11].health.fvrcp_dates)],
      );
      await sql("update cats set status='reserved' where id=$1", [catId(11)]);
      await sql(
        "update health_records set data=jsonb_set(data,'{checked_at}',to_jsonb((current_date-184)::text)) where cat_id=$1",
        [catId(11)],
      );
      await sql('select run_maintenance()');
    }
    assert(!(await sql('select browse_cats() d')).rows[0].d.cats.some((c) => c.id === catId(11)));
    await as(other, async () => {
      const w = (await sql('select qitta_workspace() d')).rows[0].d;
      const c = w.cats.find((c) => c.id === catId(11));
      assert(c);
      assert(w.apps.find((app) => app.id === a.id));
      assert(!c.health.microchip);
      assert(!c.health.passport_path);
      assert(!c.health.certificate_path);
      assert.equal(w.cats.filter((c) => c.id === catId(11)).length, 1);
    });
  }
  await as(demoAdopter, async () => {
    const w = (await sql('select qitta_workspace() d')).rows[0].d;
    assert(!w.cats.some((c) => c.id === catId(11)));
  });
});
test('admin rescuer emails only queue on entry into pending', async () => {
  const id = '10000000-0000-4000-8000-000000000088';
  await sql('insert into auth.users(id) values($1)', [id]);
  const count = async () =>
    Number(
      (
        await sql(
          "select count(*) n from email_outbox where kind='admin_rescuer' and entity_id=$1",
          [id],
        )
      ).rows[0].n,
    );
  await sql(
    "insert into rescuers(id,name,kind,emirates,clinic) values($1,'New rescue','individual',array['dubai'],'Partner vet')",
    [id],
  );
  assert.equal(await count(), 1);
  await sql("update rescuers set name='New rescue updated' where id=$1", [id]);
  assert.equal(await count(), 1);
  await as(demoAdmin, () => action({ action: 'approve_rescuer', id, approve: true }));
  assert.equal(await count(), 1);
  await sql("update rescuers set name='Approved update' where id=$1", [id]);
  assert.equal(await count(), 1);
  await sql("update rescuers set status='rejected' where id=$1", [id]);
  assert.equal(await count(), 1);
  await sql("update rescuers set status='pending' where id=$1", [id]);
  assert.equal(await count(), 2);
  await sql('select prepare_account_deletion($1)', [id]);
  assert.equal(await count(), 2);
});
test('text corrections and health renewals are staged while verified publication stays live', async () => {
  const cid = catId(5);
  const before = (await sql('select verified_at from health_records where cat_id=$1', [cid]))
    .rows[0].verified_at;
  const c = (await sql('select cat_projection($1,true) c', [cid])).rows[0].c;
  c.story_en += ' A corrected sentence.';
  const result = await as(rescuerIds[0], () =>
    action({ action: 'save_listing', cat: c, review: true }),
  );
  assert.equal(result.email_queued, true);
  assert.equal(
    (await sql("select data->>'story_en' story from cats where id=$1", [cid])).rows[0].story,
    seedCats[5].story_en,
  );
  assert.equal(
    (await sql("select data->>'story_en' story from listing_updates where cat_id=$1", [cid]))
      .rows[0].story,
    c.story_en,
  );
  await as(demoAdmin, () => action({ action: 'publish', id: cid, reviewed: true }));
  assert.equal(
    (await sql('select status from cats where id=$1', [cid])).rows[0].status,
    'available',
  );
  assert.equal(
    String(
      (await sql('select verified_at from health_records where cat_id=$1', [cid])).rows[0]
        .verified_at,
    ),
    String(before),
  );
  c.health.vet += ' Branch';
  await as(rescuerIds[0], () => action({ action: 'save_listing', cat: c, review: true }));
  assert.equal(
    (await sql('select status from cats where id=$1', [cid])).rows[0].status,
    'available',
  );
  assert.equal(
    String(
      (await sql('select verified_at from health_records where cat_id=$1', [cid])).rows[0]
        .verified_at,
    ),
    String(before),
  );
  assert((await sql('select * from listing_updates where cat_id=$1', [cid])).rows.length === 1);
  await as(demoAdmin, () => action({ action: 'publish', id: cid, reviewed: true }));
  c.story_en = 'This cat is for sale, pay a deposit.';
  await as(rescuerIds[0], () => action({ action: 'save_listing', cat: c, review: true }));
  assert.equal(
    (await sql('select status from cats where id=$1', [cid])).rows[0].status,
    'available',
  );
  c.story_en = 'This rescued cat is looking for a loving home.';
  await as(rescuerIds[0], () => action({ action: 'save_listing', cat: c, review: true }));
  await as(demoAdmin, () => action({ action: 'publish', id: cid, reviewed: true }));
});
test('saving a heart or consent does not queue or flush an unrelated email batch', async () => {
  for (const p of [
    { action: 'save_cat', id: catId(5) },
    { action: 'consent', adult: true, consent: true },
  ])
    assert.equal((await as(other, () => action(p))).email_queued, false);
});
test('REST clients cannot call a mutation or impersonate another actor', async () => {
  await as(demoAdopter, async () => {
    await assert.rejects(
      sql('select qitta_action(\'{"action":"set_settings"}\')'),
      /permission denied/,
    );
    await assert.rejects(
      sql('select qitta_action_as($1,\'{"action":"set_settings"}\')', [demoAdmin]),
      /permission denied/,
    );
  });
});
test('missing profile fails closed, including privileged action checks', async () => {
  const id = '10000000-0000-4000-8000-000000000099';
  await sql('insert into auth.users(id) values($1)', [id]);
  await sql('delete from profiles where id=$1', [id]);
  await as(id, () => assert.rejects(action({ action: 'resolve', id: appId }), /securityError/));
});
test('foreign and external photo/video URLs cannot bypass the scrubbed media registry', async () => {
  const c = structuredClone(seedCats[5]);
  c.id = '20000000-0000-4000-8000-000000000055';
  c.health.passport_path = rescuerIds[0] + '/' + c.id + '/p.pdf';
  c.health.certificate_path = rescuerIds[0] + '/' + c.id + '/v.pdf';
  c.photos = c.photos.map((p) => ({ ...p, url: 'https://evil.example/image.jpg' }));
  await as(rescuerIds[0], () =>
    assert.rejects(action({ action: 'save_listing', cat: c, review: false }), /photos/),
  );
  const url = (await sql('select public_url from media_assets where cat_id=$1', [catId(5)])).rows[0]
    .public_url;
  c.photos = c.photos.map((p) => ({ ...p, url }));
  await as(rescuerIds[0], () =>
    assert.rejects(action({ action: 'save_listing', cat: c, review: false }), /photos/),
  );
  c.id = catId(5);
  c.health.passport_path = rescuerIds[0] + '/' + c.id + '/passport.pdf';
  c.health.certificate_path = rescuerIds[0] + '/' + c.id + '/certificate.pdf';
  c.video_url = 'https://evil.example/video.mp4';
  await as(rescuerIds[0], () =>
    assert.rejects(action({ action: 'save_listing', cat: c, review: false }), /photos/),
  );
});
test('approved rescuer edits retain approval and WhatsApp preference', async () => {
  const r = {
    ...seedRescuers[0],
    name: 'Updated rescuer',
    whatsapp: '+971501234567',
    whatsapp_public: true,
  };
  await as(r.id, () => action({ action: 'save_rescuer', rescuer: r }));
  const row = (await sql('select * from rescuers where id=$1', [r.id])).rows[0];
  assert.equal(row.status, 'approved');
  assert.equal(row.whatsapp_public, true);
  assert((await sql("select * from email_outbox where kind='admin_rescuer'")).rows.length > 0);
});
test('signed bonded reservation can be cancelled and both cats released; adopter can apply again', async () => {
  const a = (
    await sql("select * from applications where cat_id=$1 and status='approved'", [catId(6)])
  ).rows[0];
  await as(other, () =>
    action({
      action: 'cancel_adoption',
      id: a.id,
      reason: 'The meeting showed a different home was needed.',
    }),
  );
  assert.equal(
    (await sql('select status from applications where id=$1', [a.id])).rows[0].status,
    'cancelled',
  );
  assert(
    (await sql('select voided_at from agreements where application_id=$1', [a.id])).rows[0]
      .voided_at,
  );
  assert(
    (
      await sql('select status from cats where id=any($1::uuid[])', [[catId(6), catId(7)]])
    ).rows.every((c) => c.status === 'available'),
  );
  const again = await as(other, () =>
    action({
      action: 'apply',
      cat_id: catId(6),
      answers: ['We would like to try again.', 'We have made changes to our home.'],
    }),
  );
  await as(rescuerIds[1], () =>
    action({ action: 'change_application', id: again.id, status: 'approved' }),
  );
  assert(again.id);
});
test('Happy Tails needs moderation and can be unpublished by its author', async () => {
  await as(demoAdopter, () =>
    action({
      action: 'checkin',
      id: appId,
      body: 'Our cat is settling in very well at home.',
      public: true,
    }),
  );
  let row = (await sql('select * from checkins where application_id=$1', [appId])).rows[0];
  assert.equal(row.public, false);
  assert.equal(row.moderation_status, 'pending');
  assert.equal((await sql('select qitta_tails() d')).rows[0].d.happy_tails.length, 0);
  await as(other, () =>
    assert.rejects(action({ action: 'moderate_tail', id: row.id, approve: true }), /securityError/),
  );
  await as(demoAdmin, () => action({ action: 'moderate_tail', id: row.id, approve: true }));
  assert.equal((await sql('select qitta_tails() d')).rows[0].d.happy_tails.length, 1);
  await as(demoAdopter, () => action({ action: 'unpublish_tail', id: row.id }));
  assert.equal((await sql('select qitta_tails() d')).rows[0].d.happy_tails.length, 0);
});
test('returned cat keeps historical agreement, is paused, and can be reviewed for relisting', async () => {
  await as(rescuerIds[0], () =>
    action({
      action: 'return_cat',
      id: appId,
      reason: 'The adopter has returned the cat under clause 3.',
    }),
  );
  assert.equal(
    (await sql('select status from applications where id=$1', [appId])).rows[0].status,
    'returned',
  );
  assert.equal(
    (await sql('select status from cats where id=$1', [catId(0)])).rows[0].status,
    'paused',
  );
  assert(
    (await sql('select ended_at from agreements where application_id=$1', [appId])).rows[0]
      .ended_at,
  );
  await sql("update cats set status='in_review' where id=$1", [catId(0)]);
  await as(demoAdmin, () => action({ action: 'publish', id: catId(0), reviewed: true }));
  assert.equal(
    (await sql('select status from cats where id=$1', [catId(0)])).rows[0].status,
    'available',
  );
});
test('withdrawn applications and their messages are purged after six months', async () => {
  const a = (
    await sql("select * from applications where adopter_id=$1 and status='pending' limit 1", [
      demoAdopter,
    ])
  ).rows[0];
  await as(demoAdopter, () => action({ action: 'withdraw', id: a.id }));
  await sql("update applications set closed_at=now()-interval '7 months' where id=$1", [a.id]);
  await sql('select run_maintenance()');
  assert.equal((await sql('select * from applications where id=$1', [a.id])).rows.length, 0);
  assert.equal(
    (await sql('select * from messages where application_id=$1', [a.id])).rows.length,
    0,
  );
});
test('notification payloads identify decision, cat, meeting time and failed gate items', async () => {
  const a = (
    await sql("select * from applications where status='approved' and cat_id=$1", [catId(6)])
  ).rows[0];
  await as(rescuerIds[1], () =>
    action({
      action: 'schedule',
      id: a.id,
      time: new Date(Date.now() + 86400000).toISOString(),
      kind: 'meet',
    }),
  );
  const meeting = (
    await sql(
      "select payload from email_outbox where kind='meeting' order by created_at desc limit 1",
    )
  ).rows[0].payload;
  assert.equal(meeting.cat_name, 'Nala');
  assert(meeting.at);
  assert.equal(meeting.application_id, a.id);
  await as(demoAdmin, () =>
    action({ action: 'approve_rescuer', id: rescuerIds[2], approve: false }),
  );
  assert.equal(
    (
      await sql(
        "select payload from email_outbox where kind='rescuer_review' order by created_at desc limit 1",
      )
    ).rows[0].payload.decision,
    'rejected',
  );
  await sql(
    "update health_records set data=jsonb_set(data,'{booster_due}',to_jsonb((current_date-1)::text)) where cat_id=$1",
    [catId(10)],
  );
  await sql('select run_maintenance()');
  const paused = (
    await sql(
      "select payload from email_outbox where kind='health_update' and entity_id=$1 order by created_at desc limit 1",
      [catId(10)],
    )
  ).rows[0].payload;
  assert(paused.cat_name);
  assert(paused.failing_items.includes('vaccines'));
});
test('email failure schedules a later retry with useful error details', async () => {
  await sql('update email_outbox set sent_at=now()');
  const id = (
    await sql("insert into email_outbox(recipient_id,kind) values($1,'test') returning id", [
      demoAdmin,
    ])
  ).rows[0].id;
  let batch = (await sql('select * from claim_email_batch(40)')).rows;
  assert(batch.some((r) => r.id === id));
  await sql('select email_failed($1,$2)', [id, 'Resend HTTP 503 temporarily unavailable']);
  batch = (await sql('select * from claim_email_batch(40)')).rows;
  assert(!batch.some((r) => r.id === id));
  const r = (await sql('select * from email_outbox where id=$1', [id])).rows[0];
  assert.equal(r.attempts, 1);
  assert.match(r.last_error, /503/);
  assert(new Date(r.next_attempt_at) > new Date());
});
test('withdrawal and cancellation notify the rescuer rather than the acting adopter', async () => {
  const app = await as(other, () =>
    action({
      action: 'apply',
      cat_id: catId(5),
      answers: ['We would like to offer a home.', 'We have a safe and comfortable room.'],
    }),
  );
  await as(other, () => action({ action: 'withdraw', id: app.id }));
  let messages = (
    await sql(
      "select recipient_id,payload from email_outbox where entity_id=$1 and kind='status'",
      [app.id],
    )
  ).rows;
  assert.equal(messages.length, 1);
  assert.equal(messages[0].recipient_id, rescuerIds[0]);
  assert.equal(messages[0].payload.status, 'withdrawn');
  assert.equal(messages[0].payload.cat_name, seedCats[5].name);
  const a = (
    await sql("select * from applications where status='approved' and cat_id=$1", [catId(6)])
  ).rows[0];
  const count = Number(
    (await sql("select count(*) n from email_outbox where entity_id=$1 and kind='status'", [a.id]))
      .rows[0].n,
  );
  await as(other, () =>
    action({
      action: 'cancel_adoption',
      id: a.id,
      reason: 'Our circumstances changed before handover.',
    }),
  );
  messages = (
    await sql(
      "select recipient_id,payload from email_outbox where entity_id=$1 and kind='status' order by created_at",
      [a.id],
    )
  ).rows;
  assert.equal(messages.length, count + 1);
  assert.equal(messages.at(-1).recipient_id, rescuerIds[1]);
  assert.equal(messages.at(-1).payload.status, 'cancelled');
});
test('workspace omits message history, selected threads paginate by stable timestamp/id cursors', async () => {
  await sql(
    "insert into messages(application_id,sender_id,text,created_at) select $1,$2,'History '||n,now()-interval '1 day' from generate_series(1,123)n",
    [appId, demoAdopter],
  );
  await as(demoAdmin, async () => {
    const w = (await sql('select qitta_workspace() d')).rows[0].d;
    assert(w.apps.every((a) => a.messages.length === 0));
    const selected = (await sql('select qitta_application($1) d', [appId])).rows[0].d.application;
    assert.equal(selected.messages.length, 50);
    assert.equal(selected.has_older_messages, true);
    let page = selected,
      ids = new Set();
    while (true) {
      for (const m of page.messages) {
        assert(!ids.has(m.id));
        ids.add(m.id);
      }
      if (!page.has_older_messages) break;
      const first = page.messages[0];
      page = (await sql('select qitta_messages($1,$2,$3) d', [appId, first.created_at, first.id]))
        .rows[0].d;
      assert(page.messages.length <= 50);
    }
    assert(ids.size >= 123);
  });
  await as(other, () => assert.rejects(sql('select qitta_messages($1)', [appId]), /securityError/));
});
test('personal export contains complete own chats and contracts without exporting other applicants', async () => {
  await as(demoAdopter, async () => {
    const d = (await sql('select qitta_export() d')).rows[0].d;
    assert(d.applications.every((a) => a.adopter_id === demoAdopter));
    assert(d.applications.find((a) => a.id === appId).messages.length >= 123);
    assert(d.agreements.some((g) => g.application_id === appId));
    assert(d.sent_messages.every((m) => m.sender_id === demoAdopter));
  });
  await as(other, async () => {
    const d = (await sql('select qitta_export() d')).rows[0].d;
    assert(!d.applications.some((a) => a.id === appId));
    assert(!d.agreements.some((g) => g.application_id === appId));
  });
  await as(rescuerIds[0], async () => {
    const d = (await sql('select qitta_export() d')).rows[0].d;
    assert(d.agreements.some((g) => g.application_id === appId));
    assert(d.cats.every((c) => c.rescuer_id === rescuerIds[0]));
  });
});
test('public browse avoids adopted archive, while a direct adopted cat page still resolves', async () => {
  await sql("update cats set status='adopted' where id=$1", [catId(8)]);
  const feed = (await sql('select browse_cats() d')).rows[0].d;
  assert(!feed.cats.some((c) => c.id === catId(8)));
  assert((await sql('select qitta_public_cat($1) c', [catId(8)])).rows[0].c);
  await sql("update cats set status='available' where id=$1", [catId(8)]);
});
test('last active admin cannot delete themselves', async () => {
  await assert.rejects(sql('select prepare_account_deletion($1)', [demoAdmin]), /lastAdmin/);
  assert.equal(
    (await sql('select deleted_at from profiles where id=$1', [demoAdmin])).rows[0].deleted_at,
    null,
  );
});
test('contact masking preserves DD-MM-YYYY dates and still strips formatted mobile numbers', async () => {
  const r = (
    await sql(
      "select mask_contact('Meet on 05-11-2026, 05/11/2026 or 05 11 2026. Call 050-123-4567 or +971 50 123 4567.') t",
    )
  ).rows[0].t;
  assert.equal(
    (await sql("select mask_contact('05-11-2026 05-12-2026') t")).rows[0].t,
    '05-11-2026 05-12-2026',
  );
  assert(r.includes('05-11-2026'));
  assert(r.includes('05/11/2026'));
  assert(r.includes('05 11 2026'));
  assert(!r.includes('123'));
});
test('account removal preserves the other participant’s signed agreement and blocks stale JWT access', async () => {
  await sql(
    "update applications set contact_shared=true,contact_text='Old rescuer 0501234567 old@example.com' where id=$1",
    [appId],
  );
  await sql('select prepare_account_deletion($1)', [rescuerIds[0]]);
  assert.equal(
    (await sql('select contact_text from applications where id=$1', [appId])).rows[0].contact_text,
    null,
  );
  assert.equal(
    (await sql('select contact_shared from applications where id=$1', [appId])).rows[0]
      .contact_shared,
    false,
  );
  await sql('delete from auth.users where id=$1', [rescuerIds[0]]);
  assert.equal(
    (await sql('select count(*)::int n from agreements where application_id=$1', [appId])).rows[0]
      .n,
    1,
  );
  await as(demoAdopter, async () =>
    assert.equal(
      (await sql('select * from agreements where application_id=$1', [appId])).rows.length,
      1,
    ),
  );
  await as(rescuerIds[0], async () => {
    assert.equal((await sql('select can_access_app($1) ok', [appId])).rows[0].ok, false);
    await assert.rejects(sql('select qitta_workspace()'), /securityError/);
  });
  assert(
    !(await sql('select browse_cats() d')).rows[0].d.rescuers.some((r) => r.id === rescuerIds[0]),
  );
});
