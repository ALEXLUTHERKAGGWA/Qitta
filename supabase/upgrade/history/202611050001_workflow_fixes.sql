-- Follow-up workflow fixes. Apply after 202611040001_hardening.sql.
-- Keep already deployed migrations immutable.
begin;
alter table public.reminders drop constraint reminders_application_id_kind_due_at_key;
alter table public.reminders add constraint reminder_per_cat unique(application_id,cat_id,kind,due_at);
alter table public.agreements add column rescuer_snapshot jsonb not null default '{}';
alter table public.agreements add column fee_snapshot numeric;
create index cats_active_feed on public.cats(created_at desc) where status in ('available','reserved','coming_soon');
create index messages_thread_cursor on public.messages(application_id,created_at desc,id desc);

-- Preserve calendar dates while masking complete UAE mobile numbers.
create or replace function public.mask_contact(value text) returns text language sql immutable set search_path=public as $$select regexp_replace(regexp_replace(value,'[^\s@]+@[^\s@]+\.[^\s@]+','[•••]','g'),'(?<![0-9])(?![0-9]{2}[ /-][0-9]{2}[ /-][0-9]{4}(?![0-9]))((\+?971|00971)[ ()-]*5([ ()-]*[0-9]){8}|05([ ()-]*[0-9]){8})(?![0-9])','[•••]','g')$$;

-- Internal projections never grant access by themselves. Public reads and workspace
-- membership decide whether a caller may receive this projection.
create or replace function public.cat_projection(cid uuid,private_health boolean default false) returns jsonb language sql stable security definer set search_path=public as $$select c.data||jsonb_build_object('id',c.id,'rescuer_id',c.rescuer_id,'status',c.status,'created_at',c.created_at,'health',(case when private_health then h.data else h.data-'microchip'-'passport_path'-'certificate_path' end)||jsonb_build_object('verified_at',h.verified_at)) from cats c join health_records h on h.cat_id=c.id where c.id=cid$$;
create or replace function public.qitta_public_cat(cid uuid) returns jsonb language sql stable security definer set search_path=public as $$select cat_projection(c.id,false) from cats c join health_records h on h.cat_id=c.id where c.id=cid and exists(select 1 from rescuers r join profiles p on p.id=r.id where r.id=c.rescuer_id and r.status='approved' and p.deleted_at is null) and is_public_cat(c.id) and case when c.status in ('adopted','coming_soon') then true when c.status in ('available','reserved') then cardinality(health_errors(c.id,false))=0 and h.verified_at is not null else false end$$;


create or replace function public.browse_cats() returns jsonb language sql stable security definer set search_path=public as $$select jsonb_build_object(
 'cats',coalesce((select jsonb_agg(cat_projection(c.id,false) order by c.created_at desc) from cats c join health_records h on h.cat_id=c.id where c.status in ('available','reserved','coming_soon') and exists(select 1 from rescuers r join profiles p on p.id=r.id where r.id=c.rescuer_id and r.status='approved' and p.deleted_at is null) and is_public_cat(c.id) and case when c.status='coming_soon' then true when c.status in ('available','reserved') then cardinality(health_errors(c.id,false))=0 and h.verified_at is not null else false end),'[]'),
 'rescuers',coalesce((select jsonb_agg(jsonb_build_object('id',r.id,'name',r.name,'name_ar',r.name_ar,'kind',r.kind,'emirates',r.emirates,'instagram',r.instagram,'website',r.website,'status',r.status,'whatsapp_public',r.whatsapp_public,'whatsapp',case when r.whatsapp_public then r.whatsapp else '' end)) from rescuers r where r.status='approved' and exists(select 1 from profiles where id=r.id and deleted_at is null)),'[]'),
 'settings',(select data from settings),'content',coalesce((select jsonb_object_agg(key,jsonb_build_object('en',en,'ar',ar)) from content),'{}'),
 'happy_tails',coalesce((select jsonb_agg(jsonb_build_object('id',k.id,'cat_id',a.cat_id,'body',k.body,'photo',k.photo,'created_at',k.created_at)) from checkins k join applications a on a.id=k.application_id where k.public and k.publication_requested and k.moderation_status='approved' and a.status='completed'),'[]'))$$;

