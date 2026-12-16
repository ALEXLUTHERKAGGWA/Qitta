-- Qitta v1. Run as the database owner in a fresh Supabase project.
create extension if not exists pgcrypto;
create type public.app_role as enum ('adopter','rescuer','admin');
create type public.cat_status as enum ('draft','in_review','available','reserved','adopted','paused','coming_soon');
create table public.profiles(id uuid primary key references auth.users on delete cascade,role public.app_role not null default 'adopter',full_name text not null default '',adult boolean not null default false,consent_at timestamptz,locale text not null default 'en' check(locale in ('en','ar')),created_at timestamptz not null default now());
create table public.adopter_profiles(id uuid primary key references public.profiles on delete cascade,data jsonb not null,updated_at timestamptz not null default now());
create table public.rescuers(id uuid primary key references public.profiles on delete cascade,name text not null,name_ar text default '',kind text not null check(kind in ('individual','group')),emirates text[] not null,instagram text default '',website text default '',clinic text not null,whatsapp text default '',whatsapp_public boolean not null default false,status text not null default 'pending' check(status in ('pending','approved','rejected')),approved_by uuid references public.profiles on delete set null,approved_at timestamptz,created_at timestamptz not null default now());
create table public.settings(id boolean primary key default true check(id),data jsonb not null default '{"min_age_weeks":16,"health_valid_days":30,"recheck_days":183,"fee_cap":750,"application_cap":3,"coming_soon":false,"waiting_days":60}'::jsonb);
insert into public.settings(id) values(true);
create table public.content(key text primary key,en text not null,ar text not null,updated_at timestamptz not null default now());
create table public.cats(id uuid primary key default gen_random_uuid(),rescuer_id uuid not null references public.rescuers on delete cascade,status public.cat_status not null default 'draft',data jsonb not null,created_at timestamptz not null default now(),published_at timestamptz,adopted_at timestamptz);
create table public.health_records(cat_id uuid primary key references public.cats on delete cascade,data jsonb not null,verified_at timestamptz,verified_by uuid references public.profiles on delete set null);
create table public.applications(id uuid primary key default gen_random_uuid(),cat_id uuid not null references public.cats on delete cascade,adopter_id uuid not null references public.profiles on delete cascade,status text not null default 'pending' check(status in ('pending','reviewing','approved','declined','withdrawn','completed')),profile jsonb not null,answers jsonb not null,created_at timestamptz not null default now(),updated_at timestamptz not null default now(),declined_at timestamptz,completed_at timestamptz,scheduled_at timestamptz,meeting_kind text,contact_shared boolean not null default false,contact_text text,note text);
create unique index one_active_application_per_cat on public.applications(cat_id,adopter_id) where status not in ('withdrawn','declined');
create unique index one_approved_home on public.applications(cat_id) where status in ('approved','completed');
create table public.messages(id uuid primary key default gen_random_uuid(),application_id uuid not null references public.applications on delete cascade,sender_id uuid not null references public.profiles on delete cascade,text text not null check(length(text) between 1 and 2000),created_at timestamptz not null default now());
create table public.agreements(id uuid primary key default gen_random_uuid(),application_id uuid not null unique references public.applications on delete cascade,typed_name text not null,consent boolean not null check(consent),signed_at timestamptz not null default now(),version integer not null default 1,locale text not null check(locale in ('en','ar')),clauses jsonb not null,cat_snapshot jsonb not null,spay_by date,document_path text,document_sha256 text);
create table public.checkins(id uuid primary key default gen_random_uuid(),application_id uuid not null references public.applications on delete cascade,body text not null check(length(body) between 10 and 5000),photo text,public boolean not null default false,created_at timestamptz not null default now());
create table public.reminders(id uuid primary key default gen_random_uuid(),recipient_id uuid not null references public.profiles on delete cascade,application_id uuid references public.applications on delete cascade,cat_id uuid references public.cats on delete cascade,kind text not null,due_at timestamptz not null,done_at timestamptz,unique(application_id,kind,due_at));
create table public.reports(id uuid primary key default gen_random_uuid(),reporter_id uuid references public.profiles on delete cascade,target_id uuid,target_type text not null check(target_type in ('cat','rescuer','application','user')),reason text not null check(length(reason) between 3 and 5000),resolved boolean not null default false,created_at timestamptz not null default now());
create table public.saved_cats(user_id uuid references public.profiles on delete cascade,cat_id uuid references public.cats on delete cascade,primary key(user_id,cat_id));
create table public.audit_log(id bigint generated always as identity primary key,actor uuid references public.profiles on delete set null,action text not null,entity_id text,created_at timestamptz not null default now());
create table public.email_outbox(id uuid primary key default gen_random_uuid(),recipient_id uuid not null references public.profiles on delete cascade,kind text not null,entity_id uuid,payload jsonb not null default '{}',created_at timestamptz not null default now(),sent_at timestamptz,lease_until timestamptz,attempts int not null default 0,last_error text);
create table public.rate_buckets(user_id uuid not null,kind text not null,bucket timestamptz not null,count int not null,primary key(user_id,kind,bucket));
create index cats_browse on public.cats(status,created_at);
create index cats_owner on public.cats(rescuer_id);
create index apps_adopter on public.applications(adopter_id,status);
create index apps_cat on public.applications(cat_id);
create index messages_app on public.messages(application_id,created_at);
create index outbox_pending on public.email_outbox(created_at) where sent_at is null;
create index reminders_due on public.reminders(due_at) where done_at is null;

