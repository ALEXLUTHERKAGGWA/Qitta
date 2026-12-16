import { writeFile } from 'node:fs/promises';
import { seedCats, seedRescuers, demoAdmin, rescuerIds } from '../lib/seed.ts';
const quote = (x) => "'" + String(x).replaceAll("'", "''") + "'";
let s = `-- DEVELOPMENT ONLY. Fictional data. No real vet documents or usable passwords.\n-- The hosted no-key demo uses lib/seed.ts instead. Never run this against real adoption data.\nbegin;\n`;
for (const [i, id] of [...rescuerIds, demoAdmin].entries()) {
  const email = i === 3 ? 'admin@qitta.example' : `rescuer${i + 1}@qitta.example`;
  s += `insert into auth.users(id,instance_id,aud,role,email,encrypted_password,email_confirmed_at,raw_app_meta_data,raw_user_meta_data,created_at,updated_at) values(${quote(id)},'00000000-0000-0000-0000-000000000000','authenticated','authenticated',${quote(email)},null,now(),'{"provider":"email","providers":["email"]}',${quote(JSON.stringify({ full_name: i === 3 ? 'Qitta Sample Admin' : seedRescuers[i].name, adult: true, consent_at: new Date().toISOString() }))}::jsonb,now(),now()) on conflict(id) do nothing;\nupdate public.profiles set role=${quote(i === 3 ? 'admin' : 'rescuer')} where id=${quote(id)};\n`;
}
for (const r of seedRescuers)
  s += `insert into public.rescuers(id,name,name_ar,kind,emirates,instagram,website,clinic,status) values(${quote(r.id)},${quote(r.name)},${quote(r.name_ar)},${quote(r.kind)},ARRAY[${r.emirates.map(quote).join(',')}],${quote(r.instagram)},${quote(r.website)},${quote(r.clinic)},'approved') on conflict(id) do nothing;\n`;
for (const c of seedCats) {
  const { health, ...data } = c;
  const h = { ...health };
  delete h.verified_at;
  s += `insert into public.cats(id,rescuer_id,status,data,created_at) values(${quote(c.id)},${quote(c.rescuer_id)},'in_review',${quote(JSON.stringify(data))}::jsonb,current_date-interval '${Math.floor((Date.now() - new Date(c.created_at)) / 86400000)} days') on conflict(id) do nothing;\ninsert into public.health_records(cat_id,data) values(${quote(c.id)},${quote(JSON.stringify(h))}::jsonb) on conflict(cat_id) do nothing;\n`;
}
s += 'commit;\n';
await writeFile(new URL('../supabase/seed.sql', import.meta.url), s);