create or replace function public.qitta_action(p jsonb) returns jsonb language plpgsql security definer set search_path=public as $$declare
 uid uuid=auth.uid();role_name app_role;op text=p->>'action';v_id uuid;cid uuid;target cats;app applications;prof jsonb;h jsonb;d jsonb;r jsonb;s jsonb;result jsonb='{}';pair uuid;status_name text;body text;clauses jsonb;keep_live boolean=false;old_data jsonb;checked date=(now() at time zone 'Asia/Dubai')::date;
 begin
 if uid is null then raise exception 'securityError';end if;select role into role_name from profiles where id=uid and deleted_at is null;if not found then raise exception 'securityError';end if;select data into s from settings;
 perform consume_rate('actions',120,1);
 if op in ('set_settings','set_content','publish','approve_rescuer','resolve','pause_listing') and role_name is distinct from 'admin' then raise exception 'securityError';end if;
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
 insert into rescuers(id,name,name_ar,kind,emirates,instagram,website,clinic,whatsapp,whatsapp_public) values(uid,r->>'name',r->>'name_ar',r->>'kind',array(select jsonb_array_elements_text(r->'emirates')),r->>'instagram',r->>'website',r->>'clinic',r->>'whatsapp',coalesce((r->>'whatsapp_public')::boolean,false)) on conflict(id) do update set name=excluded.name,name_ar=excluded.name_ar,kind=excluded.kind,emirates=excluded.emirates,instagram=excluded.instagram,website=excluded.website,clinic=excluded.clinic,whatsapp=excluded.whatsapp,whatsapp_public=excluded.whatsapp_public,status=case when rescuers.status='approved' then 'approved' else 'pending' end;
 elsif op='save_listing' then
 perform consume_rate('listings',15,60);if not exists(select 1 from rescuers where id=uid and status='approved') then raise exception 'securityError';end if;
 d=p->'cat';cid=(d->>'id')::uuid;h=(d->'health')-'verified_at'-'verified_by';d=(select jsonb_object_agg(key,value) from jsonb_each(d) where key=any(array['name','name_ar','dob','estimated','sex','colour','type','emirate','area','tags','story_en','story_ar','medical_en','medical_ar','fee','photos','video_url','bonded_id','ready_from']));
 if exists(select 1 from cats where id=cid and rescuer_id!=uid) then raise exception 'securityError';end if;
 select * into target from cats where id=cid for update;
 if target.id is not null then
 select jsonb_object_agg(key,value) into old_data from jsonb_each(target.data) where key=any(array['name','name_ar','dob','estimated','sex','colour','type','emirate','area','tags','story_en','story_ar','medical_en','medical_ar','fee','photos','video_url','bonded_id','ready_from']);
 keep_live=target.status in ('available','reserved') and exists(select 1 from health_records hr where hr.cat_id=cid and hr.verified_at is not null and hr.data=h) and (old_data-array['name','name_ar','story_en','story_ar'])=(d-array['name','name_ar','story_en','story_ar']) and not((coalesce(d->>'name','')||' '||coalesce(d->>'name_ar','')||' '||coalesce(d->>'story_en','')||' '||coalesce(d->>'story_ar',''))~*'(for\s+sale|breeder|deposit|للبيع|عربون)');
 if target.status='adopted' or(target.status='reserved' and not keep_live) then raise exception 'securityError';end if;
 end if;
 if length(coalesce(d->>'name',''))<1 or(length(coalesce(d->>'story_en',''))<1 and length(coalesce(d->>'story_ar',''))<1) or d->>'emirate' not in ('dubai','abu_dhabi','sharjah','ajman','ras_al_khaimah','fujairah','umm_al_quwain') or length(coalesce(d->>'area',''))>100 then raise exception 'required';end if;
 if jsonb_array_length(coalesce(d->'photos','[]'))>8 or coalesce((d->>'fee')::numeric,0) not between 0 and (s->>'fee_cap')::numeric then raise exception 'fee';end if;
 if exists(select 1 from jsonb_array_elements(coalesce(d->'photos','[]')) f where not valid_cat_media_url(f->>'url',uid,cid,false) or(coalesce(f->>'alt_en','')='' and coalesce(f->>'alt_ar','')='')) then raise exception 'photos';end if;
 if nullif(d->>'video_url','') is not null and not valid_cat_media_url(d->>'video_url',uid,cid,true) then raise exception 'photos';end if;
 foreach body in array array[h->>'passport_path',h->>'certificate_path'] loop if coalesce(body,'')!='' and body not like uid::text||'/'||cid::text||'/%' then raise exception 'documents';end if;end loop;
 pair=nullif(d->>'bonded_id','')::uuid;
 if exists(select 1 from cats old join applications a on(a.cat_id=old.id or a.cat_id=nullif(old.data->>'bonded_id','')::uuid) where old.id=cid and a.status in ('approved','completed') and coalesce(old.data->>'bonded_id','') is distinct from coalesce(d->>'bonded_id','')) then raise exception 'securityError';end if;
 if not keep_live and pair is not null and(pair=cid or not exists(select 1 from cats where id=pair and rescuer_id=uid and status not in ('reserved','adopted') and (nullif(data->>'bonded_id','') is null or data->>'bonded_id'=cid::text))) then raise exception 'securityError';end if;
 if keep_live then update cats set data=d where id=cid;else
 -- Remove old reciprocal bond, then atomically establish the new one.
 update cats set data=data-'bonded_id',status=case when status='available' then 'paused'::cat_status else status end where rescuer_id=uid and data->>'bonded_id'=cid::text and id is distinct from pair;
 insert into cats(id,rescuer_id,status,data) values(cid,uid,'draft',d) on conflict(id) do update set data=excluded.data,status='draft';
 insert into health_records values(cid,h,null,null) on conflict(cat_id) do update set data=excluded.data,verified_at=null,verified_by=null;
 if pair is not null then update cats set data=jsonb_set(data,'{bonded_id}',to_jsonb(cid::text)) where id=pair;end if;
 if coalesce((p->>'review')::boolean,false) then if cardinality(health_errors(cid,true))>0 and not((s->>'coming_soon')::boolean and nullif(d->>'ready_from','') is not null and(d->>'ready_from')::date>=checked and jsonb_array_length(d->'photos') between 3 and 8) then raise exception 'gateFailed';end if;update cats set status='in_review' where id=cid;end if;
 end if;
 if (coalesce(d->>'name','')||' '||coalesce(d->>'name_ar','')||' '||coalesce(d->>'story_en','')||' '||coalesce(d->>'story_ar',''))~*'(for\s+sale|breeder|deposit|للبيع|عربون)' then insert into reports(reporter_id,target_id,target_type,reason) values(uid,cid,'cat','Auto flag');end if;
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
 if role_name is distinct from 'admin' or not(s->>'coming_soon')::boolean then raise exception 'securityError';end if;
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
 if role_name is distinct from 'adopter' or not exists(select 1 from auth.users where id=uid and phone~'^\+?9715\d{8}$' and phone_confirmed_at is not null and email_confirmed_at is not null) or not exists(select 1 from profiles where id=uid and adult and consent_at is not null) then raise exception 'securityError';end if;
 select data into prof from adopter_profiles where id=uid;if prof is null then raise exception 'saveProfileFirst';end if;
 if(select count(*) from applications where adopter_id=uid and status in ('pending','reviewing','approved'))>=(s->>'application_cap')::int then raise exception 'applicationCap';end if;
 cid=(p->>'cat_id')::uuid;select * into target from cats where id=cid for update;
 if exists(select 1 from applications where cat_id=any(array_remove(array[cid,nullif(target.data->>'bonded_id','')::uuid],null)) and status in ('approved','completed')) then raise exception 'securityError';end if;
 if target.id is null or target.rescuer_id=uid or not exists(select 1 from rescuers r join profiles pr on pr.id=r.id where r.id=target.rescuer_id and r.status='approved' and pr.deleted_at is null) or(target.status='available' and cardinality(health_errors(target.id,false))>0) or target.status not in ('available','coming_soon') or (target.status='coming_soon' and not(s->>'coming_soon')::boolean) then raise exception 'securityError';end if;
 pair=nullif(target.data->>'bonded_id','')::uuid;if pair is not null and not exists(select 1 from cats where id=pair and status in ('available','coming_soon') and data->>'bonded_id'=cid::text and rescuer_id=target.rescuer_id) then raise exception 'securityError';end if;
 if exists(select 1 from applications where adopter_id=uid and cat_id=any(array_remove(array[cid,pair],null)) and status not in ('declined','withdrawn','cancelled','returned')) then raise exception 'duplicate';end if;
 if jsonb_array_length(p->'answers') not between 2 and 3 or exists(select 1 from jsonb_array_elements_text(p->'answers') x where length(x)<10 or length(x)>2000) then raise exception 'required';end if;
 insert into applications(cat_id,adopter_id,profile,answers) values(cid,uid,prof,p->'answers') returning id into v_id;result=jsonb_build_object('id',v_id);
 elsif op in ('message','change_application','withdraw','schedule','share_contact','agreement','handover','checkin','cancel_adoption','return_cat') then
 v_id=(p->>'id')::uuid;select * into app from applications where id=v_id;
 if app.id is null or not can_access_app(v_id) then raise exception 'securityError';end if;
 -- Lock both cats in UUID order so bonded reservations cannot race or deadlock.
 select * into target from cats where id=app.cat_id;pair=nullif(target.data->>'bonded_id','')::uuid;
 perform 1 from cats where id=any(array_remove(array[app.cat_id,pair],null)) order by id for update;
 select * into target from cats where id=app.cat_id;
 select * into app from applications where id=v_id for update;
 if op in ('change_application','schedule','share_contact','handover','return_cat') and target.rescuer_id!=uid and role_name is distinct from 'admin' then raise exception 'securityError';end if;
 if op='cancel_adoption' then
 if app.status!='approved' then raise exception 'securityError';end if;
 update agreements set voided_at=now(),void_reason=left(coalesce(p->>'reason','Cancelled before handover'),2000) where application_id=v_id and voided_at is null;
 update applications set status='cancelled',closed_at=now(),updated_at=now(),note=left(p->>'reason',2000) where id=v_id;
 update cats c set status=case when exists(select 1 from rescuers where id=c.rescuer_id and status='approved') and cardinality(health_errors(c.id,false))=0 and exists(select 1 from health_records where cat_id=c.id and verified_at is not null) then 'available'::cat_status when c.status='coming_soon' then 'coming_soon'::cat_status else 'paused'::cat_status end where c.id=any(array_remove(array[target.id,pair],null));
 update reminders set done_at=now() where application_id=v_id and done_at is null;
 update email_outbox set cancelled_at=now() where entity_id=v_id and kind='agreement' and sent_at is null;
 elsif op='return_cat' then
 if app.status!='completed' or length(trim(coalesce(p->>'reason','')))<5 then raise exception 'required';end if;
 update applications set status='returned',returned_at=now(),closed_at=now(),updated_at=now(),note=left(p->>'reason',2000) where id=v_id;
 update agreements set ended_at=now() where application_id=v_id;
 update cats set status='paused',adopted_at=null where id=any(array_remove(array[target.id,pair],null));
 update health_records set verified_at=null,verified_by=null where cat_id=any(array_remove(array[target.id,pair],null));
 update reminders set done_at=now() where application_id=v_id and done_at is null;
 elsif op='message' then
 perform consume_rate('messages',30,1);if app.status in ('declined','withdrawn') then raise exception 'securityError';end if;body=trim(p->>'text');
 if not app.contact_shared then body=mask_contact(body);end if;
 insert into messages(application_id,sender_id,text) values(v_id,uid,body);
 if body~*'(for\s+sale|breeder|deposit|للبيع|عربون)' then insert into reports(reporter_id,target_id,target_type,reason) values(uid,v_id,'application','Auto flag');end if;
 elsif op='change_application' then
 if app.status not in ('pending','reviewing') then raise exception 'securityError';end if;status_name=p->>'status';if status_name not in ('reviewing','approved','declined') then raise exception 'securityError';end if;
 if status_name='approved' then
 if not exists(select 1 from rescuers r join profiles pr on pr.id=r.id where r.id=target.rescuer_id and r.status='approved' and pr.deleted_at is null) then raise exception 'securityError';end if;
 if target.status not in ('available','coming_soon') or exists(select 1 from applications where cat_id=any(array_remove(array[target.id,pair],null)) and id!=v_id and status in ('approved','completed')) then raise exception 'securityError';end if;
 if target.status='coming_soon' and not(s->>'coming_soon')::boolean then raise exception 'securityError';end if;
 if pair is not null and not exists(select 1 from cats where id=pair and status in ('available','coming_soon') and data->>'bonded_id'=target.id::text) then raise exception 'securityError';end if;
 update cats set status='reserved' where id=any(array_remove(array[target.id,pair],null)) and status='available';
 update applications set status='declined',declined_at=now(),updated_at=now(),note=case when(select locale from profiles where id=applications.adopter_id)='ar' then 'شكراً لاهتمامك. تم حجز القطة لبيت آخر. نأمل أن تجد رفيقك قريباً.' else 'Thank you for caring. This cat is now reserved for another home. Your companion is still out there.' end where cat_id=any(array_remove(array[target.id,pair],null)) and id!=v_id and status in ('pending','reviewing');end if;
 update applications set status=status_name,note=left(p->>'note',2000),declined_at=case when status_name='declined' then now() else null end,updated_at=now() where id=v_id;
 elsif op='withdraw' then
 if app.adopter_id!=uid or app.status not in ('pending','reviewing') then raise exception 'securityError';end if;update applications set status='withdrawn',closed_at=now(),updated_at=now() where id=v_id;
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
 insert into agreements(application_id,typed_name,consent,locale,clauses,cat_snapshot,spay_by,rescuer_snapshot,fee_snapshot) values(v_id,trim(p->>'name'),true,case when p->>'locale'='ar' then 'ar' else 'en' end,clauses,(select jsonb_agg(jsonb_build_object('id',c.id,'name',c.data->>'name','name_ar',c.data->>'name_ar','dob',c.data->>'dob','spay_by',h.data->>'spay_by','microchip',h.data->>'microchip','fee',coalesce((c.data->>'fee')::numeric,0)) order by c.id) from cats c join health_records h on h.cat_id=c.id where c.id=any(array_remove(array[target.id,pair],null))),nullif(h->>'spay_by','')::date,(select jsonb_build_object('id',r.id,'name',r.name,'name_ar',r.name_ar) from rescuers r where r.id=target.rescuer_id),(select sum(coalesce((c.data->>'fee')::numeric,0)) from cats c where c.id=any(array_remove(array[target.id,pair],null)))) returning id into cid;
 insert into email_outbox(recipient_id,kind,entity_id) values(app.adopter_id,'agreement',v_id),(target.rescuer_id,'agreement',v_id);result=jsonb_build_object('id',v_id);
 elsif op='handover' then
 if not exists(select 1 from rescuers r join profiles pr on pr.id=r.id where r.id=target.rescuer_id and r.status='approved' and pr.deleted_at is null) or target.status!='reserved' or app.status!='approved' or not exists(select 1 from agreements where application_id=v_id and voided_at is null and ended_at is null) or cardinality(health_errors(target.id,false))>0 or not exists(select 1 from health_records where cat_id=target.id and verified_at is not null) then raise exception 'gateFailed';end if;
 if pair is not null and(not exists(select 1 from cats where id=pair and status='reserved') or cardinality(health_errors(pair,false))>0 or not exists(select 1 from health_records where cat_id=pair and verified_at is not null)) then raise exception 'gateFailed';end if;
 update cats set status='adopted',adopted_at=now() where id=any(array_remove(array[target.id,pair],null));update applications set status='completed',completed_at=now(),updated_at=now() where id=v_id;
 insert into reminders(recipient_id,application_id,cat_id,kind,due_at) values(app.adopter_id,v_id,target.id,'annual_care',now()+interval '1 year');
 insert into reminders(recipient_id,application_id,cat_id,kind,due_at) select app.adopter_id,v_id,target.id,v.kind,now()+v.days*interval '1 day' from(values('day3',3),('week2',14),('month3',90))v(kind,days);
 insert into reminders(recipient_id,application_id,cat_id,kind,due_at) select app.adopter_id,v_id,c.id,'booster',(h.data->>'booster_due')::date-interval '14 days' from cats c join health_records h on h.cat_id=c.id where c.id=any(array_remove(array[target.id,pair],null));
 elsif op='checkin' then
 if app.adopter_id!=uid or app.status!='completed' then raise exception 'securityError';end if;body=p->>'body';
 if nullif(p->>'photo','') is not null and p->>'photo' not like uid::text||'/'||v_id::text||'/%' then raise exception 'photos';end if;
 insert into checkins(application_id,body,photo,public,publication_requested,moderation_status) values(v_id,body,p->>'photo',false,coalesce((p->>'public')::boolean,false),case when coalesce((p->>'public')::boolean,false) then 'pending' else 'private' end);
 update reminders set done_at=now() where application_id=v_id and due_at<=now() and kind in ('day3','week2','month3');
 end if;
 elsif op='report' then
 perform consume_rate('reports',10,60);insert into reports(reporter_id,target_id,target_type,reason) values(uid,nullif(p->>'target_id','')::uuid,p->>'target_type',p->>'reason');
 elsif op='moderate_tail' then
 if role_name is distinct from 'admin' then raise exception 'securityError';end if;
 update checkins set public=coalesce((p->>'approve')::boolean,false) and publication_requested,moderation_status=case when coalesce((p->>'approve')::boolean,false) then 'approved' else 'rejected' end where id=(p->>'id')::uuid;
 elsif op='unpublish_tail' then
 if not exists(select 1 from checkins k join applications a on a.id=k.application_id where k.id=(p->>'id')::uuid and (a.adopter_id=uid or role_name='admin')) then raise exception 'securityError';end if;
 update checkins set public=false,publication_requested=false,moderation_status='private' where id=(p->>'id')::uuid;
 elsif op='resolve' then update reports set resolved=true where id=(p->>'id')::uuid;
 elsif op='set_settings' then
 d=p->'settings';if (d->>'min_age_weeks')::int not between 16 and 52 or(d->>'health_valid_days')::int not between 1 and 30 or(d->>'recheck_days')::int not between 1 and 183 or(d->>'application_cap')::int not between 1 and 10 or(d->>'fee_cap')::numeric not between 0 and 5000 or(d->>'waiting_days')::int not between 1 and 365 or not(d ?& array['min_age_weeks','health_valid_days','recheck_days','application_cap','fee_cap','waiting_days','coming_soon']) then raise exception 'required';end if;update settings set data=d;
 elsif op='set_content' then
 if p->>'key' not in ('proof','uae','dubai','abu_dhabi','sharjah','ajman','ras_al_khaimah','fujairah','umm_al_quwain') or length(coalesce(p->>'en',''))<1 or length(coalesce(p->>'ar',''))<1 then raise exception 'required';end if;
 insert into content values(p->>'key',left(p->>'en',20000),left(p->>'ar',20000),now()) on conflict(key) do update set en=excluded.en,ar=excluded.ar,updated_at=now();
 else raise exception 'securityError';end if;
 return result;end$$;