create function public.is_admin() returns boolean language sql stable security definer set search_path=public as $$select exists(select 1 from profiles where id=auth.uid() and role='admin')$$;
create function public.owns_cat(cid uuid) returns boolean language sql stable security definer set search_path=public as $$select exists(select 1 from cats where id=cid and rescuer_id=auth.uid())$$;
create function public.can_access_app(aid uuid) returns boolean language sql stable security definer set search_path=public as $$select exists(select 1 from applications a join cats c on c.id=a.cat_id where a.id=aid and (a.adopter_id=auth.uid() or c.rescuer_id=auth.uid() or is_admin()))$$;
create function public.is_public_cat(cid uuid) returns boolean language sql stable security definer set search_path=public as $$select exists(select 1 from cats where id=cid and (status in ('available','reserved','adopted') or (status='coming_soon' and (select (data->>'coming_soon')::boolean from settings))))$$;
create function public.handle_signup() returns trigger language plpgsql security definer set search_path=public as $$begin
 insert into profiles(id,full_name,adult,consent_at,locale) values(new.id,left(coalesce(new.raw_user_meta_data->>'full_name',new.raw_user_meta_data->>'name',''),150),coalesce((new.raw_user_meta_data->>'adult')::boolean,false),case when new.raw_user_meta_data->>'consent_at' is not null then now() else null end,case when new.raw_user_meta_data->>'locale'='ar' then 'ar' else 'en' end);return new;end$$;
create trigger on_qitta_signup after insert on auth.users for each row execute function public.handle_signup();

-- No client has arbitrary writes. All mutations go through authenticated, validated RPCs.
do $$declare tn text;begin foreach tn in array array['profiles','adopter_profiles','rescuers','settings','content','cats','health_records','applications','messages','agreements','checkins','reminders','reports','saved_cats','audit_log','email_outbox','rate_buckets'] loop execute format('alter table public.%I enable row level security',tn);execute format('revoke all on public.%I from anon,authenticated',tn);end loop;end$$;
grant select on public.profiles,public.adopter_profiles,public.rescuers,public.cats,public.health_records,public.applications,public.messages,public.agreements,public.checkins,public.reminders,public.reports,public.saved_cats,public.audit_log to authenticated;
grant select on public.settings,public.content to anon,authenticated;
create policy own_profile on public.profiles for select to authenticated using(id=auth.uid() or is_admin());
create policy own_adopter_profile on public.adopter_profiles for select to authenticated using(id=auth.uid() or is_admin());
create policy own_rescuer on public.rescuers for select to authenticated using(id=auth.uid() or is_admin());
create policy public_settings on public.settings for select using(true);
create policy public_content on public.content for select using(true);
create policy owner_cat on public.cats for select to authenticated using(rescuer_id=auth.uid() or is_admin());
create policy private_health on public.health_records for select to authenticated using(owns_cat(cat_id) or is_admin());
create policy participant_application on public.applications for select to authenticated using(can_access_app(id));
create policy participant_messages on public.messages for select to authenticated using(can_access_app(application_id));
create policy participant_agreement on public.agreements for select to authenticated using(can_access_app(application_id));
create policy participant_checkin on public.checkins for select to authenticated using(can_access_app(application_id));
create policy own_reminder on public.reminders for select to authenticated using(recipient_id=auth.uid() or is_admin());
create policy own_report on public.reports for select to authenticated using(reporter_id=auth.uid() or is_admin());
create policy own_saved on public.saved_cats for select to authenticated using(user_id=auth.uid());
create policy admin_audit on public.audit_log for select to authenticated using(is_admin());

create function public.consume_rate(kind_name text,max_count int,minutes int default 60) returns void language plpgsql security definer set search_path=public as $$declare n int; b timestamptz;begin
 if auth.uid() is null then raise exception 'securityError';end if;
 b=to_timestamp(floor(extract(epoch from now())/(minutes*60))*(minutes*60));
 insert into rate_buckets values(auth.uid(),kind_name,b,1) on conflict(user_id,kind,bucket) do update set count=rate_buckets.count+1 returning count into n;
 if n>max_count then raise exception 'rateLimit';end if;end$$;

create function public.health_errors(cid uuid,publish_check boolean default true) returns text[] language plpgsql stable security definer set search_path=public as $$declare c cats;h jsonb;s jsonb;err text[]='{}';d date=(now() at time zone 'Asia/Dubai')::date;begin
 select * into c from cats where id=cid;select data into h from health_records where cat_id=cid;select data into s from settings;
 if c.id is null or h is null then return array['documents'];end if;
 if nullif(c.data->>'dob','') is null or (c.data->>'dob')::date>d-((s->>'min_age_weeks')::int*7) then err=array_append(err,'age');end if;
 if jsonb_array_length(coalesce(h->'fvrcp_dates','[]'))<2 or exists(select 1 from jsonb_array_elements_text(h->'fvrcp_dates') v where nullif(v,'') is null or v::date>d) or nullif(h->>'rabies_date','') is null or (h->>'rabies_date')::date>d or nullif(h->>'booster_due','') is null or (h->>'booster_due')::date<d then err=array_append(err,'vaccines');end if;
 if coalesce(h->>'microchip','')!~'^\d{15}$' or nullif(h->>'chip_date','') is null or (h->>'chip_date')::date>d then err=array_append(err,'microchip');end if;
 if not coalesce((h->>'neutered')::boolean,false) and not(coalesce((h->>'exception_signed')::boolean,false) and nullif(h->>'spay_by','') is not null and (h->>'spay_by')::date>=d) then err=array_append(err,'neutered');end if;
 if coalesce(h->>'fiv','unknown') not in ('negative','positive') or coalesce(h->>'felv','unknown') not in ('negative','positive') or nullif(h->>'tested_at','') is null or (h->>'tested_at')::date>d then err=array_append(err,'tested');end if;
 if nullif(h->>'dewormed_at','') is null or nullif(h->>'flea_at','') is null or (h->>'dewormed_at')::date>d or (h->>'flea_at')::date>d then err=array_append(err,'parasites');end if;
 if nullif(h->>'checked_at','') is null or nullif(h->>'vet','') is null or (h->>'checked_at')::date>d or (h->>'checked_at')::date<d-(case when publish_check then (s->>'health_valid_days')::int else (s->>'recheck_days')::int end) then err=array_append(err,'check');end if;
 if nullif(h->>'passport_path','') is null or nullif(h->>'certificate_path','') is null then err=array_append(err,'documents');end if;
 if jsonb_array_length(coalesce(c.data->'photos','[]')) not between 3 and 8 or exists(select 1 from jsonb_array_elements(c.data->'photos') p where coalesce(p->>'alt_en','')='' and coalesce(p->>'alt_ar','')='') then err=array_append(err,'photos');end if;
 if coalesce((c.data->>'fee')::numeric,0)<0 or coalesce((c.data->>'fee')::numeric,0)>(s->>'fee_cap')::numeric then err=array_append(err,'fee');end if;
 return err;end$$;

