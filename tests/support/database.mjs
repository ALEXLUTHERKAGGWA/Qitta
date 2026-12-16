import { supabaseDefaultGrants } from './default-grants.mjs';
import { PGlite } from '@electric-sql/pglite';
import { readdir, readFile } from 'node:fs/promises';
import {
  seedCats,
  seedRescuers,
  demoAdopter,
  demoAdmin,
  catId,
  rescuerIds,
} from '../../lib/seed.ts';
export async function fixture({ historical = false } = {}) {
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
  async function setup() {
    await db.exec(
      `create role anon;create role authenticated;create role service_role bypassrls;create schema auth;create schema storage;create table auth.users(id uuid primary key,raw_user_meta_data jsonb default '{}',phone text,phone_confirmed_at timestamptz,email_confirmed_at timestamptz);create function auth.uid() returns uuid language sql stable as $$select nullif(current_setting('request.jwt.claim.sub',true),'')::uuid$$;grant usage on schema auth,storage to authenticated,anon,service_role;grant execute on function auth.uid() to authenticated,anon,service_role;create table storage.buckets(id text primary key,name text,public boolean,file_size_limit bigint,allowed_mime_types text[]);create table storage.objects(id uuid default gen_random_uuid(),bucket_id text,name text,primary key(bucket_id,name));alter table storage.objects enable row level security;create function storage.foldername(text) returns text[] language sql immutable as $$select string_to_array($1,'/')$$;create publication supabase_realtime;`,
    );
    await supabaseDefaultGrants(db);
    const folder = new URL(
      historical ? '../../supabase/upgrade/history/' : '../../supabase/migrations/',
      import.meta.url,
    );
    for (const file of (await readdir(folder)).filter((name) => name.endsWith('.sql')).sort()) {
      const migration = await readFile(new URL(file, folder), 'utf8');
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
  }
  await setup();
  return { db, sql, as, action, other };
}