create or replace function public.qitta_workspace() returns jsonb language plpgsql stable security definer set search_path=public as $$declare uid uuid=auth.uid();result jsonb;begin
 if uid is null or not exists(select 1 from profiles where id=uid and deleted_at is null) then raise exception 'securityError';end if;
 result=browse_cats();
 return result||jsonb_build_object(
 'cats',coalesce((select jsonb_agg(item) from(
 select cat_projection(c.id,c.rescuer_id=uid or is_admin()) item from cats c where c.rescuer_id=uid or is_admin() or exists(select 1 from applications a where a.adopter_id=uid and(c.id=a.cat_id or c.id=nullif((select data->>'bonded_id' from cats where id=a.cat_id),'')::uuid)) or exists(select 1 from saved_cats sc where sc.user_id=uid and sc.cat_id=c.id and qitta_public_cat(c.id) is not null)
 union all select item from jsonb_array_elements(result->'cats') item where not exists(select 1 from cats c where c.id=(item->>'id')::uuid and(c.rescuer_id=uid or is_admin() or exists(select 1 from applications a where a.adopter_id=uid and(c.id=a.cat_id or c.id=nullif((select data->>'bonded_id' from cats where id=a.cat_id),'')::uuid)) or exists(select 1 from saved_cats sc where sc.user_id=uid and sc.cat_id=c.id)))
 )q),'[]'),
 'rescuers',coalesce((select jsonb_agg(item) from (select to_jsonb(r) item from rescuers r where r.id=uid or is_admin() union all select item from jsonb_array_elements(result->'rescuers') item where (item->>'id')::uuid!=uid and not is_admin())q),'[]'),
 'profile',(select data from adopter_profiles where id=uid),
 'apps',coalesce((select jsonb_agg(to_jsonb(a)||jsonb_build_object('messages','[]'::jsonb,'agreement',(select jsonb_build_object('id',g.id,'voided_at',g.voided_at,'ended_at',g.ended_at,'name',g.typed_name,'at',g.signed_at,'version',g.version,'clauses',g.clauses,'cats',g.cat_snapshot,'spay_by',g.spay_by,'rescuer',g.rescuer_snapshot,'fee',g.fee_snapshot) from agreements g where g.application_id=a.id))) from applications a where can_access_app(a.id)),'[]'),
 'saved',coalesce((select jsonb_agg(cat_id) from saved_cats where user_id=uid),'[]'),
 'reports',coalesce((select jsonb_agg(to_jsonb(r)) from reports r where is_admin()),'[]'),
 'audit',coalesce((select jsonb_agg(jsonb_build_object('at',q.created_at,'action',q.action,'actor',q.actor)) from(select * from audit_log where is_admin() order by id desc limit 100)q),'[]'),
 'checkins',coalesce((select jsonb_agg(to_jsonb(k)) from checkins k where can_access_app(k.application_id)),'[]'),
 'reminders',coalesce((select jsonb_agg(to_jsonb(r)) from reminders r where r.recipient_id=uid and r.done_at is null),'[]'));
 end$$;