-- Read-only public projection deliberately removes chip number and private file paths.
create function public.browse_cats() returns jsonb language sql stable security definer set search_path=public as $$select jsonb_build_object(
 'cats',coalesce((select jsonb_agg(c.data||jsonb_build_object('id',c.id,'rescuer_id',c.rescuer_id,'status',c.status,'created_at',c.created_at,'health',(h.data-'microchip'-'passport_path'-'certificate_path')||jsonb_build_object('verified_at',h.verified_at)) order by c.created_at desc) from cats c join health_records h on h.cat_id=c.id where is_public_cat(c.id) and (c.status='adopted' or c.status='coming_soon' or (cardinality(health_errors(c.id,false))=0 and h.verified_at is not null))),'[]'),
 'rescuers',coalesce((select jsonb_agg(jsonb_build_object('id',r.id,'name',r.name,'name_ar',r.name_ar,'kind',r.kind,'emirates',r.emirates,'instagram',r.instagram,'website',r.website,'status',r.status,'whatsapp_public',r.whatsapp_public,'whatsapp',case when r.whatsapp_public then r.whatsapp else '' end)) from rescuers r where r.status='approved'),'[]'),
 'settings',(select data from settings),'content',coalesce((select jsonb_object_agg(key,jsonb_build_object('en',en,'ar',ar)) from content),'{}'),
 'happy_tails',coalesce((select jsonb_agg(jsonb_build_object('id',k.id,'cat_id',a.cat_id,'body',k.body,'photo',k.photo,'created_at',k.created_at)) from checkins k join applications a on a.id=k.application_id where k.public and a.status='completed'),'[]'))$$;

create function public.audit_mutation() returns trigger language plpgsql security definer set search_path=public as $$begin insert into audit_log(actor,action,entity_id) values(case when exists(select 1 from profiles where id=auth.uid()) then auth.uid() else null end,TG_TABLE_NAME||':'||TG_OP,coalesce(to_jsonb(new)->>'id',to_jsonb(new)->>'cat_id',to_jsonb(old)->>'id'));return coalesce(new,old);end$$;
do $$declare tn text;begin foreach tn in array array['profiles','rescuers','cats','health_records','applications','agreements','settings','content','reports'] loop execute format('create trigger audit_%I after insert or update or delete on public.%I for each row execute function public.audit_mutation()',tn,tn);end loop;end$$;

-- A status cannot be published by direct SQL from a lower privilege connection.
create function public.enforce_cat_gate() returns trigger language plpgsql security definer set search_path=public as $$begin
 if new.status in ('available','reserved') and (TG_OP='INSERT' or new.status is distinct from old.status) then
 if cardinality(health_errors(new.id,false))>0 or not exists(select 1 from health_records where cat_id=new.id and verified_at is not null) then raise exception 'gateFailed';end if;end if;
 return new;end$$;
create trigger enforce_gate before update on public.cats for each row execute function public.enforce_cat_gate();

create function public.application_event() returns trigger language plpgsql security definer set search_path=public as $$declare rid uuid;begin
 select rescuer_id into rid from cats where id=new.cat_id;
 if TG_OP='INSERT' then insert into email_outbox(recipient_id,kind,entity_id) values(rid,'application',new.id),(new.adopter_id,'application_received',new.id);
 elsif new.status is distinct from old.status then insert into email_outbox(recipient_id,kind,entity_id,payload) values(new.adopter_id,'status',new.id,jsonb_build_object('status',new.status));end if;
 return new;end$$;
create trigger app_notifications after insert or update on public.applications for each row execute function public.application_event();