-- Thread history is fetched only when opened. Keyset cursors keep long chats bounded.
create or replace function public.qitta_messages(aid uuid,before_at timestamptz default null,before_id uuid default null) returns jsonb language plpgsql stable security definer set search_path=public as $$declare result jsonb;begin
 if not can_access_app(aid) then raise exception 'securityError';end if;
 with page as(select * from messages m where m.application_id=aid and (before_at is null or (m.created_at,m.id)<(before_at,coalesce(before_id,'ffffffff-ffff-ffff-ffff-ffffffffffff'::uuid))) order by m.created_at desc,m.id desc limit 51), visible as(select * from page order by created_at desc,id desc limit 50)
 select jsonb_build_object('messages',coalesce((select jsonb_agg(to_jsonb(v) order by created_at,id) from visible v),'[]'),'has_older_messages',(select count(*)>50 from page)) into result;return result;end$$;


create or replace function public.qitta_application(aid uuid) returns jsonb language plpgsql stable security definer set search_path=public as $$declare result jsonb;begin
 if not can_access_app(aid) then raise exception 'securityError';end if;
 select to_jsonb(a)||jsonb_build_object('messages',(qitta_messages(aid)->'messages'),'has_older_messages',(qitta_messages(aid)->'has_older_messages'),'agreement',(select jsonb_build_object('id',g.id,'name',g.typed_name,'at',g.signed_at,'version',g.version,'clauses',g.clauses,'cats',g.cat_snapshot,'spay_by',g.spay_by,'voided_at',g.voided_at,'ended_at',g.ended_at,'rescuer',g.rescuer_snapshot,'fee',g.fee_snapshot) from agreements g where g.application_id=a.id)) into result from applications a where a.id=aid;
 return jsonb_build_object('application',result,'cats',(select jsonb_agg(cat_projection(c.id,c.rescuer_id=auth.uid() or is_admin())) from cats c where c.id=(result->>'cat_id')::uuid or c.id=nullif((select data->>'bonded_id' from cats where id=(result->>'cat_id')::uuid),'')::uuid),'cat_statuses',(select jsonb_agg(jsonb_build_object('id',c.id,'status',c.status)) from cats c join applications a on a.id=aid where c.id=a.cat_id or c.id=nullif((select data->>'bonded_id' from cats where id=a.cat_id),'' )::uuid));end$$;

create or replace function public.notify_admin_queue() returns trigger language plpgsql security definer set search_path=public as $$declare kind text;item jsonb=to_jsonb(new);begin
 if TG_TABLE_NAME='rescuers' then if new.status!='pending' or(TG_OP='UPDATE' and old.status='pending') then return new;end if;kind='admin_rescuer';
 elsif TG_TABLE_NAME='cats' then if new.status!='in_review' or(TG_OP='UPDATE' and old.status='in_review') then return new;end if;kind='admin_listing';
 elsif TG_TABLE_NAME='checkins' then if not new.publication_requested or new.moderation_status!='pending' then return new;end if;kind='admin_tail';
 else kind='admin_report';end if;
 insert into email_outbox(recipient_id,kind,entity_id,payload) select id,kind,(item->>'id')::uuid,jsonb_build_object('queue',kind,'name',coalesce(item->>'name',item->'data'->>'name'),'reason',item->>'reason') from profiles where role='admin' and deleted_at is null;
 return new;end$$;

create or replace function public.application_event() returns trigger language plpgsql security definer set search_path=public as $$declare rid uuid;begin
 select rescuer_id into rid from cats where id=new.cat_id;
 if TG_OP='INSERT' then insert into email_outbox(recipient_id,kind,entity_id) values(rid,'application',new.id),(new.adopter_id,'application_received',new.id);
 elsif new.status is distinct from old.status then
 if new.status in ('withdrawn','cancelled') and auth.uid()=new.adopter_id then
 insert into email_outbox(recipient_id,kind,entity_id,payload) values(rid,'status',new.id,jsonb_build_object('status',new.status,'actor_role','adopter'));
 else
 insert into email_outbox(recipient_id,kind,entity_id,payload) values(new.adopter_id,'status',new.id,jsonb_build_object('status',new.status,'actor_role',case when auth.uid()=rid then 'rescuer' else 'admin' end));
 if new.status in ('withdrawn','cancelled') and auth.uid() is distinct from rid then insert into email_outbox(recipient_id,kind,entity_id,payload) values(rid,'status',new.id,jsonb_build_object('status',new.status,'actor_role','admin'));end if;
 end if;end if;
 return new;end$$;