create function public.qitta_workspace() returns jsonb language plpgsql stable security definer set search_path=public as $$declare uid uuid=auth.uid();result jsonb;begin
 if uid is null then raise exception 'securityError';end if;
 result=browse_cats();
 return result||jsonb_build_object(
 'cats',coalesce((select jsonb_agg(item) from(select c.data||jsonb_build_object('id',c.id,'rescuer_id',c.rescuer_id,'status',c.status,'created_at',c.created_at,'health',h.data||jsonb_build_object('verified_at',h.verified_at)) item from cats c join health_records h on h.cat_id=c.id where c.rescuer_id=uid or is_admin() union all select item from jsonb_array_elements(result->'cats') item where not exists(select 1 from cats c where c.id=(item->>'id')::uuid and(c.rescuer_id=uid or is_admin())))q),'[]'),
 'rescuers',coalesce((select jsonb_agg(item) from (select to_jsonb(r) item from rescuers r where r.id=uid or is_admin() union all select item from jsonb_array_elements(result->'rescuers') item where (item->>'id')::uuid!=uid and not is_admin())q),'[]'),
 'profile',(select data from adopter_profiles where id=uid),
 'apps',coalesce((select jsonb_agg(to_jsonb(a)||jsonb_build_object('messages',coalesce((select jsonb_agg(to_jsonb(m) order by m.created_at) from messages m where m.application_id=a.id),'[]'),'agreement',(select jsonb_build_object('name',g.typed_name,'at',g.signed_at,'version',g.version,'clauses',g.clauses,'cats',g.cat_snapshot,'spay_by',g.spay_by) from agreements g where g.application_id=a.id))) from applications a where can_access_app(a.id)),'[]'),
 'saved',coalesce((select jsonb_agg(cat_id) from saved_cats where user_id=uid),'[]'),
 'reports',coalesce((select jsonb_agg(to_jsonb(r)) from reports r where is_admin()),'[]'),
 'audit',coalesce((select jsonb_agg(jsonb_build_object('at',q.created_at,'action',q.action,'actor',q.actor)) from(select * from audit_log where is_admin() order by id desc limit 100)q),'[]'),
 'checkins',coalesce((select jsonb_agg(to_jsonb(k)) from checkins k where can_access_app(k.application_id)),'[]'),
 'reminders',coalesce((select jsonb_agg(to_jsonb(r)) from reminders r where r.recipient_id=uid and r.done_at is null),'[]'));
 end$$;