create or replace function public.prepare_account_deletion(actor_id uuid) returns jsonb language plpgsql security definer set search_path=public as $$declare row record;paths jsonb;begin
 perform pg_advisory_xact_lock(hashtextextended('qitta-admin-membership',0));
 if exists(select 1 from profiles where id=actor_id and role='admin' and deleted_at is null) and not exists(select 1 from profiles where id!=actor_id and role='admin' and deleted_at is null) then raise exception 'lastAdmin';end if;
 if not exists(select 1 from profiles where id=actor_id) then raise exception 'securityError';end if;if exists(select 1 from profiles where id=actor_id and deleted_at is not null) then return '{}'::jsonb;end if;
 for row in select a.id,a.status,a.adopter_id from applications a join cats c on c.id=a.cat_id where a.status in ('pending','reviewing','approved') and(a.adopter_id=actor_id or c.rescuer_id=actor_id) loop
 if row.status='approved' then perform qitta_action_as(actor_id,jsonb_build_object('action','cancel_adoption','id',row.id,'reason','Account closed before handover'));
 else update applications set status=case when row.adopter_id=actor_id then 'withdrawn' else 'cancelled' end,closed_at=now(),updated_at=now() where id=row.id;end if;end loop;
 select jsonb_build_object('checkins',coalesce((select jsonb_agg(k.photo) from checkins k join applications a on a.id=k.application_id where a.adopter_id=actor_id and nullif(k.photo,'') is not null),'[]')) into paths;
 update checkins set public=false,publication_requested=false,moderation_status='private',photo=null,body='[account deleted]' where application_id in(select id from applications where adopter_id=actor_id);
 delete from adopter_profiles where id=actor_id;delete from saved_cats where user_id=actor_id;
 delete from email_outbox where recipient_id=actor_id;update reminders set done_at=now() where recipient_id=actor_id and done_at is null;
 update reports set reporter_id=null where reporter_id=actor_id;
 update cats set status='paused' where rescuer_id=actor_id and status!='adopted';
 update rescuers set status='rejected',name='[account deleted]',name_ar='',instagram='',website='',whatsapp='',whatsapp_public=false where id=actor_id;
 update applications set contact_shared=false,contact_text=null where cat_id in(select id from cats where rescuer_id=actor_id);
 update applications set profile=jsonb_build_object('full_name','[account deleted]','emirate',profile->>'emirate','area','','housing','','floor',0,'netted',true,'pets_allowed',true,'other_pets','','kids','','hours_alone',0,'experience','','relocation_plan','','adult',true,'consent',false),answers='[]' where adopter_id=actor_id;
 update messages set text='[account deleted]' where sender_id=actor_id;
 update profiles set deleted_at=now(),full_name='[account deleted]',adult=false,consent_at=null where id=actor_id;
 return paths;end$$;