create function public.qitta_action(p jsonb) returns jsonb language plpgsql security definer set search_path=public as $$declare
 uid uuid=auth.uid();role_name app_role;op text=p->>'action';v_id uuid;cid uuid;target cats;app applications;prof jsonb;h jsonb;d jsonb;r jsonb;s jsonb;result jsonb='{}';pair uuid;status_name text;body text;clauses jsonb;checked date=(now() at time zone 'Asia/Dubai')::date;
 begin
 if uid is null then raise exception 'securityError';end if;select role into role_name from profiles where id=uid;select data into s from settings;
 perform consume_rate('actions',120,1);
 if op in ('set_settings','set_content','publish','approve_rescuer','resolve','pause_listing') and role_name!='admin' then raise exception 'securityError';end if;
 if op='save_profile' then
 prof=p->'profile';if coalesce((prof->>'adult')::boolean,false)=false or coalesce((prof->>'consent')::boolean,false)=false or coalesce((prof->>'netted')::boolean,false)=false or coalesce((prof->>'pets_allowed')::boolean,false)=false or length(coalesce(prof->>'relocation_plan',''))<20 or length(coalesce(prof->>'experience',''))<10 or prof->>'emirate' not in ('dubai','abu_dhabi','sharjah','ajman','ras_al_khaimah','fujairah','umm_al_quwain') or length(coalesce(prof->>'full_name',''))<2 or coalesce((prof->>'hours_alone')::int,-1) not between 0 and 24 then raise exception 'profileIncomplete';end if;
 insert into adopter_profiles values(uid,prof,now()) on conflict(id) do update set data=excluded.data,updated_at=now();update profiles set adult=true,consent_at=coalesce(consent_at,now()),full_name=prof->>'full_name' where id=uid;
 elsif op='consent' then
 if not coalesce((p->>'adult')::boolean,false) or not coalesce((p->>'consent')::boolean,false) then raise exception 'required';end if;update profiles set adult=true,consent_at=now() where id=uid;
 elsif op='save_cat' then
 cid=(p->>'id')::uuid;if not is_public_cat(cid) then raise exception 'securityError';end if;
 if exists(select 1 from saved_cats where user_id=uid and cat_id=cid) then delete from saved_cats where user_id=uid and cat_id=cid;else insert into saved_cats values(uid,cid);end if;
 elsif op='save_rescuer' then
 perform consume_rate('rescuers',5,60);r=p->'rescuer';if length(coalesce(r->>'name',''))<2 or length(coalesce(r->>'clinic',''))<3 or jsonb_array_length(coalesce(r->'emirates','[]'))<1 then raise exception 'required';end if;
 if coalesce(r->>'whatsapp','')!='' and r->>'whatsapp'!~'^\+9715\d{8}$' then raise exception 'phoneError';end if;
 if (coalesce(r->>'instagram','')!='' and r->>'instagram'!~'^https://') or(coalesce(r->>'website','')!='' and r->>'website'!~'^https://') then raise exception 'required';end if;
 insert into rescuers(id,name,name_ar,kind,emirates,instagram,website,clinic,whatsapp,whatsapp_public) values(uid,r->>'name',r->>'name_ar',r->>'kind',array(select jsonb_array_elements_text(r->'emirates')),r->>'instagram',r->>'website',r->>'clinic',r->>'whatsapp',coalesce((r->>'whatsapp_public')::boolean,false)) on conflict(id) do update set name=excluded.name,name_ar=excluded.name_ar,kind=excluded.kind,emirates=excluded.emirates,instagram=excluded.instagram,website=excluded.website,clinic=excluded.clinic,whatsapp=excluded.whatsapp,whatsapp_public=excluded.whatsapp_public,status='pending',approved_at=null;
 elsif op='save_listing' then
 perform consume_rate('listings',15,60);if not exists(select 1 from rescuers where id=uid and status='approved') then raise exception 'securityError';end if;
 d=p->'cat';cid=(d->>'id')::uuid;h=(d->'health')-'verified_at'-'verified_by';d=(select jsonb_object_agg(key,value) from jsonb_each(d) where key=any(array['name','name_ar','dob','estimated','sex','colour','type','emirate','area','tags','story_en','story_ar','medical_en','medical_ar','fee','photos','video_url','bonded_id','ready_from']));
 if exists(select 1 from cats where id=cid and rescuer_id!=uid) then raise exception 'securityError';end if;
 if exists(select 1 from cats where id=cid and status in ('reserved','adopted')) then raise exception 'securityError';end if;
 if length(coalesce(d->>'name',''))<1 or(length(coalesce(d->>'story_en',''))<1 and length(coalesce(d->>'story_ar',''))<1) or d->>'emirate' not in ('dubai','abu_dhabi','sharjah','ajman','ras_al_khaimah','fujairah','umm_al_quwain') or length(coalesce(d->>'area',''))>100 then raise exception 'required';end if;
 if jsonb_array_length(coalesce(d->'photos','[]'))>8 or coalesce((d->>'fee')::numeric,0) not between 0 and (s->>'fee_cap')::numeric then raise exception 'fee';end if;
 if exists(select 1 from jsonb_array_elements(coalesce(d->'photos','[]')) f where f->>'url'!~'^https://' or(coalesce(f->>'alt_en','')='' and coalesce(f->>'alt_ar','')='')) then raise exception 'photos';end if;
 foreach body in array array[h->>'passport_path',h->>'certificate_path'] loop if coalesce(body,'')!='' and body not like uid::text||'/'||cid::text||'/%' then raise exception 'documents';end if;end loop;
 pair=nullif(d->>'bonded_id','')::uuid;
 if exists(select 1 from cats old join applications a on(a.cat_id=old.id or a.cat_id=nullif(old.data->>'bonded_id','')::uuid) where old.id=cid and a.status in ('approved','completed') and coalesce(old.data->>'bonded_id','') is distinct from coalesce(d->>'bonded_id','')) then raise exception 'securityError';end if;
 if pair is not null and(pair=cid or not exists(select 1 from cats where id=pair and rescuer_id=uid and status not in ('reserved','adopted') and (nullif(data->>'bonded_id','') is null or data->>'bonded_id'=cid::text))) then raise exception 'securityError';end if;
 -- Remove old reciprocal bond, then atomically establish the new one.
 update cats set data=data-'bonded_id',status=case when status='available' then 'paused'::cat_status else status end where rescuer_id=uid and data->>'bonded_id'=cid::text and id is distinct from pair;
 insert into cats(id,rescuer_id,status,data) values(cid,uid,'draft',d) on conflict(id) do update set data=excluded.data,status='draft';
 insert into health_records values(cid,h,null,null) on conflict(cat_id) do update set data=excluded.data,verified_at=null,verified_by=null;
 if pair is not null then update cats set data=jsonb_set(data,'{bonded_id}',to_jsonb(cid::text)) where id=pair;end if;
 if coalesce((p->>'review')::boolean,false) then if cardinality(health_errors(cid,true))>0 and not((s->>'coming_soon')::boolean and nullif(d->>'ready_from','') is not null and(d->>'ready_from')::date>=checked and jsonb_array_length(d->'photos') between 3 and 8) then raise exception 'gateFailed';end if;update cats set status='in_review' where id=cid;end if;
 if (coalesce(d->>'story_en','')||' '||coalesce(d->>'story_ar',''))~*'(for\s+sale|breeder|deposit|للبيع|عربون)' then insert into reports(reporter_id,target_id,target_type,reason) values(uid,cid,'cat','Auto flag');end if;
 result=jsonb_build_object('id',cid);
 elsif op='publish' then
 cid=(p->>'id')::uuid;select * into target from cats where id=cid for update;
 if target.id is null or target.status not in ('in_review','paused','coming_soon') or not coalesce((p->>'reviewed')::boolean,false) or not exists(select 1 from rescuers where id=target.rescuer_id and status='approved') then raise exception 'securityError';end if;
 select data into h from health_records where cat_id=cid;
 if not exists(select 1 from storage.objects where bucket_id='vet-documents' and name=h->>'passport_path') or not exists(select 1 from storage.objects where bucket_id='vet-documents' and name=h->>'certificate_path') then raise exception 'documents';end if;
 if cardinality(health_errors(cid,true))>0 then raise exception 'gateFailed';end if;
 update health_records set verified_at=now(),verified_by=uid where cat_id=cid;update cats set status=case when exists(select 1 from applications a where a.status='approved' and (a.cat_id=cid or a.cat_id=nullif(target.data->>'bonded_id','')::uuid)) then 'reserved'::cat_status else 'available'::cat_status end,published_at=coalesce(published_at,now()) where id=cid;
 insert into email_outbox(recipient_id,kind,entity_id) values(target.rescuer_id,'listing_live',cid);
 elsif op='coming_soon' then
 if role_name!='admin' or not(s->>'coming_soon')::boolean then raise exception 'securityError';end if;
 cid=(p->>'id')::uuid;select * into target from cats where id=cid for update;
 if target.status!='in_review' or nullif(target.data->>'ready_from','') is null or(target.data->>'ready_from')::date<checked or jsonb_array_length(target.data->'photos')<3 or not exists(select 1 from rescuers where id=target.rescuer_id and status='approved') then raise exception 'required';end if;
 update cats set status='coming_soon' where id=cid;
 elsif op='pause_listing' then
 cid=(p->>'id')::uuid;update cats set status='paused' where id=cid and status!='adopted';
 elsif op='approve_rescuer' then
 v_id=(p->>'id')::uuid;update rescuers set status=case when(p->>'approve')::boolean then 'approved' else 'rejected' end,approved_by=uid,approved_at=now() where id=v_id;
 if(p->>'approve')::boolean then update profiles set role='rescuer' where id=v_id and role!='admin';end if;
 insert into email_outbox(recipient_id,kind,entity_id) values(v_id,'rescuer_review',v_id);
 elsif op='apply' then
 perform consume_rate('applications',6,60);perform pg_advisory_xact_lock(hashtextextended(uid::text,0));
 if role_name!='adopter' or not exists(select 1 from auth.users where id=uid and phone~'^\+9715\d{8}$' and phone_confirmed_at is not null and email_confirmed_at is not null) or not exists(select 1 from profiles where id=uid and adult and consent_at is not null) then raise exception 'securityError';end if;
 select data into prof from adopter_profiles where id=uid;if prof is null then raise exception 'saveProfileFirst';end if;
 if(select count(*) from applications where adopter_id=uid and status in ('pending','reviewing','approved'))>=(s->>'application_cap')::int then raise exception 'applicationCap';end if;
 cid=(p->>'cat_id')::uuid;select * into target from cats where id=cid for update;
 if exists(select 1 from applications where cat_id=any(array_remove(array[cid,nullif(target.data->>'bonded_id','')::uuid],null)) and status in ('approved','completed')) then raise exception 'securityError';end if;
 if target.id is null or target.rescuer_id=uid or target.status not in ('available','coming_soon') or (target.status='coming_soon' and not(s->>'coming_soon')::boolean) then raise exception 'securityError';end if;
 pair=nullif(target.data->>'bonded_id','')::uuid;if pair is not null and not exists(select 1 from cats where id=pair and status in ('available','coming_soon') and data->>'bonded_id'=cid::text and rescuer_id=target.rescuer_id) then raise exception 'securityError';end if;
 if exists(select 1 from applications where adopter_id=uid and cat_id=any(array_remove(array[cid,pair],null)) and status not in ('declined','withdrawn')) then raise exception 'duplicate';end if;
 if jsonb_array_length(p->'answers') not between 2 and 3 or exists(select 1 from jsonb_array_elements_text(p->'answers') x where length(x)<10 or length(x)>2000) then raise exception 'required';end if;
 insert into applications(cat_id,adopter_id,profile,answers) values(cid,uid,prof,p->'answers') returning id into v_id;result=jsonb_build_object('id',v_id);
 elsif op in ('message','change_application','withdraw','schedule','share_contact','agreement','handover','checkin') then
 v_id=(p->>'id')::uuid;select * into app from applications where id=v_id;
 if app.id is null or not can_access_app(v_id) then raise exception 'securityError';end if;
 -- Lock both cats in UUID order so bonded reservations cannot race or deadlock.
 select * into target from cats where id=app.cat_id;pair=nullif(target.data->>'bonded_id','')::uuid;
 perform 1 from cats where id=any(array_remove(array[app.cat_id,pair],null)) order by id for update;
 select * into target from cats where id=app.cat_id;
 select * into app from applications where id=v_id for update;
 if op in ('change_application','schedule','share_contact','handover') and target.rescuer_id!=uid and role_name!='admin' then raise exception 'securityError';end if;
 if op='message' then
 perform consume_rate('messages',30,1);if app.status in ('declined','withdrawn') then raise exception 'securityError';end if;body=trim(p->>'text');
 if not app.contact_shared then body=regexp_replace(body,'[^\s@]+@[^\s@]+\.[^\s@]+','[•••]','g');body=regexp_replace(body,'(\+?971|00971|05)[0-9 ()-]{7,17}','[•••]','g');end if;
 insert into messages(application_id,sender_id,text) values(v_id,uid,body);
 if body~*'(for\s+sale|breeder|deposit|للبيع|عربون)' then insert into reports(reporter_id,target_id,target_type,reason) values(uid,v_id,'application','Auto flag');end if;
 elsif op='change_application' then
 if app.status not in ('pending','reviewing') then raise exception 'securityError';end if;status_name=p->>'status';if status_name not in ('reviewing','approved','declined') then raise exception 'securityError';end if;
 if status_name='approved' then
 if target.status not in ('available','coming_soon') or exists(select 1 from applications where cat_id=any(array_remove(array[target.id,pair],null)) and id!=v_id and status in ('approved','completed')) then raise exception 'securityError';end if;
 if target.status='coming_soon' and not(s->>'coming_soon')::boolean then raise exception 'securityError';end if;
 if pair is not null and not exists(select 1 from cats where id=pair and status in ('available','coming_soon') and data->>'bonded_id'=target.id::text) then raise exception 'securityError';end if;
 update cats set status='reserved' where id=any(array_remove(array[target.id,pair],null)) and status='available';
 update applications set status='declined',declined_at=now(),updated_at=now(),note=case when(select locale from profiles where id=applications.adopter_id)='ar' then 'شكراً لاهتمامك. تم حجز القطة لبيت آخر. نأمل أن تجد رفيقك قريباً.' else 'Thank you for caring. This cat is now reserved for another home. Your companion is still out there.' end where cat_id=any(array_remove(array[target.id,pair],null)) and id!=v_id and status in ('pending','reviewing');end if;
 update applications set status=status_name,note=left(p->>'note',2000),declined_at=case when status_name='declined' then now() else null end,updated_at=now() where id=v_id;
 elsif op='withdraw' then
 if app.adopter_id!=uid or app.status not in ('pending','reviewing') then raise exception 'securityError';end if;update applications set status='withdrawn',updated_at=now() where id=v_id;
 elsif op='schedule' then
 if (p->>'time')::timestamptz<now() or p->>'kind' not in ('meet','home') or app.status not in ('pending','reviewing','approved') then raise exception 'required';end if;
 update applications set scheduled_at=(p->>'time')::timestamptz,meeting_kind=p->>'kind',updated_at=now() where id=v_id;
 insert into email_outbox(recipient_id,kind,entity_id,payload) values(app.adopter_id,'meeting',v_id,jsonb_build_object('at',p->>'time'));
 elsif op='share_contact' then
 if length(coalesce(p->>'contact',''))<3 or length(p->>'contact')>500 then raise exception 'required';end if;update applications set contact_shared=true,contact_text=p->>'contact' where id=v_id;
 elsif op='agreement' then
 if app.adopter_id!=uid or app.status!='approved' or length(trim(coalesce(p->>'name','')))<4 or not coalesce((p->>'consent')::boolean,false) then raise exception 'securityError';end if;
 -- Fixed server-owned text: clients cannot replace agreement clauses.
 if p->>'locale'='ar' then clauses='["سأبقي القطة داخل البيت مع نوافذ آمنة وشرفة محمية بالكامل عند استخدامها.","لن أتخلى عن القطة أو أطلقها في الخارج.","سأعيد القطة إلى المنقذ إذا تعذر الاحتفاظ بها أو انتقلت دونها.","سأحافظ على لقاح السعار والجرعات المعززة والرعاية البيطرية.","سأنقل الشريحة وأسجل القطة باسمي لدى البلدية المختصة.","لن أجري عملية نزع المخالب.","أوافق على المتابعة في اليوم الثالث والأسبوع الثاني والشهر الثالث.","سأنجز التعقيم المؤجل بيطرياً قبل الموعد المسجل."]'::jsonb;
 else clauses='["I will keep this cat indoors, with secure window screens and a fully netted balcony if used.","I will never abandon this cat or release them outdoors.","If I cannot keep this cat or relocate without them, I will return them to the rescuer.","I will keep rabies vaccinations and all boosters current and provide appropriate veterinary care.","I will transfer the microchip and register the cat in my name with the relevant municipality.","I will never declaw this cat.","I agree to follow-up check-ins on day 3, week 2 and month 3.","I will complete any vet-authorised spay / neuter exception by the recorded date."]'::jsonb;end if;
 select data into h from health_records where cat_id=target.id;
 insert into agreements(application_id,typed_name,consent,locale,clauses,cat_snapshot,spay_by) values(v_id,trim(p->>'name'),true,case when p->>'locale'='ar' then 'ar' else 'en' end,clauses,(select jsonb_agg(jsonb_build_object('id',c.id,'name',c.data->>'name','name_ar',c.data->>'name_ar','dob',c.data->>'dob','spay_by',h.data->>'spay_by')) from cats c join health_records h on h.cat_id=c.id where c.id=any(array_remove(array[target.id,pair],null))),nullif(h->>'spay_by','')::date) returning id into cid;
 insert into email_outbox(recipient_id,kind,entity_id) values(app.adopter_id,'agreement',v_id),(target.rescuer_id,'agreement',v_id);result=jsonb_build_object('id',v_id);
 elsif op='handover' then
 if target.status!='reserved' or app.status!='approved' or not exists(select 1 from agreements where application_id=v_id) or cardinality(health_errors(target.id,false))>0 or not exists(select 1 from health_records where cat_id=target.id and verified_at is not null) then raise exception 'gateFailed';end if;
 if pair is not null and(not exists(select 1 from cats where id=pair and status='reserved') or cardinality(health_errors(pair,false))>0 or not exists(select 1 from health_records where cat_id=pair and verified_at is not null)) then raise exception 'gateFailed';end if;
 update cats set status='adopted',adopted_at=now() where id=any(array_remove(array[target.id,pair],null));update applications set status='completed',completed_at=now(),updated_at=now() where id=v_id;
 insert into reminders(recipient_id,application_id,cat_id,kind,due_at) values(app.adopter_id,v_id,target.id,'annual_care',now()+interval '1 year');
 insert into reminders(recipient_id,application_id,cat_id,kind,due_at) select app.adopter_id,v_id,target.id,v.kind,now()+v.days*interval '1 day' from(values('day3',3),('week2',14),('month3',90))v(kind,days);
 insert into reminders(recipient_id,application_id,cat_id,kind,due_at) select app.adopter_id,v_id,c.id,'booster',(h.data->>'booster_due')::date-interval '14 days' from cats c join health_records h on h.cat_id=c.id where c.id=any(array_remove(array[target.id,pair],null));
 elsif op='checkin' then
 if app.adopter_id!=uid or app.status!='completed' then raise exception 'securityError';end if;body=p->>'body';
 if nullif(p->>'photo','') is not null and p->>'photo' not like uid::text||'/'||v_id::text||'/%' then raise exception 'photos';end if;
 insert into checkins(application_id,body,photo,public) values(v_id,body,p->>'photo',coalesce((p->>'public')::boolean,false));
 update reminders set done_at=now() where application_id=v_id and due_at<=now() and kind in ('day3','week2','month3');
 end if;
 elsif op='report' then
 perform consume_rate('reports',10,60);insert into reports(reporter_id,target_id,target_type,reason) values(uid,nullif(p->>'target_id','')::uuid,p->>'target_type',p->>'reason');
 elsif op='resolve' then update reports set resolved=true where id=(p->>'id')::uuid;
 elsif op='set_settings' then
 d=p->'settings';if (d->>'min_age_weeks')::int not between 16 and 52 or(d->>'health_valid_days')::int not between 1 and 30 or(d->>'recheck_days')::int not between 1 and 183 or(d->>'application_cap')::int not between 1 and 10 or(d->>'fee_cap')::numeric not between 0 and 5000 or(d->>'waiting_days')::int not between 1 and 365 or not(d ?& array['min_age_weeks','health_valid_days','recheck_days','application_cap','fee_cap','waiting_days','coming_soon']) then raise exception 'required';end if;update settings set data=d;
 elsif op='set_content' then
 if p->>'key' not in ('proof','uae','dubai','abu_dhabi','sharjah','ajman','ras_al_khaimah','fujairah','umm_al_quwain') or length(coalesce(p->>'en',''))<1 or length(coalesce(p->>'ar',''))<1 then raise exception 'required';end if;
 insert into content values(p->>'key',left(p->>'en',20000),left(p->>'ar',20000),now()) on conflict(key) do update set en=excluded.en,ar=excluded.ar,updated_at=now();
 else raise exception 'securityError';end if;
 return result;end$$;

-- Daily lifecycle maintenance. Invoke from the protected cron route, never from the browser.
create function public.run_maintenance() returns jsonb language plpgsql security definer set search_path=public as $$declare row record;today date=(now() at time zone 'Asia/Dubai')::date;paused int=0;purged int=0;begin
 for row in select c.id,c.rescuer_id from cats c join health_records h on h.cat_id=c.id where c.status in ('available','reserved') and cardinality(health_errors(c.id,false))>0 for update of c loop
 update cats set status='paused' where id=row.id;insert into email_outbox(recipient_id,kind,entity_id) values(row.rescuer_id,'health_update',row.id);paused=paused+1;end loop;
 -- Prompt a re-check before its expiry, and warn of boosters before auto-pausing.
 insert into email_outbox(recipient_id,kind,entity_id) select c.rescuer_id,'health_reminder',c.id from cats c join health_records h on h.cat_id=c.id where c.status in ('available','reserved') and ((h.data->>'booster_due')::date=today+14 or (h.data->>'checked_at')::date=today-((select(data->>'recheck_days')::int from settings)-14)) and not exists(select 1 from email_outbox e where e.entity_id=c.id and e.kind='health_reminder' and e.created_at>now()-interval '1 day');
 for row in select * from reminders where due_at<=now() and done_at is null for update skip locked loop
 insert into email_outbox(recipient_id,kind,entity_id,payload) values(row.recipient_id,'reminder',row.application_id,jsonb_build_object('kind',row.kind,'cat_id',row.cat_id));update reminders set done_at=now() where id=row.id;
 if row.kind='annual_care' then insert into reminders(recipient_id,application_id,cat_id,kind,due_at) values(row.recipient_id,row.application_id,row.cat_id,'annual_care',row.due_at+interval '1 year') on conflict do nothing;end if;end loop;
 delete from applications where status='declined' and declined_at<now()-interval '6 months';get diagnostics purged=row_count;
 delete from rate_buckets where bucket<now()-interval '2 days';
 return jsonb_build_object('paused',paused,'declined_purged',purged);end$$;