-- Explicit personal-data exports include full own history even though routine
-- workspace reads intentionally omit chat bodies.
create or replace function public.qitta_export() returns jsonb language plpgsql stable security definer set search_path=public as $$declare uid uuid=auth.uid();begin
 if uid is null or not exists(select 1 from profiles where id=uid and deleted_at is null) then raise exception 'securityError';end if;
 return jsonb_build_object(
 'account',(select to_jsonb(p) from profiles p where p.id=uid),
 'profile',(select data from adopter_profiles where id=uid),
 'rescuer',coalesce((select jsonb_agg(to_jsonb(r)) from rescuers r where r.id=uid),'[]'),
 'cats',coalesce((select jsonb_agg(cat_projection(c.id,true)) from cats c where c.rescuer_id=uid),'[]'),
 'applications',coalesce((select jsonb_agg(to_jsonb(a)||jsonb_build_object('messages',coalesce((select jsonb_agg(to_jsonb(m) order by m.created_at,m.id) from messages m where m.application_id=a.id),'[]'))) from applications a where a.adopter_id=uid),'[]'),
 'agreements',coalesce((select jsonb_agg(to_jsonb(g)) from agreements g join applications a on a.id=g.application_id join cats c on c.id=a.cat_id where a.adopter_id=uid or c.rescuer_id=uid),'[]'),
 'sent_messages',coalesce((select jsonb_agg(to_jsonb(m) order by m.created_at,m.id) from messages m where m.sender_id=uid),'[]'),
 'checkins',coalesce((select jsonb_agg(to_jsonb(k)) from checkins k join applications a on a.id=k.application_id where a.adopter_id=uid),'[]'),
 'saved',coalesce((select jsonb_agg(cat_id) from saved_cats where user_id=uid),'[]'));
 end$$;