create function public.claim_email_batch(batch_size integer default 40) returns setof public.email_outbox language sql security definer set search_path=public as $$update email_outbox set lease_until=now()+interval '5 minutes',attempts=attempts+1 where id in(select id from email_outbox where sent_at is null and(lease_until is null or lease_until<now()) and attempts<10 order by created_at limit greatest(1,least(batch_size,40)) for update skip locked) returning *$$;

-- Storage: public scrubbed cat media; strictly private vet files and agreement/check-in files.
insert into storage.buckets(id,name,public,file_size_limit,allowed_mime_types) values
 ('cat-media','cat-media',true,4194304,array['image/webp','video/mp4']),
 ('vet-documents','vet-documents',false,10485760,array['application/pdf','image/jpeg','image/png']),
 ('agreements','agreements',false,5242880,array['application/pdf']),
 ('checkins','checkins',false,5242880,array['image/webp']) on conflict(id) do nothing;
create policy upload_vet_files on storage.objects for insert to authenticated with check(bucket_id='vet-documents' and(storage.foldername(name))[1]=auth.uid()::text and exists(select 1 from rescuers where id=auth.uid() and status='approved'));
create policy read_vet_files on storage.objects for select to authenticated using(bucket_id='vet-documents' and((storage.foldername(name))[1]=auth.uid()::text or is_admin()));
-- Do not allow overwriting verified vet records: each revision uses a new immutable filename.
create policy agreement_participants on storage.objects for select to authenticated using(bucket_id='agreements' and exists(select 1 from agreements g where g.document_path=name and can_access_app(g.application_id)));
create policy read_checkins on storage.objects for select to authenticated using(bucket_id='checkins' and exists(select 1 from checkins k where k.photo=name and can_access_app(k.application_id)));

-- Realtime respects SELECT RLS. No public channels expose applicant data.
alter table public.messages replica identity full;
alter table public.applications replica identity full;
alter publication supabase_realtime add table public.messages,public.applications;

-- Functions default to PUBLIC EXECUTE in Postgres; explicitly remove that implicit grant.
revoke all on all functions in schema public from public,anon,authenticated;
grant execute on function public.is_admin(),public.owns_cat(uuid),public.can_access_app(uuid),public.is_public_cat(uuid) to authenticated;
grant execute on function public.browse_cats() to anon,authenticated;
grant execute on function public.qitta_workspace(),public.qitta_action(jsonb) to authenticated;
grant execute on function public.run_maintenance(),public.claim_email_batch(integer) to service_role;
grant all on all tables in schema public to service_role;
grant all on all sequences in schema public to service_role;