revoke all on function public.qitta_export() from public,anon,authenticated;
grant execute on function public.qitta_export() to authenticated,service_role;

-- Existing PDF bytes and hashes remain unchanged. Only not-yet-generated PDFs
-- are enriched from current records; all new agreements snapshot details at signing.
update public.agreements g set rescuer_snapshot=jsonb_build_object('id',r.id,'name',r.name,'name_ar',r.name_ar),fee_snapshot=(select sum(coalesce((c.data->>'fee')::numeric,0)) from cats c where c.id in(select (x->>'id')::uuid from jsonb_array_elements(g.cat_snapshot)x)),cat_snapshot=(select jsonb_agg(x||jsonb_build_object('microchip',h.data->>'microchip','fee',coalesce((c.data->>'fee')::numeric,0)) order by x->>'id') from jsonb_array_elements(g.cat_snapshot)x join cats c on c.id=(x->>'id')::uuid join health_records h on h.cat_id=c.id) from public.applications a join public.cats c on c.id=a.cat_id join public.rescuers r on r.id=c.rescuer_id where g.application_id=a.id and g.document_path is null;
revoke all on function public.mask_contact(text),public.cat_projection(uuid,boolean),public.qitta_public_cat(uuid),public.qitta_messages(uuid,timestamptz,uuid) from public,anon,authenticated;
grant execute on function public.qitta_public_cat(uuid) to anon,authenticated,service_role;
grant execute on function public.qitta_messages(uuid,timestamptz,uuid) to authenticated,service_role;
create or replace function public.enrich_outbox() returns trigger language plpgsql security definer set search_path=public as $$declare a applications;c cats;r rescuers;cid uuid;begin
 if new.kind in ('application','application_received','status','meeting','agreement','reminder') then select * into a from applications where id=new.entity_id;end if;
 cid=coalesce(a.cat_id,nullif(new.payload->>'cat_id','')::uuid);
 if new.kind in ('listing_live','health_update','health_reminder') then cid=new.entity_id;end if;
 select * into c from cats where id=cid;
 new.payload=coalesce(new.payload,'{}')||jsonb_strip_nulls(jsonb_build_object('cat_id',cid,'cat_name',c.data->>'name','cat_name_ar',c.data->>'name_ar','application_id',a.id,'status',a.status,'note',a.note,'at',a.scheduled_at,'meeting_kind',a.meeting_kind));
 if new.kind='health_update' or new.kind='health_reminder' then new.payload=new.payload||jsonb_build_object('failing_items',case when new.kind='health_update' then to_jsonb(health_errors(cid,false)) else '["vaccines","check"]'::jsonb end);end if;
 if new.kind='rescuer_review' then select * into r from rescuers where id=new.entity_id;new.payload=new.payload||jsonb_build_object('decision',r.status,'rescuer_name',r.name,'rescuer_name_ar',r.name_ar);end if;
 perform set_config('qitta.email_queued','true',true);return new;end$$;

create or replace function public.qitta_action_as(actor_id uuid,p jsonb) returns jsonb language plpgsql security definer set search_path=public as $$declare result jsonb;old_sub text=current_setting('request.jwt.claim.sub',true);old_claims text=current_setting('request.jwt.claims',true);begin
 if actor_id is null or not exists(select 1 from profiles where id=actor_id and deleted_at is null) then raise exception 'securityError';end if;
 perform set_config('request.jwt.claim.sub',actor_id::text,true);
 perform set_config('request.jwt.claims',jsonb_build_object('sub',actor_id,'role','authenticated')::text,true);
 perform set_config('qitta.email_queued','false',true);result=qitta_action(p);result=result||jsonb_build_object('email_queued',coalesce(current_setting('qitta.email_queued',true),'false')='true');
 perform set_config('request.jwt.claim.sub',coalesce(old_sub,''),true);perform set_config('request.jwt.claims',coalesce(old_claims,'{}'),true);return result;end$$;

-- CREATE OR REPLACE preserves the service-only mutation grants from the prior migration.
commit;
