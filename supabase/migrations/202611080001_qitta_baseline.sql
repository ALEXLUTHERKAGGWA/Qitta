-- Qitta 0.5.0 baseline for fresh Supabase projects.
-- For an installed 0.4.2 database use the separate upgrade SQL.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgcrypto;

--
-- PostgreSQL database dump
--


-- Dumped from database version 18.3
-- Dumped by pg_dump version 18.3

SET LOCAL statement_timeout = 0;
SET LOCAL lock_timeout = 0;
SET LOCAL idle_in_transaction_session_timeout = 0;
SET LOCAL transaction_timeout = 0;
SET LOCAL client_encoding = 'UTF8';
SET LOCAL standard_conforming_strings = on;
SET LOCAL search_path = '';
SET LOCAL check_function_bodies = false;
SET LOCAL xmloption = content;
SET LOCAL client_min_messages = warning;
SET LOCAL row_security = off;

--
-- Name: public; Type: SCHEMA; Schema: -; Owner: -
--




--
-- Name: app_role; Type: TYPE; Schema: public; Owner: -
--

CREATE TYPE public.app_role AS ENUM (
    'adopter',
    'rescuer',
    'admin'
);


--
-- Name: cat_status; Type: TYPE; Schema: public; Owner: -
--

CREATE TYPE public.cat_status AS ENUM (
    'draft',
    'in_review',
    'available',
    'reserved',
    'adopted',
    'paused',
    'coming_soon'
);


--
-- Name: action_delta(jsonb, jsonb); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.action_delta(p jsonb, result jsonb) RETURNS jsonb
    LANGUAGE plpgsql STABLE SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
    op text = p ->> 'action';
    uid uuid = auth.uid ();
    aid uuid;
    cid uuid;
    patch jsonb = '{}';
    ids uuid[];
    app_data jsonb;
BEGIN
    IF op IN ('apply', 'message', 'change_application', 'withdraw', 'schedule', 'share_contact', 'agreement', 'confirm_agreement', 'handover', 'cancel_adoption', 'return_cat', 'mark_read') THEN
        aid = coalesce(nullif (result ->> 'id', '')::uuid,nullif(p->>'id','')::uuid);
        SELECT cat_id INTO cid FROM applications WHERE id=aid;
        ids=bond_ids(cid);
        app_data = qitta_application(aid);
        patch = jsonb_build_object('apps', jsonb_build_array(app_data -> 'application'), 'cats', app_data -> 'cats', 'app_statuses', coalesce((
                SELECT
                    jsonb_agg(jsonb_build_object('id', a.id, 'status', a.status, 'note', a.note))
                FROM applications a
                WHERE
                    can_access_app (a.id)
                    AND a.cat_id = ANY (ids)), '[]'));
    END IF;
    IF op IN ('save_listing', 'publish', 'pause_listing', 'coming_soon') THEN
        cid = coalesce(nullif (result ->> 'id', '')::uuid,nullif(p->>'id','')::uuid);
        ids = bond_ids (cid);
        patch = patch || jsonb_build_object('cats', coalesce((
                SELECT
                    jsonb_agg(cat_projection (c.id, TRUE))
                FROM cats c
                WHERE
                    c.id = ANY (ids)), '[]'));
    END IF;
    IF op = 'save_profile' THEN
        patch = patch || jsonb_build_object('profile', (
                SELECT
                    data
                FROM adopter_profiles
                WHERE
                    id = uid));
    END IF;
    IF op = 'save_cat' THEN
        patch = patch || jsonb_build_object('saved', coalesce((
                SELECT
                    jsonb_agg(cat_id)
                FROM saved_cats
                WHERE
                    user_id = uid), '[]'));
    END IF;
    IF op IN ('save_rescuer', 'approve_rescuer') THEN
        patch = patch || jsonb_build_object('rescuers', coalesce((
                SELECT
                    jsonb_agg(to_jsonb (r))
                FROM rescuers r
                WHERE
                    r.id = coalesce(nullif(p ->> 'id', '')::uuid, uid)), '[]'), 'cats', coalesce((
            SELECT
                jsonb_agg(cat_projection (c.id, TRUE))
            FROM cats c
            WHERE
                c.rescuer_id = coalesce(nullif (p ->> 'id', '')::uuid, uid)), '[]'));
    END IF;
    IF op = 'set_settings' THEN
        patch = patch || jsonb_build_object('settings', (
                SELECT
                    data
                FROM settings));
    END IF;
    IF op = 'set_content' THEN
        patch = patch || jsonb_build_object('content', (
                SELECT
                    jsonb_object_agg(key, jsonb_build_object('en', en, 'ar', ar))
                FROM content));
    END IF;
    IF op IN ('checkin', 'moderate_tail', 'unpublish_tail') THEN
        patch = patch || jsonb_build_object('checkins', coalesce((
                SELECT
                    jsonb_agg(to_jsonb (k))
                FROM checkins k
                WHERE
                    (op = 'checkin' AND k.application_id = (p ->> 'id')::uuid)
                    OR (op != 'checkin' AND k.id = (p ->> 'id')::uuid)), '[]'));
    END IF;
    IF op IN ('report', 'resolve') THEN
        patch = patch || jsonb_build_object('reports', coalesce((
                SELECT
                    jsonb_agg(to_jsonb (r))
                FROM reports r
                WHERE
                    is_admin () AND r.id = coalesce(nullif(result ->> 'id','')::uuid,nullif(p ->> 'id','')::uuid)), '[]'));
    END IF;
    RETURN patch || jsonb_build_object('actor_profile', (
            SELECT
                jsonb_build_object('role', ROLE, 'name', full_name)
            FROM profiles
            WHERE
                id = uid));
END
$$;


--
-- Name: agreement_downloadable(uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.agreement_downloadable(aid uuid) RETURNS boolean
    LANGUAGE plpgsql STABLE SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
BEGIN
    IF NOT can_access_app (aid) THEN
        RAISE EXCEPTION 'securityError';
    END IF;
    IF NOT EXISTS (
        SELECT
            1
        FROM
            agreements
        WHERE
            application_id = aid
            AND voided_at IS NULL) THEN
    RAISE EXCEPTION 'agreementInactive';
END IF;
    IF EXISTS (SELECT 1 FROM agreements WHERE application_id = aid
        AND requires_rescuer_confirmation AND rescuer_confirmed_at IS NULL) THEN
        RAISE EXCEPTION 'agreementAwaitingRescuer';
    END IF;
    RETURN TRUE;
END
$$;


SET LOCAL default_tablespace = '';

SET LOCAL default_table_access_method = heap;

--
-- Name: agreements; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.agreements (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    application_id uuid NOT NULL,
    typed_name text NOT NULL,
    consent boolean NOT NULL,
    signed_at timestamp with time zone DEFAULT now() NOT NULL,
    version integer DEFAULT 1 NOT NULL,
    locale text NOT NULL,
    clauses jsonb NOT NULL,
    cat_snapshot jsonb NOT NULL,
    spay_by date,
    document_path text,
    document_sha256 text,
    voided_at timestamp with time zone,
    void_reason text,
    ended_at timestamp with time zone,
    rescuer_snapshot jsonb DEFAULT '{}'::jsonb NOT NULL,
    fee_snapshot numeric,
    requires_rescuer_confirmation boolean DEFAULT false NOT NULL,
    rescuer_typed_name text,
    rescuer_confirmed_at timestamp with time zone,
    rescuer_confirmed_by uuid,
    CONSTRAINT agreement_rescuer_confirmation_complete CHECK ((((rescuer_confirmed_at IS NULL) AND (rescuer_typed_name IS NULL) AND (rescuer_confirmed_by IS NULL)) OR (requires_rescuer_confirmation AND (rescuer_confirmed_at IS NOT NULL) AND (rescuer_typed_name IS NOT NULL) AND ((char_length(rescuer_typed_name) >= 2) AND (char_length(rescuer_typed_name) <= 150)) AND (rescuer_confirmed_by IS NOT NULL)))),
    CONSTRAINT agreements_consent_check CHECK (consent),
    CONSTRAINT agreements_locale_check CHECK ((locale = ANY (ARRAY['en'::text, 'ar'::text])))
);


--
-- Name: agreement_view(public.agreements); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.agreement_view(g public.agreements) RETURNS jsonb
    LANGUAGE sql STABLE
    SET search_path TO 'public'
    AS $$
    SELECT jsonb_build_object('id', g.id, 'name', g.typed_name, 'at', g.signed_at,
        'version', g.version, 'clauses', g.clauses, 'cats', g.cat_snapshot,
        'spay_by', g.spay_by, 'voided_at', g.voided_at, 'ended_at', g.ended_at,
        'rescuer', g.rescuer_snapshot, 'fee', g.fee_snapshot, 'locale', g.locale,
        'requires_rescuer_confirmation', g.requires_rescuer_confirmation,
        'rescuer_typed_name', g.rescuer_typed_name, 'rescuer_confirmed_at', g.rescuer_confirmed_at)
$$;


--
-- Name: application_event(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.application_event() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$declare rid uuid;begin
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


--
-- Name: applications; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.applications (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    cat_id uuid NOT NULL,
    adopter_id uuid NOT NULL,
    status text DEFAULT 'pending'::text NOT NULL,
    profile jsonb NOT NULL,
    answers jsonb NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    declined_at timestamp with time zone,
    completed_at timestamp with time zone,
    scheduled_at timestamp with time zone,
    meeting_kind text,
    contact_shared boolean DEFAULT false NOT NULL,
    contact_text text,
    note text,
    closed_at timestamp with time zone,
    returned_at timestamp with time zone,
    CONSTRAINT applications_status_check CHECK ((status = ANY (ARRAY['pending'::text, 'reviewing'::text, 'approved'::text, 'declined'::text, 'withdrawn'::text, 'completed'::text, 'cancelled'::text, 'returned'::text])))
);

ALTER TABLE ONLY public.applications REPLICA IDENTITY FULL;


--
-- Name: application_summary(public.applications, uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.application_summary(a public.applications, viewer uuid) RETURNS jsonb
    LANGUAGE sql STABLE
    SET search_path TO 'public'
    AS $$
    SELECT to_jsonb(a) || jsonb_build_object(
        'unread_count', unread_count(a.id, viewer),
        'last_read_no', coalesce((SELECT last_read_no FROM application_reads
            WHERE application_id = a.id AND user_id = viewer), 0),
        'last_message_no', coalesce((SELECT max(message_no) FROM messages WHERE application_id = a.id), 0),
        'messages', '[]'::jsonb,
        'agreement', (SELECT agreement_view(g) FROM agreements g WHERE g.application_id = a.id))
$$;


--
-- Name: audit_mutation(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.audit_mutation() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$begin insert into audit_log(actor,action,entity_id) values(case when exists(select 1 from profiles where id=auth.uid()) then auth.uid() else null end,TG_TABLE_NAME||':'||TG_OP,coalesce(to_jsonb(new)->>'id',to_jsonb(new)->>'cat_id',to_jsonb(old)->>'id'));return coalesce(new,old);end$$;


--
-- Name: authorize_account_deletion(uuid, uuid, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.authorize_account_deletion(actor uuid, session_key uuid, digest text) RETURNS boolean
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
    challenge account_deletion_challenges;
BEGIN
    -- Retries can only finish a deletion already authorized and durably prepared.
    IF EXISTS (SELECT 1 FROM account_deletions d JOIN profiles p ON p.id = d.actor_id
        WHERE d.actor_id = actor AND d.completed_at IS NULL AND p.deleted_at IS NOT NULL) THEN
        RETURN TRUE;
    END IF;
    SELECT * INTO challenge FROM account_deletion_challenges
    WHERE actor_id = actor FOR UPDATE;
    IF NOT FOUND OR challenge.session_id IS DISTINCT FROM session_key
        OR challenge.expires_at <= now() OR challenge.attempts >= 5 THEN
        RETURN FALSE;
    END IF;
    IF challenge.code_digest IS DISTINCT FROM digest THEN
        UPDATE account_deletion_challenges SET attempts = attempts + 1 WHERE actor_id = actor;
        RETURN FALSE;
    END IF;

    PERFORM prepare_account_deletion(actor);
    DELETE FROM account_deletion_challenges WHERE actor_id = actor;
    RETURN TRUE;
END
$$;


--
-- Name: bond_ids(uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.bond_ids(cid uuid) RETURNS uuid[]
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
    SELECT
        array_remove(ARRAY[c.id, nullif (c.data ->> 'bonded_id', '')::uuid], NULL)
    FROM
        cats c
    WHERE
        c.id = cid
$$;


--
-- Name: browse_cats(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.browse_cats() RETURNS jsonb
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
    SELECT qitta_catalogue()
$$;


--
-- Name: cached_ready(uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.cached_ready(cid uuid) RETURNS boolean
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
    SELECT
        coalesce((
            SELECT
                cardinality(k.errors) = 0
            AND k.valid_until >= (now() at time zone 'Asia/Dubai')::date
        AND h.verified_at IS NOT NULL FROM cat_health_cache k
        JOIN health_records h ON h.cat_id = k.cat_id
        WHERE
            k.cat_id = cid), FALSE)
$$;


--
-- Name: can_access_app(uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.can_access_app(aid uuid) RETURNS boolean
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'public'
    AS $$select exists(select 1 from applications a join cats c on c.id=a.cat_id join profiles p on p.id=auth.uid() and p.deleted_at is null where a.id=aid and (a.adopter_id=auth.uid() or c.rescuer_id=auth.uid() or is_admin()))$$;


--
-- Name: cat_projection(uuid, boolean); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.cat_projection(cid uuid, private_health boolean DEFAULT false) RETURNS jsonb
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
    SELECT
        c.data || jsonb_build_object('id', c.id, 'rescuer_id', c.rescuer_id, 'status', c.status, 'created_at', c.created_at, 'published_at', c.published_at, 'health', (
                CASE WHEN private_health THEN
                    h.data
                ELSE
                    h.data - 'microchip' - 'passport_path' - 'certificate_path'
                END) || jsonb_build_object('verified_at', h.verified_at)) || CASE WHEN private_health THEN
            jsonb_build_object('pending_update', (
                    SELECT
                        jsonb_build_object('revision', u.revision, 'data', u.data, 'health', u.health, 'submitted_at', u.submitted_at)
                    FROM listing_updates u
                    WHERE
                        u.cat_id = c.id))
        ELSE
            '{}'::jsonb
        END
    FROM
        cats c
        JOIN health_records h ON h.cat_id = c.id
    WHERE
        c.id = cid
$$;


--
-- Name: chat_accepts_messages(text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.chat_accepts_messages(value text) RETURNS boolean
    LANGUAGE sql IMMUTABLE
    AS $$
    SELECT
        value NOT IN ('declined', 'withdrawn', 'cancelled', 'returned')
$$;


--
-- Name: chat_email_pending(uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.chat_email_pending(task_id uuid) RETURNS boolean
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
    SELECT
        EXISTS (
            SELECT
                1
            FROM
                email_outbox e
                JOIN applications a ON a.id = e.entity_id
            WHERE
                e.id = task_id
                AND e.cancelled_at IS NULL
                AND e.sent_at IS NULL
                AND chat_accepts_messages (a.status)
                AND unread_count (a.id, e.recipient_id) > 0)
$$;


--
-- Name: email_outbox; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.email_outbox (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    recipient_id uuid NOT NULL,
    kind text NOT NULL,
    entity_id uuid,
    payload jsonb DEFAULT '{}'::jsonb NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    sent_at timestamp with time zone,
    lease_until timestamp with time zone,
    attempts integer DEFAULT 0 NOT NULL,
    last_error text,
    next_attempt_at timestamp with time zone DEFAULT now() NOT NULL,
    cancelled_at timestamp with time zone,
    dedupe_key text
);


--
-- Name: claim_email_batch(integer); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.claim_email_batch(batch_size integer DEFAULT 40) RETURNS SETOF public.email_outbox
    LANGUAGE sql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$update email_outbox set lease_until=now()+interval '5 minutes',attempts=attempts+1 where id in(select id from email_outbox where sent_at is null and cancelled_at is null and next_attempt_at<=now() and (lease_until is null or lease_until<now()) and attempts<10 and exists(select 1 from profiles p where p.id=email_outbox.recipient_id and p.deleted_at is null) order by created_at limit greatest(1,least(batch_size,40)) for update skip locked) returning *$$;


--
-- Name: confirm_adoption(jsonb); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.confirm_adoption(p jsonb) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
    aid uuid = (p ->> 'id')::uuid;
    actor uuid = auth.uid();
    signer text = trim(coalesce(p ->> 'name', ''));
    a applications;
    owner_id uuid;
BEGIN
    SELECT * INTO a FROM applications WHERE id = aid;
    SELECT rescuer_id INTO owner_id FROM cats WHERE id = a.cat_id;
    IF owner_id IS DISTINCT FROM actor OR a.adopter_id = actor
        OR NOT EXISTS (SELECT 1 FROM rescuers WHERE id = actor AND status = 'approved') THEN
        RAISE EXCEPTION 'securityError';
    END IF;
    IF a.status <> 'approved' OR char_length(signer) NOT BETWEEN 2 AND 150
        OR p -> 'consent' IS DISTINCT FROM 'true'::jsonb THEN
        RAISE EXCEPTION 'agreementNotReady';
    END IF;
    UPDATE agreements
    SET rescuer_typed_name = signer, rescuer_confirmed_at = now(), rescuer_confirmed_by = actor
    WHERE application_id = aid AND requires_rescuer_confirmation
        AND rescuer_confirmed_at IS NULL AND voided_at IS NULL AND ended_at IS NULL
        AND document_path IS NULL;
    IF NOT FOUND THEN RAISE EXCEPTION 'agreementNotReady'; END IF;
    INSERT INTO email_outbox(recipient_id, kind, entity_id)
    VALUES (a.adopter_id, 'agreement', aid), (actor, 'agreement', aid);
    RETURN jsonb_build_object('id', aid);
END
$$;


--
-- Name: consume_media_rate(uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.consume_media_rate(actor_id uuid) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
    previous_sub text = current_setting('request.jwt.claim.sub', TRUE);
    quotas jsonb;
BEGIN
    IF NOT EXISTS (
        SELECT
            1
        FROM
            profiles p
            JOIN rescuers r ON r.id = p.id
        WHERE
            p.id = actor_id
            AND p.deleted_at IS NULL
            AND r.status = 'approved') THEN
    RAISE EXCEPTION 'securityError';
END IF;
    PERFORM
        set_config('request.jwt.claim.sub', actor_id::text, TRUE);
    SELECT
        data
    INTO
        quotas
    FROM
        settings;
    PERFORM
        consume_rate ('media_hour', (quotas ->> 'media_hour_limit')::integer, 60);
    PERFORM
        consume_rate ('media_day', (quotas ->> 'media_day_limit')::integer, 1440);
    PERFORM
        set_config('request.jwt.claim.sub', coalesce(previous_sub, ''), TRUE);
END
$$;


--
-- Name: consume_rate(text, integer, integer); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.consume_rate(kind_name text, max_count integer, minutes integer DEFAULT 60) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$declare n int; b timestamptz;begin
 if auth.uid() is null then raise exception 'securityError';end if;
 b=to_timestamp(floor(extract(epoch from now())/(minutes*60))*(minutes*60));
 insert into rate_buckets values(auth.uid(),kind_name,b,1) on conflict(user_id,kind,bucket) do update set count=rate_buckets.count+1 returning count into n;
 if n>max_count then raise exception 'rateLimit';end if;end$$;


--
-- Name: email_failed(uuid, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.email_failed(task_id uuid, details text) RETURNS void
    LANGUAGE sql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$update email_outbox set lease_until=null,last_error=left(details,1500),next_attempt_at=now()+least(21600,power(2,greatest(attempts-1,0))*60)*interval '1 second' where id=task_id and sent_at is null$$;


--
-- Name: enforce_cat_gate(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.enforce_cat_gate() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$begin
 if new.status in ('available','reserved') and (TG_OP='INSERT' or new.status is distinct from old.status) then
 if cardinality(health_errors(new.id,false))>0 or not exists(select 1 from health_records where cat_id=new.id and verified_at is not null) then raise exception 'gateFailed';end if;end if;
 return new;end$$;


--
-- Name: enqueue_unread_email(uuid, uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.enqueue_unread_email(aid uuid, recipient uuid) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
    seq bigint;
    r application_reads;
BEGIN
    IF NOT EXISTS (
        SELECT
            1
        FROM
            applications a
            JOIN cats c ON c.id = a.cat_id
        WHERE
            a.id = aid
            AND recipient IN (a.adopter_id, c.rescuer_id)
            AND chat_accepts_messages (a.status)) THEN
    RETURN;
END IF;
INSERT INTO application_reads (application_id, user_id)
    VALUES (aid, recipient)
ON CONFLICT
    DO NOTHING;
    SELECT
        *
    INTO
        r
    FROM
        application_reads
    WHERE
        application_id = aid
        AND user_id = recipient
    FOR UPDATE;
    SELECT
        max(message_no)
    INTO
        seq
    FROM
        messages
    WHERE
        application_id = aid
        AND sender_id != recipient;
    IF seq IS NULL OR seq <= r.last_read_no THEN
        RETURN;
    END IF;
    UPDATE
        email_outbox
    SET
        payload = payload || jsonb_build_object('through_no', seq)
    WHERE
        recipient_id = recipient
        AND entity_id = aid
        AND kind = 'unread_chat'
        AND sent_at IS NULL
        AND cancelled_at IS NULL;
    IF found THEN
        RETURN;
    END IF;
    IF seq <= r.notified_no OR r.last_delivered_at > now() - interval '30 minutes' THEN
        RETURN;
    END IF;
INSERT INTO email_outbox (recipient_id, kind, entity_id, payload, next_attempt_at)
    VALUES (recipient, 'unread_chat', aid, jsonb_build_object('through_no', seq), greatest (now() + interval '5 minutes', coalesce(r.last_delivered_at + interval '30 minutes', '-infinity')));
    UPDATE
        application_reads
    SET
        notified_no = seq,
        last_notice_at = now()
    WHERE
        application_id = aid
        AND user_id = recipient;
END
$$;


--
-- Name: enrich_outbox(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.enrich_outbox() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
    a applications;
    c cats;
    r rescuers;
    cid uuid;
BEGIN
    IF NEW.kind IN ('application', 'application_received', 'status', 'meeting', 'agreement', 'agreement_confirmation', 'reminder', 'unread_chat') THEN
        SELECT
            *
        INTO
            a
        FROM
            applications
        WHERE
            id = NEW.entity_id;
    END IF;
    cid = coalesce(a.cat_id, nullif (NEW.payload ->> 'cat_id', '')::uuid);
    IF NEW.kind IN ('listing_live', 'health_update', 'health_reminder') THEN
        cid = NEW.entity_id;
    END IF;
    SELECT
        *
    INTO
        c
    FROM
        cats
    WHERE
        id = cid;
    NEW.payload = coalesce(NEW.payload, '{}') || jsonb_strip_nulls (jsonb_build_object('cat_id', cid, 'cat_name', c.data ->> 'name', 'cat_name_ar', c.data ->> 'name_ar', 'application_id', a.id, 'status', a.status, 'note', a.note, 'at', a.scheduled_at, 'meeting_kind', a.meeting_kind));
    IF NEW.kind IN ('health_update','health_reminder') AND NOT (NEW.payload ? 'failing_items') THEN
        NEW.payload = NEW.payload || jsonb_build_object('failing_items', CASE WHEN NEW.kind = 'health_update' THEN
                to_jsonb (health_errors (cid, FALSE))
            ELSE
                '["vaccines","check"]'::jsonb
            END);
    END IF;
    IF NEW.kind = 'rescuer_review' THEN
        SELECT
            *
        INTO
            r
        FROM
            rescuers
        WHERE
            id = NEW.entity_id;
        NEW.payload = NEW.payload || jsonb_build_object('decision', r.status, 'rescuer_name', r.name, 'rescuer_name_ar', r.name_ar);
    END IF;
    PERFORM
        set_config('qitta.email_queued', 'true', TRUE);
    RETURN new;
END
$$;


--
-- Name: flag_rescuer_identity_change(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.flag_rescuer_identity_change() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
BEGIN
    IF OLD.status = 'approved' AND NEW.status = 'approved' AND (to_jsonb (OLD) - ARRAY['status', 'approved_by', 'approved_at']) IS DISTINCT FROM (to_jsonb (NEW) - ARRAY['status', 'approved_by', 'approved_at']) THEN
        INSERT INTO reports (reporter_id, target_id, target_type, reason)
            VALUES (NEW.id, NEW.id, 'rescuer', 'Identity changed after approval');
    END IF;
    RETURN NEW;
END
$$;


--
-- Name: handle_signup(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.handle_signup() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$begin
 insert into profiles(id,auth_user_id,full_name,adult,consent_at,locale) values(new.id,new.id,left(coalesce(new.raw_user_meta_data->>'full_name',new.raw_user_meta_data->>'name',''),150),coalesce((new.raw_user_meta_data->>'adult')::boolean,false),case when new.raw_user_meta_data->>'consent_at' is not null then now() else null end,case when new.raw_user_meta_data->>'locale'='ar' then 'ar' else 'en' end);return new;end$$;


--
-- Name: health_errors(uuid, boolean); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.health_errors(cid uuid, publish_check boolean DEFAULT true) RETURNS text[]
    LANGUAGE plpgsql STABLE SECURITY DEFINER
    SET search_path TO 'public'
    AS $_$declare c cats;h jsonb;s jsonb;err text[]='{}';d date=(now() at time zone 'Asia/Dubai')::date;begin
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
 if exists(select 1 from jsonb_array_elements(coalesce(c.data->'photos','[]')) p where not valid_cat_media_url(p->>'url',c.rescuer_id,c.id,false)) or (nullif(c.data->>'video_url','') is not null and not valid_cat_media_url(c.data->>'video_url',c.rescuer_id,c.id,true)) then err=array_append(err,'photos');end if;return err;end$_$;


--
-- Name: immutable_agreement_version(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.immutable_agreement_version() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
    RAISE EXCEPTION 'Immutable agreement version';
END
$$;


--
-- Name: is_admin(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.is_admin() RETURNS boolean
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'public'
    AS $$select exists(select 1 from profiles where id=auth.uid() and role='admin' and deleted_at is null)$$;


--
-- Name: is_public_cat(uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.is_public_cat(cid uuid) RETURNS boolean
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'public'
    AS $$select exists(select 1 from cats where id=cid and (status in ('available','reserved','adopted') or (status='coming_soon' and (select (data->>'coming_soon')::boolean from settings))))$$;


--
-- Name: issue_deletion_challenge(uuid, uuid, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.issue_deletion_challenge(actor uuid, session_key uuid, digest text) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
    previous_sub text = current_setting('request.jwt.claim.sub', TRUE);
BEGIN
    IF NOT EXISTS (SELECT 1 FROM profiles WHERE id = actor AND deleted_at IS NULL) THEN
        RAISE EXCEPTION 'securityError';
    END IF;
    PERFORM set_config('request.jwt.claim.sub', actor::text, TRUE);
    PERFORM consume_rate('delete_code_minute', 1, 1);
    PERFORM consume_rate('delete_code_hour', 3, 60);
    PERFORM set_config('request.jwt.claim.sub', coalesce(previous_sub, ''), TRUE);

    INSERT INTO account_deletion_challenges(actor_id, session_id, code_digest, expires_at)
    VALUES (actor, session_key, digest, now() + interval '10 minutes')
    ON CONFLICT (actor_id) DO UPDATE
    SET session_id = excluded.session_id, code_digest = excluded.code_digest,
        expires_at = excluded.expires_at, attempts = 0;
END
$$;


--
-- Name: maintenance_health(uuid, integer); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.maintenance_health(after_id uuid DEFAULT NULL::uuid, page_size integer DEFAULT 50) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
    item record;
    processed integer = 0;
    paused integer = 0;
    last_id uuid;
    failure text;
    reasons text[];
BEGIN
    FOR item IN
    SELECT
        c.id,
        c.rescuer_id
    FROM
        cats c
    WHERE
        c.status IN ('available', 'reserved', 'coming_soon')
        AND (after_id IS NULL
            OR c.id > after_id)
    ORDER BY
        c.id
    LIMIT least (greatest (page_size, 1), 100)
    LOOP
        processed = processed + 1;
        last_id = item.id;
        BEGIN
            PERFORM
                1
            FROM
                cats
            WHERE
                id = ANY (bond_ids (item.id))
            ORDER BY
                id
            FOR UPDATE
                NOWAIT;
            PERFORM
                refresh_cat_health (item.id);
            reasons = '{}';
            IF EXISTS (
                SELECT
                    1
                FROM
                    cats
                WHERE
                    id = item.id
                    AND status = 'coming_soon'
                    AND (nullif (data ->> 'ready_from', '') IS NULL
                        OR (data ->> 'ready_from')::date < (now() at time zone 'Asia/Dubai')::date)) THEN
            reasons = ARRAY['comingSoonExpired'];
        ELSIF EXISTS (
                SELECT
                    1
                FROM
                    cats
                WHERE
                    id = item.id
                    AND status IN ('available', 'reserved'))
                AND NOT cached_ready (item.id) THEN
                SELECT
                    errors
                INTO
                    reasons
                FROM
                    cat_health_cache
                WHERE
                    cat_id = item.id;
            IF coalesce(cardinality(reasons), 0) = 0 THEN
                reasons = ARRAY['check'];
            END IF;
        END IF;
        IF cardinality(reasons) > 0 THEN
            PERFORM
                pause_pair (item.id);
            paused = paused + 1;
            INSERT INTO email_outbox (recipient_id, kind, entity_id, payload)
                VALUES (item.rescuer_id, 'health_update', item.id, jsonb_build_object('failing_items', to_jsonb (reasons)));
        END IF;
        DELETE FROM maintenance_failures
        WHERE step = 'health'
            AND entity_key = item.id::text;
        EXCEPTION
            WHEN OTHERS THEN
                failure = SQLSTATE || ': ' || SQLERRM;
    INSERT INTO maintenance_failures (step, entity_key, last_error)
        VALUES ('health', item.id::text,
            LEFT (failure, 2000))
    ON CONFLICT (step, entity_key)
        DO UPDATE SET
            last_error = excluded.last_error,
            last_attempt_at = now();
        -- Dirty records fail closed. A busy listing is left for the next maintenance cycle.
        IF SQLSTATE != '55P03' THEN
            BEGIN
                PERFORM
                    1
                FROM
                    cats
                WHERE
                    id = ANY (bond_ids (item.id))
                ORDER BY
                    id
                FOR UPDATE
                    NOWAIT;
                    PERFORM
                        pause_pair (item.id);
                        paused = paused + 1;
                INSERT INTO email_outbox (recipient_id, kind, entity_id, payload, dedupe_key)
                    VALUES (item.rescuer_id, 'health_update', item.id, jsonb_build_object('failing_items', jsonb_build_array('recordsNeedCorrection')), item.id::text || ':invalid-record:' || CURRENT_DATE::text || ':' || md5(failure))
                ON CONFLICT (dedupe_key)
                    DO NOTHING;
                INSERT INTO reports (reporter_id, target_id, target_type, reason)
                SELECT
                    NULL,
                    item.id,
                    'cat',
                    'Health record check failed'
                WHERE
                    NOT EXISTS (
                        SELECT
                            1
                        FROM
                            reports
                        WHERE
                            target_id = item.id
                            AND reason = 'Health record check failed'
                            AND NOT resolved);
            EXCEPTION
                WHEN lock_not_available THEN
                    NULL;
            END;
    END IF;
        END;
END LOOP;
RETURN jsonb_build_object('processed', processed, 'paused', paused, 'cursor', last_id, 'complete', processed < least (greatest (page_size, 1), 100));
END
$$;


--
-- Name: maintenance_media(text, integer); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.maintenance_media(after_path text DEFAULT NULL::text, page_size integer DEFAULT 50) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
    asset record;
    processed integer = 0;
    last_path text;
    queued integer = 0;
    private_queued integer = 0;
    attached_cleaned integer = 0;
BEGIN
    FOR asset IN
    SELECT
        *
    FROM
        media_assets
    WHERE
        created_at < now() - interval '24 hours'
        AND (after_path IS NULL
            OR path > after_path)
    ORDER BY
        path
    LIMIT least (greatest (page_size, 1), 100)
    FOR UPDATE
        SKIP LOCKED LOOP
            processed = processed + 1;
            last_path = asset.path;
            IF NOT media_referenced (asset.public_url) THEN
                INSERT INTO storage_cleanup_jobs (bucket, path)
                    VALUES ('cat-media', asset.path)
                ON CONFLICT
                    DO NOTHING;
                queued = queued + 1;
            END IF;
        END LOOP;
    -- Private uploads are journalled before Storage is called. Cover crashed requests too.
    INSERT INTO storage_cleanup_jobs (bucket, path)
    SELECT
        'checkins',
        u.path
    FROM
        checkin_uploads u
    WHERE
        u.created_at < now() - interval '24 hours'
        AND NOT EXISTS (
            SELECT
                1
            FROM
                checkins k
            WHERE
                k.photo = u.path)
        AND NOT EXISTS (
            SELECT
                1
            FROM
                storage_cleanup_jobs j
            WHERE
                j.bucket = 'checkins'
                AND j.path = u.path)
    ORDER BY
        u.created_at
    LIMIT 100
ON CONFLICT
    DO NOTHING;
    GET DIAGNOSTICS private_queued = ROW_COUNT;
    DELETE FROM checkin_uploads
    WHERE path IN (
            SELECT
                u.path
            FROM
                checkin_uploads u
            WHERE
                EXISTS (
                    SELECT
                        1
                    FROM
                        checkins k
                    WHERE
                        k.photo = u.path)
                ORDER BY
                    u.path
                LIMIT 100);
    GET DIAGNOSTICS attached_cleaned = ROW_COUNT;
    RETURN jsonb_build_object('processed', processed, 'queued', queued, 'cursor', coalesce(last_path, after_path), 'complete', processed < least (greatest (page_size, 1), 100)
        AND private_queued < 100
        AND attached_cleaned < 100);
END
$$;


--
-- Name: maintenance_next(text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.maintenance_next(step_name text) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
    state_row maintenance_state;
    result jsonb;
BEGIN
    SELECT
        *
    INTO
        state_row
    FROM
        maintenance_state
    WHERE
        step = step_name
    FOR UPDATE
        SKIP LOCKED;
    IF NOT FOUND THEN
        RETURN jsonb_build_object('busy', TRUE, 'complete', FALSE);
    END IF;
    IF state_row.completed_at IS NOT NULL THEN
        RETURN jsonb_build_object('complete', TRUE, 'skipped', TRUE);
    END IF;
    CASE step_name
    WHEN 'health' THEN
        result = maintenance_health (nullif (state_row.cursor_value, '')::uuid, 50);
    WHEN 'media' THEN
        result = maintenance_media (state_row.cursor_value, 50);
    WHEN 'reminders' THEN
        result = maintenance_reminders_page (nullif (state_row.cursor_value, '')::uuid, 50);
    WHEN 'retention' THEN
        result = maintenance_retention (100);
    ELSE
        RAISE EXCEPTION 'required';
    END CASE;
    UPDATE
        maintenance_state
    SET
        cursor_value = result ->> 'cursor',
        completed_at = CASE WHEN (result ->> 'complete')::boolean THEN
            now()
        ELSE
            NULL
        END,
        updated_at = now()
    WHERE
        step = step_name;
    RETURN result;
END
$$;


--
-- Name: maintenance_reminders(integer); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.maintenance_reminders(page_size integer DEFAULT 50) RETURNS jsonb
    LANGUAGE sql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
    SELECT
        maintenance_reminders_page (NULL, page_size)
$$;


--
-- Name: maintenance_reminders_page(uuid, integer); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.maintenance_reminders_page(after_id uuid DEFAULT NULL::uuid, page_size integer DEFAULT 50) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
    reminder_row record;
    c record;
    processed integer = 0;
    health_processed integer = 0;
    followup_processed integer = 0;
    last_id uuid;
    failure text;
    today date = (now() at time zone 'Asia/Dubai')::date;
BEGIN
    -- Bounded candidates per call; a single invalid payload cannot roll back the rest.
    FOR c IN
    SELECT
        cats.id,
        cats.rescuer_id,
        h.data
    FROM
        cats
        JOIN health_records h ON h.cat_id = cats.id
    WHERE
        cats.status IN ('available', 'reserved')
        AND (after_id IS NULL
            OR cats.id > after_id)
        AND NOT EXISTS (
            SELECT
                1
            FROM
                maintenance_failures f
            WHERE
                f.step = 'health_reminder'
                AND f.entity_key = cats.id::text
                AND f.last_attempt_at > now() - interval '1 day')
        AND EXISTS (
            SELECT
                1
            FROM
                cat_health_cache k
            WHERE
                k.cat_id = cats.id
                AND k.valid_until BETWEEN today AND today + 14)
    ORDER BY
        cats.id
    LIMIT least (greatest (page_size, 1), 100)
    LOOP
        processed = processed + 1;
        health_processed = health_processed + 1;
        last_id = c.id;
        BEGIN
            INSERT INTO email_outbox (recipient_id, kind, entity_id, payload, dedupe_key)
            SELECT
                c.rescuer_id,
                'health_reminder',
                c.id,
                jsonb_build_object('due_at', v.due, 'failing_items', jsonb_build_array(v.kind)),
                c.id::text || ':' || v.kind || ':' || v.due::text
            FROM (
                VALUES ('vaccines', nullif (c.data ->> 'booster_due', '')::date),('check',nullif(c.data->>'checked_at','')::date + (
                            SELECT
                                (data ->> 'recheck_days')::int
                            FROM
                                settings))) v (kind, due)
        WHERE
            v.due BETWEEN today AND today + 14
            AND NOT EXISTS (
                SELECT
                    1
                FROM
                    email_outbox e
                WHERE
                    e.kind = 'health_reminder'
                    AND e.dedupe_key = c.id::text || ':' || v.kind || ':' || v.due::text)
        ON CONFLICT (dedupe_key)
            DO NOTHING;
        EXCEPTION
            WHEN OTHERS THEN
                INSERT INTO maintenance_failures (step, entity_key, last_error)
                    VALUES ('health_reminder', c.id::text,
                        LEFT (SQLSTATE || ': ' || SQLERRM, 2000))
                ON CONFLICT (step, entity_key)
                    DO UPDATE SET
                        last_error = excluded.last_error,
                        last_attempt_at = now();
        END;
    END LOOP;
    FOR reminder_row IN
    SELECT
        r.*
    FROM
        reminders r
    WHERE
        r.due_at <= now()
        AND r.done_at IS NULL
        AND NOT EXISTS (
            SELECT
                1
            FROM
                maintenance_failures f
            WHERE
                f.step = 'reminder'
                AND f.entity_key = r.id::text
                AND f.last_attempt_at > now() - interval '1 day')
    ORDER BY
        r.due_at,
        r.id
    LIMIT least (greatest (page_size, 1), 100)
    FOR UPDATE
        SKIP LOCKED LOOP
            processed = processed + 1;
            followup_processed = followup_processed + 1;
            BEGIN
                INSERT INTO email_outbox (recipient_id, kind, entity_id, payload)
                    VALUES (reminder_row.recipient_id, 'reminder', reminder_row.application_id, jsonb_build_object('kind', reminder_row.kind, 'cat_id', reminder_row.cat_id));
                    UPDATE
                        reminders
                    SET
                        done_at = now()
                    WHERE
                        id = reminder_row.id;
                        IF reminder_row.kind = 'annual_care' THEN
                            INSERT INTO reminders (recipient_id, application_id, cat_id, kind, due_at)
                                VALUES (reminder_row.recipient_id, reminder_row.application_id, reminder_row.cat_id, 'annual_care', reminder_row.due_at + interval '1 year')
                            ON CONFLICT
                                DO NOTHING;
                            END IF;
            EXCEPTION
                WHEN OTHERS THEN
                    INSERT INTO maintenance_failures (step, entity_key, last_error)
                        VALUES ('reminder', reminder_row.id::text,
                            LEFT (SQLSTATE || ': ' || SQLERRM, 2000))
                    ON CONFLICT (step, entity_key)
                        DO UPDATE SET
                            last_error = excluded.last_error,
                            last_attempt_at = now();
            END;
END LOOP;
RETURN jsonb_build_object('processed', processed, 'health_processed', health_processed, 'followup_processed', followup_processed, 'cursor', coalesce(last_id, after_id), 'complete', health_processed < least (greatest (page_size, 1), 100)
    AND followup_processed < least (greatest (page_size, 1), 100));
END
$$;


--
-- Name: maintenance_retention(integer); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.maintenance_retention(page_size integer DEFAULT 100) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
    deleted_mail integer;
    deleted_apps integer;
    deleted_rates integer;
    deleted_failures integer;
BEGIN
    DELETE FROM account_deletion_challenges
    WHERE actor_id IN (SELECT actor_id FROM account_deletion_challenges
        WHERE expires_at < now() ORDER BY expires_at LIMIT page_size);
    DELETE FROM email_outbox
    WHERE id IN (
            SELECT
                e.id
            FROM
                email_outbox e
            WHERE
                e.created_at < now() - interval '6 months'
                OR e.entity_id IN (
                    SELECT
                        a.id
                    FROM
                        applications a
                    WHERE
                        a.status IN ('declined', 'withdrawn', 'cancelled')
                        AND coalesce(a.closed_at, a.declined_at, a.updated_at) < now() - interval '6 months'
                        AND NOT EXISTS (
                            SELECT
                                1
                            FROM
                                agreements g
                            WHERE
                                g.application_id = a.id))
                    ORDER BY
                        e.id
                    LIMIT least (greatest (page_size, 1), 500)
                    FOR UPDATE
                        SKIP LOCKED);
    GET DIAGNOSTICS deleted_mail = ROW_COUNT;
    DELETE FROM applications
    WHERE id IN (
            SELECT
                a.id
            FROM
                applications a
            WHERE
                a.status IN ('declined', 'withdrawn', 'cancelled')
                AND coalesce(a.closed_at, a.declined_at, a.updated_at) < now() - interval '6 months'
                AND NOT EXISTS (
                    SELECT
                        1
                    FROM
                        agreements g
                    WHERE
                        g.application_id = a.id)
                    AND NOT EXISTS (
                        SELECT
                            1
                        FROM
                            email_outbox e
                        WHERE
                            e.entity_id = a.id)
                    ORDER BY
                        a.id
                    LIMIT least (greatest (page_size, 1), 500)
                    FOR UPDATE
                        SKIP LOCKED);
    GET DIAGNOSTICS deleted_apps = ROW_COUNT;
    DELETE FROM rate_buckets
    WHERE (user_id, kind, bucket) IN (
            SELECT
                user_id,
                kind,
                bucket
            FROM
                rate_buckets
            WHERE
                bucket < now() - interval '2 days'
            LIMIT 500
            FOR UPDATE
                SKIP LOCKED);
    GET DIAGNOSTICS deleted_rates = ROW_COUNT;
    DELETE FROM maintenance_failures
    WHERE (step, entity_key) IN (
            SELECT
                step,
                entity_key
            FROM
                maintenance_failures
            WHERE
                last_attempt_at < now() - interval '6 months'
            LIMIT 100);
    GET DIAGNOSTICS deleted_failures = ROW_COUNT;
    RETURN jsonb_build_object('processed', deleted_mail + deleted_apps + deleted_rates + deleted_failures, 'declined_purged', deleted_apps, 'complete', deleted_mail < least (greatest (page_size, 1), 500)
        AND deleted_apps < least (greatest (page_size, 1), 500)
        AND deleted_rates < 500
        AND deleted_failures < 100);
END
$$;


--
-- Name: mark_application_read(jsonb); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.mark_application_read(p jsonb) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
    aid uuid = (p ->> 'id')::uuid;
    seq bigint = greatest (0, coalesce((p ->> 'through_no')::bigint, 0));
BEGIN
    IF NOT can_access_app (aid) THEN
        RAISE EXCEPTION 'securityError';
    END IF;
    SELECT
        least (seq, coalesce(max(message_no), 0))
    INTO
        seq
    FROM
        messages
    WHERE
        application_id = aid;
    INSERT INTO application_reads (application_id, user_id, last_read_no)
        VALUES (aid, auth.uid (), seq)
    ON CONFLICT (application_id, user_id)
        DO UPDATE SET
            last_read_no = greatest (application_reads.last_read_no, excluded.last_read_no);
    UPDATE
        email_outbox
    SET
        cancelled_at = now(),
        lease_until = NULL
    WHERE
        entity_id = aid
        AND recipient_id = auth.uid ()
        AND kind = 'unread_chat'
        AND sent_at IS NULL
        AND cancelled_at IS NULL
        AND coalesce((payload ->> 'through_no')::bigint, 0) <= seq;
    RETURN jsonb_build_object('id', aid);
END
$$;


--
-- Name: mark_email_delivered(uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.mark_email_delivered(task_id uuid) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
    task email_outbox;
BEGIN
    SELECT
        *
    INTO
        task
    FROM
        email_outbox
    WHERE
        id = task_id;
    IF NOT found THEN
        RETURN;
    END IF;
    IF task.kind = 'unread_chat' THEN
        PERFORM
            1
        FROM
            application_reads
        WHERE
            application_id = task.entity_id
            AND user_id = task.recipient_id
        FOR UPDATE;
    END IF;
    UPDATE
        email_outbox
    SET
        sent_at = now(),
        lease_until = NULL,
        last_error = NULL
    WHERE
        id = task_id;
    IF task.kind = 'unread_chat' THEN
        UPDATE
            application_reads
        SET
            last_delivered_at = now()
        WHERE
            application_id = task.entity_id
            AND user_id = task.recipient_id;
    END IF;
END
$$;


--
-- Name: mask_contact(text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.mask_contact(value text) RETURNS text
    LANGUAGE sql IMMUTABLE
    SET search_path TO 'public'
    AS $$select regexp_replace(regexp_replace(normalize_contact_digits(value),'[^\s@]+@[^\s@]+\.[^\s@]+','[•••]','g'),'(?<![0-9])(?![0-9]{2}[ /-][0-9]{2}[ /-][0-9]{4}(?![0-9]))((\+?971|00971)[ ()-]*5([ ()-]*[0-9]){8}|05([ ()-]*[0-9]){8})(?![0-9])','[•••]','g')$$;


--
-- Name: media_quotas_valid(jsonb); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.media_quotas_valid(value jsonb) RETURNS boolean
    LANGUAGE sql IMMUTABLE
    AS $$
    SELECT
        CASE WHEN jsonb_typeof(value -> 'media_hour_limit') = 'number'
            AND jsonb_typeof(value -> 'media_day_limit') = 'number' THEN
            (value ->> 'media_hour_limit')::numeric BETWEEN 9 AND 500
            AND (value ->> 'media_day_limit')::numeric BETWEEN 9 AND 5000
            AND (value ->> 'media_hour_limit')::numeric = trunc((value ->> 'media_hour_limit')::numeric)
            AND (value ->> 'media_day_limit')::numeric = trunc((value ->> 'media_day_limit')::numeric)
            AND (value ->> 'media_hour_limit')::numeric <= (value ->> 'media_day_limit')::numeric
        ELSE
            FALSE
        END
$$;


--
-- Name: media_referenced(text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.media_referenced(asset_url text) RETURNS boolean
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
    SELECT
        EXISTS (
            SELECT
                1
            FROM
                cats
            WHERE
                data @> jsonb_build_object('photos', jsonb_build_array(jsonb_build_object('url', asset_url)))
                OR data @> jsonb_build_object('video_url', asset_url))
        OR EXISTS (
            SELECT
                1
            FROM
                listing_updates
            WHERE
                data @> jsonb_build_object('photos', jsonb_build_array(jsonb_build_object('url', asset_url)))
                OR data @> jsonb_build_object('video_url', asset_url))
$$;


--
-- Name: message_event(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.message_event() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
    recipient uuid;
BEGIN
    FOR recipient IN SELECT DISTINCT
        v
    FROM
        applications a
        JOIN cats c ON c.id = a.cat_id
        CROSS JOIN LATERAL unnest(ARRAY[a.adopter_id, c.rescuer_id]) v
WHERE
    a.id = NEW.application_id
        AND v != NEW.sender_id
    ORDER BY
        v LOOP
            PERFORM
                enqueue_unread_email (NEW.application_id, recipient);
        END LOOP;
    RETURN new;
END
$$;


--
-- Name: normalize_contact_digits(text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.normalize_contact_digits(value text) RETURNS text
    LANGUAGE sql IMMUTABLE
    AS $$
    SELECT translate(value, '٠١٢٣٤٥٦٧٨٩۰۱۲۳۴۵۶۷۸۹', '01234567890123456789')
$$;


--
-- Name: notify_admin_queue(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.notify_admin_queue() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$declare kind text;item jsonb=to_jsonb(new);begin
 if TG_TABLE_NAME='rescuers' then if new.status!='pending' or(TG_OP='UPDATE' and old.status='pending') then return new;end if;kind='admin_rescuer';
 elsif TG_TABLE_NAME='cats' then if new.status!='in_review' or(TG_OP='UPDATE' and old.status='in_review') then return new;end if;kind='admin_listing';
 elsif TG_TABLE_NAME='checkins' then if not new.publication_requested or new.moderation_status!='pending' then return new;end if;kind='admin_tail';
 else kind='admin_report';end if;
 insert into email_outbox(recipient_id,kind,entity_id,payload) select id,kind,(item->>'id')::uuid,jsonb_build_object('queue',kind,'name',coalesce(item->>'name',item->'data'->>'name'),'reason',item->>'reason') from profiles where role='admin' and deleted_at is null;
 return new;end$$;


--
-- Name: owns_cat(uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.owns_cat(cid uuid) RETURNS boolean
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'public'
    AS $$select exists(select 1 from cats c join profiles p on p.id=c.rescuer_id where c.id=cid and c.rescuer_id=auth.uid() and p.deleted_at is null)$$;


--
-- Name: pause_pair(uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.pause_pair(cid uuid) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
BEGIN
    PERFORM
        1
    FROM
        cats
    WHERE
        id = ANY (bond_ids (cid))
    ORDER BY
        id
    FOR UPDATE;
    UPDATE
        cats
    SET
        status = 'paused'
    WHERE
        id = ANY (bond_ids (cid))
        AND status != 'adopted';
END
$$;


--
-- Name: prepare_account_deletion(uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.prepare_account_deletion(actor_id uuid) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
    ROW record;
    paths jsonb;
BEGIN
    PERFORM
        pg_advisory_xact_lock(hashtextextended('qitta-admin-membership', 0));
    IF EXISTS (
        SELECT
            1
        FROM
            profiles
        WHERE
            id = actor_id
            AND ROLE = 'admin'
            AND deleted_at IS NULL)
        AND NOT EXISTS (
            SELECT
                1
            FROM
                profiles
            WHERE
                id != actor_id
                AND ROLE = 'admin'
                AND deleted_at IS NULL) THEN
        RAISE EXCEPTION 'lastAdmin';
END IF;
    IF NOT EXISTS (
        SELECT
            1
        FROM
            profiles
        WHERE
            id = actor_id) THEN
    RAISE EXCEPTION 'securityError';
END IF;
    IF EXISTS (
        SELECT
            1
        FROM
            profiles
        WHERE
            id = actor_id
            AND deleted_at IS NOT NULL) THEN
    RETURN '{}'::jsonb;
END IF;
INSERT INTO account_deletions (actor_id)
    VALUES (actor_id)
ON CONFLICT
    DO NOTHING;
    PERFORM
        1
    FROM
        profiles
    WHERE
        id = actor_id
    FOR UPDATE;
    PERFORM
        1
    FROM
        cats c
    WHERE
        c.rescuer_id = actor_id
        OR c.id IN (
            SELECT
                unnest(bond_ids (a.cat_id))
            FROM
                applications a
            WHERE
                a.adopter_id = actor_id)
    ORDER BY
        c.id
    FOR UPDATE;
    FOR ROW IN
    SELECT
        a.id,
        a.status,
        a.adopter_id
    FROM
        applications a
        JOIN cats c ON c.id = a.cat_id
    WHERE
        a.status IN ('pending', 'reviewing', 'approved')
        AND (a.adopter_id = actor_id
            OR c.rescuer_id = actor_id)
            LOOP
                IF row.status = 'approved' THEN
                    PERFORM
                        qitta_action_as (actor_id, jsonb_build_object('action', 'cancel_adoption', 'id', row.id, 'reason', 'Account closed before handover'));
                ELSE
                    UPDATE
                        applications
                    SET
                        status = CASE WHEN row.adopter_id = actor_id THEN
                            'withdrawn'
                        ELSE
                            'cancelled'
                        END,
                        closed_at = now(),
                        updated_at = now()
                    WHERE
                        id = row.id;
                END IF;
            END LOOP;
    SELECT
        jsonb_build_object('checkins', coalesce((
                SELECT
                    jsonb_agg(k.photo)
                FROM checkins k
                JOIN applications a ON a.id = k.application_id
                WHERE
                    a.adopter_id = actor_id
                    AND nullif (k.photo, '') IS NOT NULL), '[]'))
    INTO
        paths;
    UPDATE
        checkins
    SET
        public = FALSE,
        publication_requested = FALSE,
        moderation_status = 'private',
        photo = NULL,
        body = '[account deleted]'
    WHERE
        application_id IN (
            SELECT
                id
            FROM
                applications
            WHERE
                adopter_id = actor_id);
    DELETE FROM listing_updates
    WHERE cat_id IN (
            SELECT
                id
            FROM
                cats
            WHERE
                rescuer_id = actor_id);
    DELETE FROM adopter_profiles
    WHERE id = actor_id;
    DELETE FROM saved_cats
    WHERE user_id = actor_id;
    DELETE FROM email_outbox
    WHERE recipient_id = actor_id;
    UPDATE
        reminders
    SET
        done_at = now()
    WHERE
        recipient_id = actor_id
        AND done_at IS NULL;
    UPDATE
        reports
    SET
        reporter_id = NULL
    WHERE
        reporter_id = actor_id;
    UPDATE
        cats
    SET
        status = 'paused'
    WHERE
        rescuer_id = actor_id
        AND status != 'adopted';
    UPDATE
        rescuers
    SET
        status = 'rejected',
        name = '[account deleted]',
        name_ar = '',instagram='',
        website = '',whatsapp='',
        whatsapp_public = FALSE
    WHERE
        id = actor_id;
    UPDATE
        applications
    SET
        contact_shared = FALSE,
        contact_text = NULL
    WHERE
        cat_id IN (
            SELECT
                id
            FROM
                cats
            WHERE
                rescuer_id = actor_id);
    UPDATE
        applications
    SET
        profile = jsonb_build_object('full_name', '[account deleted]', 'emirate', profile ->> 'emirate', 'area', '','housing','', 'floor', 0, 'netted', TRUE, 'pets_allowed', TRUE, 'other_pets', '','kids','', 'hours_alone', 0, 'experience', '','relocation_plan','', 'adult', TRUE, 'consent', FALSE),
        answers = '[]'
    WHERE
        adopter_id = actor_id;
    UPDATE
        messages
    SET
        text = '[account deleted]'
    WHERE
        sender_id = actor_id;
    UPDATE
        profiles
    SET
        deleted_at = now(),
        full_name = '[account deleted]',
        adult = FALSE,
        consent_at = NULL
    WHERE
        id = actor_id;
    RETURN paths;
END
$$;


--
-- Name: publicly_visible(uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.publicly_visible(cid uuid) RETURNS boolean
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
    SELECT
        coalesce((
            SELECT
                EXISTS (
                    SELECT
                        1
                    FROM rescuers r
                    JOIN profiles p ON p.id = r.id
                    WHERE
                        r.id = c.rescuer_id
                        AND r.status = 'approved'
                        AND p.deleted_at IS NULL)
                AND (c.status = 'adopted'
                    OR (c.status IN ('available', 'reserved')
                    AND cached_ready (c.id))
                OR (c.status = 'coming_soon'
                    AND nullif(c.data->>'ready_from','')::date >= (now() at time zone 'Asia/Dubai')::date
                    AND (
                        SELECT
                            (data ->> 'coming_soon')::boolean FROM settings)))
            AND (nullif (c.data ->> 'bonded_id', '') IS NULL
                OR EXISTS (
                    SELECT
                        1
                    FROM cats b
                WHERE
                    b.id = (c.data ->> 'bonded_id')::uuid
                AND b.data ->> 'bonded_id' = c.id::text
                AND b.rescuer_id = c.rescuer_id
                AND b.status = c.status
                AND (b.status!='coming_soon' OR nullif(b.data->>'ready_from','')::date >= (now() at time zone 'Asia/Dubai')::date)
                AND (c.status IN ('adopted', 'coming_soon')
                    OR cached_ready (b.id))))
        FROM cats c
    WHERE
        c.id = cid), FALSE)
$$;


--
-- Name: publish_pair(jsonb, boolean); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.publish_pair(p jsonb, soon boolean DEFAULT false) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
    ids uuid[] = bond_ids ((p ->> 'id')::uuid);
    cid uuid;
    c cats;
    u listing_updates;
    h jsonb;
    errs text[];
    health_changed boolean;
    target_status cat_status;
    today date = (now() at time zone 'Asia/Dubai')::date;
BEGIN
    IF NOT is_admin () THEN
        RAISE EXCEPTION 'securityError';
    END IF;
    IF soon AND NOT (
        SELECT
            (data ->> 'coming_soon')::boolean
    FROM
        settings) THEN
        RAISE EXCEPTION 'reservationOnly';
    END IF;
    IF NOT coalesce((p ->> 'reviewed')::boolean, FALSE) THEN
        RAISE EXCEPTION 'required';
    END IF;
    IF ids IS NULL THEN
        RAISE EXCEPTION 'listingUnavailable';
    END IF;
    PERFORM
        1
    FROM
        cats
    WHERE
        id = ANY (ids)
    ORDER BY
        id
    FOR UPDATE;
    foreach cid IN ARRAY ids LOOP
        SELECT
            *
        INTO
            c
        FROM
            cats
        WHERE
            id = cid;
        SELECT
            *
        INTO
            u
        FROM
            listing_updates
        WHERE
            cat_id = cid
        FOR UPDATE;
        IF c.status = 'adopted' OR NOT EXISTS (
            SELECT
                1
            FROM
                rescuers
            WHERE
                id = c.rescuer_id AND status = 'approved') THEN
            RAISE EXCEPTION 'listingUnavailable';
        END IF;
        IF nullif (c.data ->> 'bonded_id', '') IS NOT NULL AND NOT EXISTS (
            SELECT
                1
            FROM
                cats b
            WHERE
                b.id = (c.data ->> 'bonded_id')::uuid AND b.rescuer_id = c.rescuer_id AND b.data ->> 'bonded_id' = c.id::text) THEN
            RAISE EXCEPTION 'pairUnavailable';
        END IF;
        health_changed = u.cat_id IS NOT NULL AND NOT EXISTS (
            SELECT 1 FROM health_records WHERE cat_id = cid AND data = u.health
        );
        IF u.cat_id IS NOT NULL THEN
            IF (p -> 'revisions' ->> cid::text) IS DISTINCT FROM u.revision::text THEN
                RAISE EXCEPTION 'updateConflict';
            END IF;
            UPDATE
                cats
            SET
                data = review_listing_text(u.data) -> 'listing'
            WHERE
                id = cid;
            UPDATE
                health_records
            SET
                data = u.health,
                verified_at = NULL,
                verified_by = NULL
            WHERE
                cat_id = cid AND health_changed;
        END IF;
        SELECT
            data
        INTO
            h
        FROM
            health_records
        WHERE
            cat_id = cid;
        IF (nullif(h->>'passport_path','') IS NOT NULL AND h->>'passport_path' NOT LIKE c.rescuer_id::text||'/'||cid::text||'/%')
            OR (nullif(h->>'certificate_path','') IS NOT NULL AND h->>'certificate_path' NOT LIKE c.rescuer_id::text||'/'||cid::text||'/%') THEN
            RAISE EXCEPTION 'documents';
        END IF;
        IF soon THEN
            IF nullif (c.data ->> 'ready_from', '') IS NULL OR (c.data ->> 'ready_from')::date < today OR jsonb_array_length(c.data -> 'photos')
            NOT BETWEEN 3 AND 8 THEN
                RAISE EXCEPTION 'required';
            END IF;
        ELSE
            errs = health_errors (cid, NOT (c.status IN ('available', 'reserved')
                    AND NOT health_changed));
            IF cardinality(errs) > 0 THEN
                RAISE EXCEPTION
                    USING message = 'healthGate', detail = to_jsonb (errs)::text;
                END IF;
                IF NOT EXISTS (
                    SELECT
                        1
                    FROM
                        storage.objects
                    WHERE
                        bucket_id = 'vet-documents'
                        AND name = h ->> 'passport_path')
                    OR NOT EXISTS (
                        SELECT
                            1
                        FROM
                            storage.objects
                        WHERE
                            bucket_id = 'vet-documents'
                            AND name = h ->> 'certificate_path') THEN
                    RAISE EXCEPTION 'documents';
            END IF;
            UPDATE
                health_records
            SET
                verified_at = now(),
                verified_by = auth.uid ()
            WHERE
                cat_id = cid AND (health_changed OR verified_at IS NULL OR c.status NOT IN ('available', 'reserved'));
        END IF;
    END LOOP;
    target_status = CASE WHEN soon THEN
        'coming_soon'::cat_status
    WHEN EXISTS (
        SELECT
            1
        FROM
            applications
        WHERE
            cat_id = ANY (ids)
            AND status = 'approved') THEN
        'reserved'::cat_status
    ELSE
        'available'::cat_status
    END;
    UPDATE
        cats
    SET
        status = target_status,
        published_at = coalesce(published_at, now())
    WHERE
        id = ANY (ids);
    DELETE FROM listing_updates
    WHERE cat_id = ANY (ids);
INSERT INTO email_outbox (recipient_id, kind, entity_id)
SELECT
    rescuer_id,
    'listing_live',
    id
FROM
    cats
WHERE
    id = ANY (ids);
    RETURN jsonb_build_object('id', p ->> 'id');
END
$$;


--
-- Name: qitta_action(jsonb); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.qitta_action(p jsonb) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $_$
DECLARE
    uid uuid = auth.uid ();
    role_name app_role;
    op text = p ->> 'action';
    v_id uuid;
    cid uuid;
    target cats;
    app applications;
    prof jsonb;
    h jsonb;
    d jsonb;
    r jsonb;
    s jsonb;
    result jsonb = '{}';
    pair uuid;
    status_name text;
    body text;
    clauses jsonb;
    gate_reasons text[];
    checked date = (now() at time zone 'Asia/Dubai')::date;
BEGIN
    IF uid IS NULL THEN
        RAISE EXCEPTION 'securityError';
    END IF;
    SELECT
        ROLE
    INTO
        role_name
    FROM
        profiles
    WHERE
        id = uid
        AND deleted_at IS NULL;
    IF NOT found THEN
        RAISE EXCEPTION 'securityError';
    END IF;
    SELECT
        data
    INTO
        s
    FROM
        settings;
    PERFORM
        consume_rate ('actions', 120, 1);
    IF op IN ('set_settings', 'set_content', 'publish', 'approve_rescuer', 'resolve', 'pause_listing') AND role_name IS DISTINCT FROM 'admin' THEN
        RAISE EXCEPTION 'securityError';
    END IF;
    IF op = 'save_profile' THEN
        prof = p -> 'profile';
        IF coalesce((prof ->> 'adult')::boolean, FALSE) = FALSE OR coalesce((prof ->> 'consent')::boolean, FALSE) = FALSE OR coalesce((prof ->> 'netted')::boolean, FALSE) = FALSE OR coalesce((prof ->> 'pets_allowed')::boolean, FALSE) = FALSE OR length(coalesce(prof ->> 'relocation_plan', ''))<20 or length(coalesce(prof->>'experience','')) < 10 OR prof ->> 'emirate' NOT IN ('dubai', 'abu_dhabi', 'sharjah', 'ajman', 'ras_al_khaimah', 'fujairah', 'umm_al_quwain') OR length(coalesce(prof ->> 'full_name', '')) < 2 OR coalesce((prof ->> 'hours_alone')::int, -1)
            NOT BETWEEN 0 AND 24 THEN
            RAISE EXCEPTION 'profileIncomplete';
        END IF;
        INSERT INTO adopter_profiles
            VALUES (uid, prof, now())
        ON CONFLICT (id)
            DO UPDATE SET
                data = excluded.data,
                updated_at = now();
        UPDATE
            profiles
        SET
            adult = TRUE,
            consent_at = coalesce(consent_at, now()),
            full_name = prof ->> 'full_name'
        WHERE
            id = uid;
    ELSIF op = 'consent' THEN
        IF NOT coalesce((p ->> 'adult')::boolean, FALSE) OR NOT coalesce((p ->> 'consent')::boolean, FALSE) THEN
            RAISE EXCEPTION 'required';
        END IF;
        UPDATE
            profiles
        SET
            adult = TRUE,
            consent_at = now()
        WHERE
            id = uid;
    ELSIF op = 'save_cat' THEN
        cid = (p ->> 'id')::uuid;
        IF NOT is_public_cat (cid) THEN
            RAISE EXCEPTION 'securityError';
        END IF;
        IF EXISTS (
            SELECT
                1
            FROM
                saved_cats
            WHERE
                user_id = uid
                AND cat_id = cid) THEN
        DELETE FROM saved_cats
        WHERE user_id = uid
            AND cat_id = cid;
    ELSE
        INSERT INTO saved_cats
            VALUES (uid, cid);
    END IF;
ELSIF op = 'save_rescuer' THEN
    PERFORM
        consume_rate ('rescuers', 5, 60);
    r = p -> 'rescuer';
    IF length(coalesce(r ->> 'name', ''))<2 or length(coalesce(r->>'clinic','')) < 3 OR jsonb_array_length(coalesce(r -> 'emirates', '[]')) < 1 THEN
        RAISE EXCEPTION 'required';
    END IF;
    IF coalesce(r ->> 'whatsapp', '')!='' AND r ->> 'whatsapp' !~ '^\+9715\d{8}$' THEN
        RAISE EXCEPTION 'phoneError';
    END IF;
    IF (coalesce(r ->> 'instagram', '')!='' AND r ->> 'instagram' !~ '^https://') OR (coalesce(r ->> 'website', '')!='' AND r ->> 'website' !~ '^https://') THEN
        RAISE EXCEPTION 'required';
    END IF;
    INSERT INTO rescuers (id, name, name_ar, kind, emirates, instagram, website, clinic, whatsapp, whatsapp_public)
        VALUES (uid, r ->> 'name', r ->> 'name_ar', r ->> 'kind', ARRAY (
                SELECT
                    jsonb_array_elements_text(r -> 'emirates')),
                r ->> 'instagram',
                r ->> 'website',
                r ->> 'clinic',
                r ->> 'whatsapp',
                coalesce((r ->> 'whatsapp_public')::boolean, FALSE))
    ON CONFLICT (id)
        DO UPDATE SET
            name = excluded.name,
            name_ar = excluded.name_ar,
            kind = excluded.kind,
            emirates = excluded.emirates,
            instagram = excluded.instagram,
            website = excluded.website,
            clinic = excluded.clinic,
            whatsapp = excluded.whatsapp,
            whatsapp_public = excluded.whatsapp_public,
            status = CASE WHEN rescuers.status = 'approved' THEN
                'approved'
            ELSE
                'pending'
            END;
ELSIF op = 'save_listing' THEN
    RETURN save_listing_update (p);
ELSIF op = 'publish' THEN
    RETURN publish_pair (p, FALSE);
ELSIF op = 'coming_soon' THEN
    RETURN publish_pair (p, TRUE);
ELSIF op = 'pause_listing' THEN
    cid = (p ->> 'id')::uuid;
    PERFORM
        pause_pair (cid);
    result = jsonb_build_object('changed_cat_ids', to_jsonb (bond_ids (cid)));
ELSIF op = 'approve_rescuer' THEN
    RETURN review_rescuer (p);
ELSIF op = 'set_locale' THEN
    IF p ->> 'locale' NOT IN ('en', 'ar') THEN
        RAISE EXCEPTION 'required';
    END IF;
    UPDATE
        profiles
    SET
        locale = p ->> 'locale'
    WHERE
        id = uid;
ELSIF op = 'mark_read' THEN
    RETURN mark_application_read (p);
ELSIF op = 'apply' THEN
    PERFORM
        consume_rate ('applications', 6, 60);
    PERFORM
        pg_advisory_xact_lock(hashtextextended(uid::text, 0));
    IF NOT EXISTS (
        SELECT
            1
        FROM
            auth.users
        WHERE
            id = uid
            AND phone ~ '^(\+|00)?9715\d{8}$'
            AND phone_confirmed_at IS NOT NULL
            AND email_confirmed_at IS NOT NULL)
        OR NOT EXISTS (
            SELECT
                1
            FROM
                profiles
            WHERE
                id = uid
                AND adult
                AND consent_at IS NOT NULL) THEN
        RAISE EXCEPTION 'securityError';
END IF;
    SELECT
        data
    INTO
        prof
    FROM
        adopter_profiles
    WHERE
        id = uid;
    IF prof IS NULL THEN
        RAISE EXCEPTION 'saveProfileFirst';
    END IF;
    IF (
        SELECT
            count(*)
        FROM
            applications
        WHERE
            adopter_id = uid AND status IN ('pending', 'reviewing', 'approved')) >= (s ->> 'application_cap')::int THEN
        RAISE EXCEPTION 'applicationCap';
    END IF;
    cid = (p ->> 'cat_id')::uuid;
    SELECT
        *
    INTO
        target
    FROM
        cats
    WHERE
        id = cid
    FOR UPDATE;
    IF EXISTS (
        SELECT
            1
        FROM
            applications
        WHERE
            cat_id = ANY (array_remove(ARRAY[cid, nullif (target.data ->> 'bonded_id', '')::uuid], NULL))
            AND status IN ('approved', 'completed')) THEN
    RAISE EXCEPTION 'listingUnavailable';
END IF;
    IF target.rescuer_id = uid THEN
        RAISE EXCEPTION 'selfAdoption';
    END IF;
    IF target.id IS NULL OR NOT EXISTS (
        SELECT
            1
        FROM
            rescuers r
            JOIN profiles pr ON pr.id = r.id
        WHERE
            r.id = target.rescuer_id AND r.status = 'approved' AND pr.deleted_at IS NULL) OR (target.status = 'available' AND NOT cached_ready (target.id)) OR target.status NOT IN ('available', 'coming_soon') OR (target.status = 'coming_soon' AND NOT (s ->> 'coming_soon')::boolean) THEN
        RAISE EXCEPTION 'listingUnavailable';
    END IF;
    pair = nullif (target.data ->> 'bonded_id', '')::uuid;
    IF NOT publicly_visible (cid) THEN
        RAISE EXCEPTION 'listingUnavailable';
    END IF;
    IF pair IS NOT NULL AND NOT EXISTS (
        SELECT
            1
        FROM
            cats
        WHERE
            id = pair AND status IN ('available', 'coming_soon') AND data ->> 'bonded_id' = cid::text AND rescuer_id = target.rescuer_id) THEN
        RAISE EXCEPTION 'listingUnavailable';
    END IF;
    IF EXISTS (
        SELECT
            1
        FROM
            applications
        WHERE
            adopter_id = uid
            AND cat_id = ANY (array_remove(ARRAY[cid, pair], NULL))
            AND status NOT IN ('declined', 'withdrawn', 'cancelled', 'returned')) THEN
    RAISE EXCEPTION 'duplicate';
END IF;
    IF jsonb_array_length(p -> 'answers')
        NOT BETWEEN 2 AND 3 OR EXISTS (
        SELECT
            1
        FROM
            jsonb_array_elements_text(p -> 'answers') x
        WHERE
            length(x) < 10 OR length(x) > 2000) THEN
        RAISE EXCEPTION 'required';
    END IF;
INSERT INTO applications (cat_id, adopter_id, profile, answers)
    VALUES (cid, uid, prof, p -> 'answers')
RETURNING
    id
INTO
    v_id;
    result = jsonb_build_object('id', v_id);
ELSIF op IN ('message', 'change_application', 'withdraw', 'schedule', 'share_contact', 'agreement', 'confirm_agreement', 'handover', 'checkin', 'cancel_adoption', 'return_cat') THEN
    v_id = (p ->> 'id')::uuid;
    SELECT
        *
    INTO
        app
    FROM
        applications
    WHERE
        id = v_id;
    IF app.id IS NULL OR NOT can_access_app (v_id) THEN
        RAISE EXCEPTION 'securityError';
    END IF;
    -- Lock both cats in UUID order so bonded reservations cannot race or deadlock.
    SELECT
        *
    INTO
        target
    FROM
        cats
    WHERE
        id = app.cat_id;
    pair = nullif (target.data ->> 'bonded_id', '')::uuid;
    PERFORM
        1
    FROM
        cats
    WHERE
        id = ANY (array_remove(ARRAY[app.cat_id, pair], NULL))
    ORDER BY
        id
    FOR UPDATE;
    SELECT
        *
    INTO
        target
    FROM
        cats
    WHERE
        id = app.cat_id;
    SELECT
        *
    INTO
        app
    FROM
        applications
    WHERE
        id = v_id
    FOR UPDATE;
    IF op IN ('change_application', 'schedule', 'share_contact', 'handover', 'return_cat') AND target.rescuer_id != uid AND role_name IS DISTINCT FROM 'admin' THEN
        RAISE EXCEPTION 'securityError';
    END IF;
    IF op = 'cancel_adoption' THEN
        IF app.status != 'approved' THEN
            RAISE EXCEPTION 'securityError';
        END IF;
        UPDATE
            agreements
        SET
            voided_at = now(),
            void_reason =
            LEFT (coalesce(p ->> 'reason', 'Cancelled before handover'),
                2000)
        WHERE
            application_id = v_id
            AND voided_at IS NULL;
        UPDATE
            applications
        SET
            status = 'cancelled',
            closed_at = now(),
            updated_at = now(),
            note =
            LEFT (p ->> 'reason',
                2000)
        WHERE
            id = v_id;
        UPDATE
            cats c
        SET
            status = CASE WHEN EXISTS (
                SELECT
                    1
                FROM
                    rescuers
                WHERE
                    id = c.rescuer_id
                    AND status = 'approved')
                AND cardinality(health_errors (c.id, FALSE)) = 0
                AND EXISTS (
                    SELECT
                        1
                    FROM
                        health_records
                    WHERE
                        cat_id = c.id
                        AND verified_at IS NOT NULL) THEN
                'available'::cat_status
            WHEN c.status = 'coming_soon' THEN
                'coming_soon'::cat_status
            ELSE
                'paused'::cat_status
            END
        WHERE
            c.id = ANY (array_remove(ARRAY[target.id, pair], NULL));
        UPDATE
            reminders
        SET
            done_at = now()
        WHERE
            application_id = v_id
            AND done_at IS NULL;
        UPDATE
            email_outbox
        SET
            cancelled_at = now()
        WHERE
            entity_id = v_id
            AND kind = 'agreement'
            AND sent_at IS NULL;
    ELSIF op = 'return_cat' THEN
        IF app.status != 'completed' OR length(trim(coalesce(p ->> 'reason', ''))) < 5 THEN
            RAISE EXCEPTION 'required';
        END IF;
        UPDATE
            applications
        SET
            status = 'returned',
            returned_at = now(),
            closed_at = now(),
            updated_at = now(),
            note =
            LEFT (p ->> 'reason',
                2000)
        WHERE
            id = v_id;
        UPDATE
            agreements
        SET
            ended_at = now()
        WHERE
            application_id = v_id;
        UPDATE
            cats
        SET
            status = 'paused',
            adopted_at = NULL
        WHERE
            id = ANY (array_remove(ARRAY[target.id, pair], NULL));
        UPDATE
            health_records
        SET
            verified_at = NULL,
            verified_by = NULL
        WHERE
            cat_id = ANY (array_remove(ARRAY[target.id, pair], NULL));
        UPDATE
            reminders
        SET
            done_at = now()
        WHERE
            application_id = v_id
            AND done_at IS NULL;
    ELSIF op = 'message' THEN
        PERFORM
            consume_rate ('messages', 30, 1);
        IF NOT chat_accepts_messages (app.status) THEN
            RAISE EXCEPTION 'listingUnavailable';
        END IF;
        body = trim(coalesce(p ->> 'text', ''));
        IF body !~ '\S' OR char_length(body)
            NOT BETWEEN 1 AND 2000 THEN
            RAISE EXCEPTION 'validationError';
        END IF;
        IF NOT app.contact_shared THEN
            body = mask_contact (body);
        END IF;
        INSERT INTO messages (application_id, sender_id, text)
            VALUES (v_id, uid, body);
        IF body ~* '(for\s+sale|breeder|deposit|للبيع|عربون)' THEN
            INSERT INTO reports (reporter_id, target_id, target_type, reason)
                VALUES (uid, v_id, 'application', 'Auto flag');
        END IF;
    ELSIF op = 'change_application' THEN
        IF app.status NOT IN ('pending', 'reviewing') THEN
            RAISE EXCEPTION 'listingUnavailable';
        END IF;
        status_name = p ->> 'status';
        IF status_name NOT IN ('reviewing', 'approved', 'declined') THEN
            RAISE EXCEPTION 'listingUnavailable';
        END IF;
        IF status_name = 'approved' THEN
            IF NOT EXISTS (
                SELECT
                    1
                FROM
                    rescuers r
                    JOIN profiles pr ON pr.id = r.id
                WHERE
                    r.id = target.rescuer_id
                    AND r.status = 'approved'
                    AND pr.deleted_at IS NULL) THEN
            RAISE EXCEPTION 'listingUnavailable';
        END IF;
        IF target.status NOT IN ('available', 'coming_soon') OR EXISTS (
            SELECT
                1
            FROM
                applications
            WHERE
                cat_id = ANY (array_remove(ARRAY[target.id, pair], NULL)) AND id != v_id AND status IN ('approved', 'completed')) THEN
            RAISE EXCEPTION 'listingUnavailable';
        END IF;
        IF target.status = 'coming_soon' AND NOT (s ->> 'coming_soon')::boolean THEN
            RAISE EXCEPTION 'listingUnavailable';
        END IF;
        IF pair IS NOT NULL AND NOT EXISTS (
            SELECT
                1
            FROM
                cats
            WHERE
                id = pair AND status IN ('available', 'coming_soon') AND data ->> 'bonded_id' = target.id::text) THEN
            RAISE EXCEPTION 'listingUnavailable';
        END IF;
        UPDATE
            cats
        SET
            status = 'reserved'
        WHERE
            id = ANY (array_remove(ARRAY[target.id, pair], NULL))
            AND status = 'available';
        UPDATE
            applications
        SET
            status = 'declined',
            declined_at = now(),
            updated_at = now(),
            note = CASE WHEN (
                SELECT
                    locale
                FROM
                    profiles
                WHERE
                    id = applications.adopter_id) = 'ar' THEN
                'شكراً لاهتمامك. تم حجز القطة لبيت آخر. نأمل أن تجد رفيقك قريباً.'
            ELSE
                'Thank you for caring. This cat is now reserved for another home. Your companion is still out there.'
            END
        WHERE
            cat_id = ANY (array_remove(ARRAY[target.id, pair], NULL))
            AND id != v_id
            AND status IN ('pending', 'reviewing');
    END IF;
    UPDATE
        applications
    SET
        status = status_name,
        note =
    LEFT (p ->> 'note',
        2000),
    declined_at = CASE WHEN status_name = 'declined' THEN
        now()
    ELSE
        NULL
    END,
    updated_at = now()
WHERE
    id = v_id;
ELSIF op = 'withdraw' THEN
    IF app.adopter_id != uid OR app.status NOT IN ('pending', 'reviewing') THEN
        RAISE EXCEPTION 'securityError';
    END IF;
    UPDATE
        applications
    SET
        status = 'withdrawn',
        closed_at = now(),
        updated_at = now()
    WHERE
        id = v_id;
ELSIF op = 'schedule' THEN
    IF (p ->> 'time')::timestamptz < now() OR p ->> 'kind' NOT IN ('meet', 'home') OR app.status NOT IN ('pending', 'reviewing', 'approved') THEN
        RAISE EXCEPTION 'required';
    END IF;
    UPDATE
        applications
    SET
        scheduled_at = (p ->> 'time')::timestamptz,
        meeting_kind = p ->> 'kind',
        updated_at = now()
    WHERE
        id = v_id;
    INSERT INTO email_outbox (recipient_id, kind, entity_id, payload)
        VALUES (app.adopter_id, 'meeting', v_id, jsonb_build_object('at', p ->> 'time'));
ELSIF op = 'share_contact' THEN
    IF length(coalesce(p ->> 'contact', '')) < 3 OR length(p ->> 'contact') > 500 THEN
        RAISE EXCEPTION 'required';
    END IF;
    UPDATE
        applications
    SET
        contact_shared = TRUE,
        contact_text = p ->> 'contact'
    WHERE
        id = v_id;
ELSIF op = 'agreement' THEN
    RETURN sign_adoption (p);
ELSIF op = 'confirm_agreement' THEN
    RETURN confirm_adoption(p);
ELSIF op = 'handover' THEN
    IF app.status != 'approved' OR NOT EXISTS (
        SELECT
            1
        FROM
            agreements
        WHERE
            application_id = v_id AND voided_at IS NULL AND ended_at IS NULL
            AND (NOT requires_rescuer_confirmation OR rescuer_confirmed_at IS NOT NULL)) THEN
        RAISE EXCEPTION
            USING message = 'healthGate', detail = '["agreementRequired"]';
        END IF;
        IF NOT EXISTS (
            SELECT
                1
            FROM
                rescuers
            WHERE
                id = target.rescuer_id
                AND status = 'approved') THEN
        RAISE EXCEPTION 'listingUnavailable';
    END IF;
    foreach cid IN ARRAY bond_ids (target.id)
    LOOP
        SELECT
            array_agg(DISTINCT item)
        INTO
            gate_reasons
        FROM
            unnest(health_errors (cid, FALSE) || CASE WHEN NOT cached_ready (cid) THEN
        ARRAY['recordsVerification']
    ELSE
        '{}'::text[]
    END || CASE WHEN EXISTS (
        SELECT
            1
        FROM cats
        WHERE
            id = cid
            AND status != 'reserved') THEN
        ARRAY['reservationRequired']
    ELSE
        '{}'::text[]
    END) item;
        IF cardinality(gate_reasons) > 0 THEN
            RAISE EXCEPTION
                USING message = 'healthGate', detail = to_jsonb (gate_reasons)::text;
            END IF;
        END LOOP;
        UPDATE
            cats
        SET
            status = 'adopted',
            adopted_at = now()
        WHERE
            id = ANY (array_remove(ARRAY[target.id, pair], NULL));
        UPDATE
            applications
        SET
            status = 'completed',
            completed_at = now(),
            updated_at = now()
        WHERE
            id = v_id;
        INSERT INTO reminders (recipient_id, application_id, cat_id, kind, due_at)
            VALUES (app.adopter_id, v_id, target.id, 'annual_care', now() + interval '1 year');
        INSERT INTO reminders (recipient_id, application_id, cat_id, kind, due_at)
        SELECT
            app.adopter_id,
            v_id,
            target.id,
            v.kind,
            now() + v.days * interval '1 day'
        FROM (
            VALUES ('day3', 3),
                ('week2', 14),
                ('month3', 90)) v (kind, days);
        INSERT INTO reminders (recipient_id, application_id, cat_id, kind, due_at)
        SELECT
            app.adopter_id,
            v_id,
            c.id,
            'booster',
            (h.data ->> 'booster_due')::date - interval '14 days'
        FROM
            cats c
            JOIN health_records h ON h.cat_id = c.id
        WHERE
            c.id = ANY (array_remove(ARRAY[target.id, pair], NULL));
    ELSIF op = 'checkin' THEN
        IF app.adopter_id != uid OR app.status != 'completed' THEN
            RAISE EXCEPTION 'securityError';
        END IF;
        body = trim(p ->> 'body');
        IF char_length(body)
            NOT BETWEEN 10 AND 5000 THEN
            RAISE EXCEPTION 'validationError';
        END IF;
        IF nullif (p ->> 'photo', '') IS NOT NULL AND p ->> 'photo' NOT LIKE uid::text || '/' || v_id::text || '/%' THEN
            RAISE EXCEPTION 'photos';
        END IF;
        INSERT INTO checkins (application_id, body, photo, public, publication_requested, moderation_status)
            VALUES (v_id, body, p ->> 'photo', FALSE, coalesce((p ->> 'public')::boolean, FALSE), CASE WHEN coalesce((p ->> 'public')::boolean, FALSE) THEN
                    'pending'
                ELSE
                    'private'
                END);
        UPDATE
            reminders
        SET
            done_at = now()
        WHERE
            application_id = v_id
            AND due_at <= now()
            AND kind IN ('day3', 'week2', 'month3');
    END IF;
ELSIF op = 'report' THEN
    IF p ->> 'target_type' = 'application' AND NOT can_access_app ((p ->> 'target_id')::uuid) THEN
        RAISE EXCEPTION 'securityError';
    END IF;
    PERFORM
        consume_rate ('reports', 10, 60);
    IF p ->> 'target_type' NOT IN ('cat', 'rescuer', 'application', 'user') OR char_length(trim(p ->> 'reason'))
        NOT BETWEEN 3 AND 5000 THEN
        RAISE EXCEPTION 'validationError';
    END IF;
INSERT INTO reports (reporter_id, target_id, target_type, reason)
    VALUES (uid, nullif (p ->> 'target_id', '')::uuid, p ->> 'target_type', p ->> 'reason')
RETURNING
    id
INTO
    v_id;
    result = jsonb_build_object('id', v_id);
ELSIF op = 'moderate_tail' THEN
    IF role_name IS DISTINCT FROM 'admin' THEN
        RAISE EXCEPTION 'securityError';
    END IF;
    UPDATE
        checkins
    SET
        public = coalesce((p ->> 'approve')::boolean, FALSE)
        AND publication_requested,
        moderation_status = CASE WHEN coalesce((p ->> 'approve')::boolean, FALSE) THEN
            'approved'
        ELSE
            'rejected'
        END
    WHERE
        id = (p ->> 'id')::uuid;
ELSIF op = 'unpublish_tail' THEN
    IF NOT EXISTS (
        SELECT
            1
        FROM
            checkins k
            JOIN applications a ON a.id = k.application_id
        WHERE
            k.id = (p ->> 'id')::uuid
            AND (a.adopter_id = uid
                OR role_name = 'admin')) THEN
    RAISE EXCEPTION 'securityError';
END IF;
    UPDATE
        checkins
    SET
        public = FALSE,
        publication_requested = FALSE,
        moderation_status = 'private'
    WHERE
        id = (p ->> 'id')::uuid;
ELSIF op = 'resolve' THEN
    UPDATE
        reports
    SET
        resolved = TRUE
    WHERE
        id = (p ->> 'id')::uuid;
ELSIF op = 'set_settings' THEN
    d = s || (p -> 'settings');
    IF NOT media_quotas_valid (d) THEN
        RAISE EXCEPTION 'validationError';
    END IF;
    IF jsonb_typeof(d -> 'coming_soon') IS DISTINCT FROM 'boolean' THEN
        RAISE EXCEPTION 'required';
    END IF;
    IF (d ->> 'min_age_weeks')::int NOT BETWEEN 16 AND 52 OR (d ->> 'health_valid_days')::int NOT BETWEEN 1 AND 30 OR (d ->> 'recheck_days')::int NOT BETWEEN 1 AND 183 OR (d ->> 'application_cap')::int NOT BETWEEN 1 AND 10 OR (d ->> 'fee_cap')::numeric NOT BETWEEN 0 AND 5000 OR (d ->> 'waiting_days')::int NOT BETWEEN 1 AND 365 OR NOT (d ?& ARRAY['min_age_weeks', 'health_valid_days', 'recheck_days', 'application_cap', 'fee_cap', 'waiting_days', 'coming_soon']) THEN
        RAISE EXCEPTION 'required';
    END IF;
    UPDATE
        settings
    SET
        data = d;
ELSIF op = 'set_content' THEN
    IF p ->> 'key' NOT IN ('proof', 'uae', 'dubai', 'abu_dhabi', 'sharjah', 'ajman', 'ras_al_khaimah', 'fujairah', 'umm_al_quwain') OR length(coalesce(p ->> 'en', ''))<1 or length(coalesce(p->>'ar','')) < 1 THEN
        RAISE EXCEPTION 'required';
    END IF;
INSERT INTO content
    VALUES (p ->> 'key',
        LEFT (p ->> 'en', 20000),
        LEFT (p ->> 'ar', 20000), now())
ON CONFLICT (key)
    DO UPDATE SET
        en = excluded.en,
        ar = excluded.ar,
        updated_at = now();
ELSE
    RAISE EXCEPTION 'securityError';
END IF;
    RETURN result;
END
$_$;


--
-- Name: qitta_action_as(uuid, jsonb); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.qitta_action_as(actor_id uuid, p jsonb) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
    result jsonb;
    old_sub text = current_setting('request.jwt.claim.sub', TRUE);
    old_claims text = current_setting('request.jwt.claims', TRUE);
BEGIN
    IF actor_id IS NULL OR NOT EXISTS (
        SELECT
            1
        FROM
            profiles
        WHERE
            id = actor_id AND deleted_at IS NULL) THEN
        RAISE EXCEPTION 'securityError';
    END IF;
    PERFORM
        set_config('request.jwt.claim.sub', actor_id::text, TRUE);
    PERFORM
        set_config('request.jwt.claims', jsonb_build_object('sub', actor_id, 'role', 'authenticated')::text, TRUE);
    PERFORM
        set_config('qitta.email_queued', 'false', TRUE);
    result = qitta_action (p);
    result = result || jsonb_build_object('patch', action_delta (p, result), 'email_queued', coalesce(current_setting('qitta.email_queued', TRUE), 'false') = 'true');
    PERFORM
        set_config('request.jwt.claim.sub', coalesce(old_sub, ''), TRUE);
    PERFORM
        set_config('request.jwt.claims', coalesce(old_claims, '{}'), TRUE);
    RETURN result;
END
$$;


--
-- Name: qitta_admin_queue(text, timestamp with time zone, uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.qitta_admin_queue(queue text, before_at timestamp with time zone DEFAULT NULL::timestamp with time zone, before_id uuid DEFAULT NULL::uuid) RETURNS jsonb
    LANGUAGE plpgsql STABLE SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
    ids uuid[];
    app_ids uuid[];
    cat_ids uuid[];
    rescuer_ids uuid[];
    result jsonb = '{}';
    cursor_row jsonb;
    page_size constant integer = 20;
BEGIN
    IF NOT is_admin() THEN RAISE EXCEPTION 'securityError'; END IF;
    IF queue = 'stats' THEN
        RETURN jsonb_build_object('stats', jsonb_build_object(
            'listed', (SELECT count(*) FROM cats WHERE status IN ('available','reserved','coming_soon')),
            'adopted', (SELECT count(*) FROM cats WHERE status = 'adopted'),
            'avg', (SELECT round(avg(extract(epoch FROM (a.completed_at - coalesce(c.published_at,c.created_at))) / 86400))
                FROM applications a JOIN cats c ON c.id = a.cat_id WHERE a.status = 'completed'),
            'emirates', coalesce((SELECT jsonb_object_agg(emirate, total) FROM
                (SELECT data ->> 'emirate' emirate, count(*) total FROM cats
                 WHERE data ->> 'emirate' IS NOT NULL GROUP BY 1) counts), '{}')
        ));
    ELSIF queue = 'audit' THEN
        RETURN jsonb_build_object('audit', coalesce((SELECT jsonb_agg(jsonb_build_object(
            'at', created_at, 'action', action, 'actor', actor) ORDER BY id DESC)
            FROM (SELECT id,created_at,action,actor FROM audit_log ORDER BY id DESC LIMIT 80) entries), '[]'));
    ELSIF queue NOT IN ('rescuerQueue', 'listingQueue', 'flags', 'tails', 'applications') THEN
        RAISE EXCEPTION 'validationError';
    END IF;
    WITH candidates AS (
        SELECT id, created_at at FROM rescuers WHERE queue = 'rescuerQueue' AND status = 'pending'
        UNION ALL
        SELECT c.id, coalesce(u.submitted_at,c.created_at) at
        FROM cats c LEFT JOIN listing_updates u ON u.cat_id = c.id
        WHERE queue = 'listingQueue' AND (c.status IN ('in_review','paused','coming_soon') OR u.cat_id IS NOT NULL)
        UNION ALL
        SELECT id, created_at FROM reports WHERE queue = 'flags' AND NOT resolved
        UNION ALL
        SELECT id, created_at FROM checkins WHERE queue = 'tails' AND publication_requested
          AND moderation_status IN ('pending','approved')
        UNION ALL
        SELECT id, created_at FROM applications WHERE queue = 'applications'
    ), page AS MATERIALIZED (
        SELECT id, at FROM candidates
        WHERE before_at IS NULL OR (at,id) < (before_at,before_id)
        ORDER BY at DESC, id DESC LIMIT page_size + 1
    )
    SELECT (SELECT array_agg(id ORDER BY at DESC,id DESC) FROM page),
           (SELECT jsonb_build_object('before_at',at,'before_id',id) FROM page
            ORDER BY at DESC,id DESC OFFSET page_size - 1 LIMIT 1)
    INTO ids, cursor_row;
    IF coalesce(cardinality(ids),0) <= page_size THEN cursor_row = NULL; END IF;
    ids = ids[1:page_size];

    IF queue = 'rescuerQueue' THEN
        rescuer_ids = ids;
    ELSIF queue = 'listingQueue' THEN
        SELECT array_agg(DISTINCT cid) INTO cat_ids FROM
            (SELECT unnest(bond_ids(id)) cid FROM unnest(ids) id) cats_in_pair;
    ELSIF queue = 'flags' THEN
        SELECT jsonb_agg(to_jsonb(r) ORDER BY r.created_at DESC,r.id DESC),
            array_agg(r.target_id) FILTER (WHERE r.target_type = 'application'),
            array_agg(r.target_id) FILTER (WHERE r.target_type = 'cat'),
            array_agg(r.target_id) FILTER (WHERE r.target_type IN ('rescuer','user'))
        INTO result, app_ids, cat_ids, rescuer_ids FROM reports r WHERE r.id = ANY(ids);
        result = jsonb_build_object('reports', coalesce(result,'[]'));
    ELSIF queue = 'tails' THEN
        SELECT jsonb_agg(to_jsonb(k) ORDER BY k.created_at DESC,k.id DESC), array_agg(k.application_id)
        INTO result, app_ids FROM checkins k WHERE k.id = ANY(ids);
        result = jsonb_build_object('checkins',coalesce(result,'[]'));
    ELSE
        app_ids = ids;
    END IF;
    IF app_ids IS NOT NULL THEN
        result = result || jsonb_build_object('apps', coalesce((SELECT jsonb_agg(application_summary(a,auth.uid())
            ORDER BY a.created_at DESC,a.id DESC) FROM applications a WHERE a.id = ANY(app_ids)), '[]'));
        cat_ids = coalesce(cat_ids,'{}') || ARRAY(SELECT a.cat_id FROM applications a WHERE a.id = ANY(app_ids));
    END IF;
    IF cat_ids IS NOT NULL THEN
        result = result || jsonb_build_object('cats',coalesce((SELECT jsonb_agg(cat_projection(c.id,TRUE))
            FROM cats c WHERE c.id = ANY(cat_ids)), '[]'));
        rescuer_ids = coalesce(rescuer_ids,'{}') || ARRAY(SELECT c.rescuer_id FROM cats c WHERE c.id = ANY(cat_ids));
    END IF;
    IF rescuer_ids IS NOT NULL THEN
        result = result || jsonb_build_object('rescuers',coalesce((SELECT jsonb_agg(to_jsonb(r)
            ORDER BY r.created_at DESC,r.id DESC) FROM rescuers r WHERE r.id = ANY(rescuer_ids)), '[]'));
    END IF;
    RETURN result || jsonb_build_object('next', cursor_row);
END
$$;


--
-- Name: qitta_agreement_terms(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.qitta_agreement_terms() RETURNS jsonb
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
    SELECT
        jsonb_build_object('version', v.version, 'en', v.en, 'ar', v.ar)
    FROM
        agreement_configuration c
        JOIN agreement_versions v ON v.version = c.current_version
    WHERE
        c.singleton
$$;


--
-- Name: qitta_application(uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.qitta_application(aid uuid) RETURNS jsonb
    LANGUAGE plpgsql STABLE SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
    result jsonb;
    cat_ids uuid[];
    thread jsonb;
BEGIN
    IF NOT can_access_app(aid) THEN RAISE EXCEPTION 'securityError'; END IF;
    SELECT application_summary(a, auth.uid()), bond_ids(a.cat_id) INTO result, cat_ids
    FROM applications a WHERE a.id = aid;
    thread = qitta_messages(aid);
    RETURN jsonb_build_object(
        'application', result || jsonb_build_object('messages', thread -> 'messages',
            'has_older_messages', thread -> 'has_older_messages'),
        'cats', (SELECT jsonb_agg(cat_projection(c.id, c.rescuer_id = auth.uid() OR is_admin()))
            FROM cats c WHERE c.id = ANY(cat_ids)),
        'cat_statuses', (SELECT jsonb_agg(jsonb_build_object('id', c.id, 'status', c.status))
            FROM cats c WHERE c.id = ANY(cat_ids)),
        'checkins', coalesce((SELECT jsonb_agg(to_jsonb(k) ORDER BY k.created_at DESC)
            FROM checkins k WHERE k.application_id = aid), '[]')
    );
END
$$;


--
-- Name: qitta_catalogue(jsonb); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.qitta_catalogue(filters jsonb DEFAULT '{}'::jsonb) RETURNS jsonb
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
    WITH config AS (
        SELECT data, (now() AT TIME ZONE 'Asia/Dubai')::date today,
            least(greatest(coalesce((filters ->> 'offset')::integer, 0), 0), 1000000) start_at,
            12 page_size
        FROM settings
    ), candidates AS MATERIALIZED (
        SELECT c.id, c.rescuer_id, coalesce(c.published_at, c.created_at) listed_at,
            coalesce(c.published_at, c.created_at) <= config.today
                - (config.data ->> 'waiting_days')::integer AS waiting
        FROM cats c CROSS JOIN config
        WHERE c.status IN ('available', 'reserved', 'coming_soon')
          AND (filters ->> 'emirate' IS NULL OR c.data ->> 'emirate' = filters ->> 'emirate')
          AND (filters ->> 'sex' IS NULL OR c.data ->> 'sex' = filters ->> 'sex')
          AND CASE filters ->> 'age'
            WHEN 'kitten' THEN (c.data ->> 'dob')::date > config.today - interval '1 year'
            WHEN 'adult' THEN (c.data ->> 'dob')::date <= config.today - interval '1 year'
                AND (c.data ->> 'dob')::date > config.today - interval '7 years'
            WHEN 'senior' THEN (c.data ->> 'dob')::date <= config.today - interval '7 years'
            ELSE TRUE END
          AND (filters ->> 'tab' IS DISTINCT FROM 'bonded' OR nullif(c.data ->> 'bonded_id', '') IS NOT NULL)
          AND (filters ->> 'tab' IS DISTINCT FROM 'waiting' OR coalesce(c.published_at,c.created_at)
                <= config.today - (config.data ->> 'waiting_days')::integer)
          AND (filters ->> 'maxFee' IS NULL OR coalesce((c.data ->> 'fee')::numeric, 0) <= (filters ->> 'maxFee')::numeric)
          AND (filters ->> 'special' IS DISTINCT FROM 'true' OR (c.data -> 'tags') ? 'special')
          AND (filters -> 'tags' IS NULL OR (c.data -> 'tags') @> (filters -> 'tags'))
          AND (filters ->> 'query' IS NULL OR strpos(lower(concat_ws(' ', c.data ->> 'name', c.data ->> 'name_ar')),
                lower(filters ->> 'query')) > 0)
          AND (filters ->> 'travel' IS DISTINCT FROM 'true' OR EXISTS (
              SELECT 1 FROM health_records h WHERE h.cat_id = c.id
                AND nullif(h.data ->> 'chip_date', '') <= nullif(h.data ->> 'rabies_date', '')
          ))
          AND publicly_visible(c.id)
        ORDER BY
          CASE WHEN filters ->> 'sort' = 'longest' THEN coalesce(c.published_at,c.created_at) END ASC,
          waiting DESC, listed_at DESC, c.id DESC
        LIMIT (SELECT page_size + 1 FROM config) OFFSET (SELECT start_at FROM config)
    ), page AS (
        SELECT * FROM candidates LIMIT (SELECT page_size FROM config)
    )
    SELECT jsonb_build_object(
        'cats', coalesce((SELECT jsonb_agg(cat_projection(id, FALSE) ORDER BY
            CASE WHEN filters ->> 'sort' = 'longest' THEN listed_at END ASC,
            waiting DESC, listed_at DESC, id DESC) FROM page), '[]'),
        'rescuers', coalesce((SELECT jsonb_agg(rescuer_card(r)) FROM rescuers r
            WHERE r.id IN (SELECT rescuer_id FROM page)), '[]'),
        'next_offset', CASE WHEN (SELECT count(*) FROM candidates) > config.page_size
            THEN config.start_at + config.page_size END,
        'settings', config.data,
        'content', coalesce((SELECT jsonb_object_agg(key, jsonb_build_object('en', en, 'ar', ar)) FROM content), '{}')
    ) FROM config
$$;


--
-- Name: qitta_export(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.qitta_export() RETURNS jsonb
    LANGUAGE plpgsql STABLE SECURITY DEFINER
    SET search_path TO 'public'
    AS $$declare uid uuid=auth.uid();begin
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


--
-- Name: qitta_messages(uuid, timestamp with time zone, uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.qitta_messages(aid uuid, before_at timestamp with time zone DEFAULT NULL::timestamp with time zone, before_id uuid DEFAULT NULL::uuid) RETURNS jsonb
    LANGUAGE plpgsql STABLE SECURITY DEFINER
    SET search_path TO 'public'
    AS $$declare result jsonb;begin
 if not can_access_app(aid) then raise exception 'securityError';end if;
 with page as(select * from messages m where m.application_id=aid and (before_at is null or (m.created_at,m.id)<(before_at,coalesce(before_id,'ffffffff-ffff-ffff-ffff-ffffffffffff'::uuid))) order by m.created_at desc,m.id desc limit 51), visible as(select * from page order by created_at desc,id desc limit 50)
 select jsonb_build_object('messages',coalesce((select jsonb_agg(to_jsonb(v) order by created_at,id) from visible v),'[]'),'has_older_messages',(select count(*)>50 from page)) into result;return result;end$$;


--
-- Name: qitta_public_cat(uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.qitta_public_cat(cid uuid) RETURNS jsonb
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
    SELECT
        cat_projection (cid, FALSE)
    WHERE
        publicly_visible (cid)
$$;


--
-- Name: qitta_public_listing(uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.qitta_public_listing(cid uuid) RETURNS jsonb
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
    SELECT jsonb_build_object('cat', cat,
        'rescuers', coalesce((SELECT jsonb_agg(rescuer_card(r)) FROM rescuers r
            WHERE r.id = (cat ->> 'rescuer_id')::uuid AND r.status = 'approved'), '[]'))
    FROM (SELECT qitta_public_cat(cid) cat) result
$$;


--
-- Name: qitta_rescuer_contact(uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.qitta_rescuer_contact(rid uuid) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $_$
DECLARE
    phone text;
BEGIN
    IF NOT EXISTS (
        SELECT
            1
        FROM
            profiles
        WHERE
            id = auth.uid ()
            AND deleted_at IS NULL) THEN
    RAISE EXCEPTION 'securityError';
END IF;
    SELECT
        whatsapp
    INTO
        phone
    FROM
        rescuers r
        JOIN profiles p ON p.id = r.id
    WHERE
        r.id = rid
        AND r.status = 'approved'
        AND r.whatsapp_public
        AND p.deleted_at IS NULL
        AND r.whatsapp ~ '^\+9715\d{8}$';
    IF phone IS NULL THEN
        RAISE EXCEPTION 'contactUnavailable';
    END IF;
    PERFORM consume_rate('rescuer_contact_hour', 20, 60);
    PERFORM consume_rate('rescuer_contact_day', 60, 1440);
    RETURN jsonb_build_object('whatsapp', phone);
END
$_$;


--
-- Name: qitta_tails(integer, timestamp with time zone, uuid, uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.qitta_tails(page_size integer DEFAULT 6, before_at timestamp with time zone DEFAULT NULL::timestamp with time zone, before_id uuid DEFAULT NULL::uuid, cat_filter uuid DEFAULT NULL::uuid) RETURNS jsonb
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
    WITH page AS (
        SELECT
            k.id,
            k.body,
            k.photo,
            k.created_at,
            a.cat_id,
            c.data ->> 'name' cat_name,
            c.data ->> 'name_ar' cat_name_ar
        FROM
            checkins k
            JOIN applications a ON a.id = k.application_id
            JOIN cats c ON c.id = a.cat_id
        WHERE
            k.public
            AND k.publication_requested
            AND k.moderation_status = 'approved'
            AND a.status = 'completed'
            AND (cat_filter IS NULL
                OR a.cat_id = cat_filter)
            AND (before_at IS NULL
                OR (k.created_at,
                    k.id) < (before_at,
                    coalesce(before_id, 'ffffffff-ffff-ffff-ffff-ffffffffffff'::uuid)))
        ORDER BY
            k.created_at DESC,
            k.id DESC
        LIMIT least (greatest (page_size, 1), 20) + 1
),
visible AS (
    SELECT
        *
    FROM
        page
    ORDER BY
        created_at DESC,
        id DESC
    LIMIT least (greatest (page_size, 1), 20))
SELECT
    jsonb_build_object('happy_tails', coalesce((
            SELECT
                jsonb_agg(to_jsonb (v)
            ORDER BY created_at DESC, id DESC)
            FROM visible v), '[]'), 'has_more', (
        SELECT
            count(*) > least (greatest (page_size, 1), 20)
        FROM page))
$$;


--
-- Name: qitta_workspace(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.qitta_workspace() RETURNS jsonb
    LANGUAGE plpgsql STABLE SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
    uid uuid = auth.uid();
BEGIN
    IF NOT EXISTS (SELECT 1 FROM profiles WHERE id = uid AND deleted_at IS NULL) THEN
        RAISE EXCEPTION 'securityError';
    END IF;
    RETURN (
        WITH own_apps AS MATERIALIZED (
            SELECT id, cat_id FROM applications WHERE adopter_id = uid
            UNION
            SELECT a.id, a.cat_id FROM cats c JOIN applications a ON a.cat_id = c.id
            WHERE c.rescuer_id = uid
        ), relevant_cats AS MATERIALIZED (
            SELECT id FROM cats WHERE rescuer_id = uid
            UNION SELECT unnest(bond_ids(cat_id)) FROM own_apps
            UNION SELECT sc.cat_id FROM saved_cats sc
                WHERE sc.user_id = uid AND qitta_public_cat(sc.cat_id) IS NOT NULL
        )
        SELECT jsonb_build_object(
            'cats', coalesce((SELECT jsonb_agg(cat_projection(c.id, c.rescuer_id = uid))
                FROM relevant_cats rc JOIN cats c ON c.id = rc.id), '[]'),
            'rescuers', coalesce((SELECT jsonb_agg(CASE WHEN r.id = uid THEN to_jsonb(r) ELSE rescuer_card(r) END)
                FROM rescuers r WHERE r.id = uid OR r.id IN
                    (SELECT c.rescuer_id FROM relevant_cats rc JOIN cats c ON c.id = rc.id)), '[]'),
            'profile', (SELECT data FROM adopter_profiles WHERE id = uid),
            'apps', coalesce((SELECT jsonb_agg(application_summary(a, uid) ORDER BY a.created_at DESC, a.id DESC)
                FROM own_apps o JOIN applications a ON a.id = o.id), '[]'),
            'saved', coalesce((SELECT jsonb_agg(cat_id) FROM saved_cats WHERE user_id = uid), '[]'),
            'checkins', coalesce((SELECT jsonb_agg(to_jsonb(k) ORDER BY k.created_at DESC)
                FROM own_apps o JOIN checkins k ON k.application_id = o.id), '[]'),
            'reminders', coalesce((SELECT jsonb_agg(to_jsonb(r)) FROM reminders r
                WHERE recipient_id = uid AND done_at IS NULL), '[]')
        )
    );
END
$$;


--
-- Name: queue_due_chats(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.queue_due_chats() RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
    recipient_row record;
BEGIN
    FOR recipient_row IN
    SELECT
        r.application_id,
        r.user_id
    FROM
        application_reads r
        JOIN applications a ON a.id = r.application_id
        JOIN cats c ON c.id = a.cat_id
    WHERE
        chat_accepts_messages (a.status)
        AND r.user_id IN (a.adopter_id, c.rescuer_id)
        AND (r.last_delivered_at IS NULL
            OR r.last_delivered_at <= now() - interval '30 minutes')
        AND EXISTS (
            SELECT
                1
            FROM
                messages m
            WHERE
                m.application_id = r.application_id
                AND m.sender_id != r.user_id
                AND m.message_no > greatest (r.last_read_no, r.notified_no))
        AND NOT EXISTS (
            SELECT
                1
            FROM
                email_outbox e
            WHERE
                e.entity_id = r.application_id
                AND e.recipient_id = r.user_id
                AND e.kind = 'unread_chat'
                AND e.sent_at IS NULL
                AND e.cancelled_at IS NULL)
    ORDER BY
        r.last_delivered_at NULLS FIRST,
        r.application_id,
        r.user_id
    LIMIT 100 LOOP
        PERFORM
            enqueue_unread_email (recipient_row.application_id, recipient_row.user_id);
    END LOOP;
END
$$;


--
-- Name: refresh_cat_health(uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.refresh_cat_health(cid uuid) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
    h jsonb;
    s jsonb;
BEGIN
    SELECT
        data
    INTO
        h
    FROM
        health_records
    WHERE
        cat_id = cid;
    IF h IS NULL THEN
        RETURN;
    END IF;
    SELECT
        data
    INTO
        s
    FROM
        settings;
    INSERT INTO cat_health_cache
    VALUES
        (cid, health_errors (cid, FALSE), health_errors (cid, TRUE), least (nullif (h ->> 'booster_due', '')::date,nullif(h->>'checked_at','')::date + (s ->> 'recheck_days')::integer, CASE WHEN NOT coalesce((h ->> 'neutered')::boolean, FALSE) THEN
                    nullif (h ->> 'spay_by', '')::date
                ELSE
                    'infinity'::date
                END),
            (now() at time zone 'Asia/Dubai')::date)
    ON CONFLICT (cat_id)
        DO UPDATE SET
            errors = excluded.errors,
            publish_errors = excluded.publish_errors,
            valid_until = excluded.valid_until,
            checked_on = excluded.checked_on;
END
$$;


--
-- Name: refresh_health_trigger(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.refresh_health_trigger() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
    cid uuid;
BEGIN
    IF TG_TABLE_NAME = 'settings' THEN
        IF (OLD.data - ARRAY['media_hour_limit', 'media_day_limit']) IS NOT DISTINCT FROM (NEW.data - ARRAY['media_hour_limit', 'media_day_limit']) THEN
            RETURN NEW;
        END IF;
        FOR cid IN
        SELECT
            id
        FROM
            cats
        ORDER BY
            id LOOP
                PERFORM
                    refresh_cat_health (cid);
            END LOOP;
    ELSIF TG_TABLE_NAME = 'cats' THEN
        PERFORM
            refresh_cat_health (NEW.id);
    ELSE
        PERFORM
            refresh_cat_health (coalesce(NEW.cat_id, OLD.cat_id));
    END IF;
    RETURN coalesce(new, old);
END
$$;


--
-- Name: rescuers; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.rescuers (
    id uuid NOT NULL,
    name text NOT NULL,
    name_ar text DEFAULT ''::text,
    kind text NOT NULL,
    emirates text[] NOT NULL,
    instagram text DEFAULT ''::text,
    website text DEFAULT ''::text,
    clinic text NOT NULL,
    whatsapp text DEFAULT ''::text,
    whatsapp_public boolean DEFAULT false NOT NULL,
    status text DEFAULT 'pending'::text NOT NULL,
    approved_by uuid,
    approved_at timestamp with time zone,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT rescuers_kind_check CHECK ((kind = ANY (ARRAY['individual'::text, 'group'::text]))),
    CONSTRAINT rescuers_status_check CHECK ((status = ANY (ARRAY['pending'::text, 'approved'::text, 'rejected'::text])))
);


--
-- Name: rescuer_card(public.rescuers); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.rescuer_card(r public.rescuers) RETURNS jsonb
    LANGUAGE sql IMMUTABLE
    SET search_path TO 'public'
    AS $$
    SELECT to_jsonb(r) - ARRAY['whatsapp', 'clinic', 'approved_by', 'approved_at']
$$;


--
-- Name: review_listing_text(jsonb); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.review_listing_text(listing jsonb) RETURNS jsonb
    LANGUAGE plpgsql IMMUTABLE
    SET search_path TO 'public'
    AS $$
DECLARE
    item text;
    original text;
    masked text;
    media jsonb = '[]';
    photo jsonb;
    flagged boolean = FALSE;
    keywords text = '(for\s+sale|breeder|deposit|للبيع|عربون|wa\.me|(?:aed\s*[0-9]+|[0-9]+\s*(?:aed|درهم))[^.!؟\n]{0,36}(?:reserv|hold|حجز)|(?:reserv|حجز)[^.!؟\n]{0,36}(?:aed\s*[0-9]+|[0-9]+\s*(?:aed|درهم)))';
BEGIN
    FOREACH item IN ARRAY ARRAY['name','name_ar','story_en','story_ar','medical_en','medical_ar'] LOOP
        original = listing ->> item;
        masked = mask_contact(original);
        IF masked IS DISTINCT FROM normalize_contact_digits(original) THEN
            listing = jsonb_set(listing, ARRAY[item], to_jsonb(masked));
            flagged = TRUE;
        END IF;
        flagged = flagged OR coalesce(normalize_contact_digits(original) ~* keywords, FALSE);
    END LOOP;
    FOR photo IN SELECT * FROM jsonb_array_elements(coalesce(listing -> 'photos', '[]')) LOOP
        FOREACH item IN ARRAY ARRAY['alt_en','alt_ar'] LOOP
            original = photo ->> item;
            masked = mask_contact(original);
            IF masked IS DISTINCT FROM normalize_contact_digits(original) THEN
                photo = jsonb_set(photo, ARRAY[item], to_jsonb(masked));
                flagged = TRUE;
            END IF;
            flagged = flagged OR coalesce(normalize_contact_digits(original) ~* keywords, FALSE);
        END LOOP;
        media = media || jsonb_build_array(photo);
    END LOOP;
    RETURN jsonb_build_object('listing', jsonb_set(listing, '{photos}', media), 'flagged', flagged);
END
$$;


--
-- Name: review_rescuer(jsonb); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.review_rescuer(p jsonb) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
    rid uuid = (p ->> 'id')::uuid;
    ok boolean = (p ->> 'approve')::boolean;
    ROW record;
BEGIN
    IF NOT is_admin () THEN
        RAISE EXCEPTION 'securityError';
    END IF;
    IF NOT EXISTS(SELECT 1 FROM rescuers WHERE id=rid) THEN RAISE EXCEPTION 'rescuerApplicationMissing'; END IF;
    PERFORM
        1
    FROM
        profiles
    WHERE
        id = rid
    FOR UPDATE;
    PERFORM
        1
    FROM
        cats
    WHERE
        rescuer_id = rid
    ORDER BY
        id
    FOR UPDATE;
    UPDATE
        rescuers
    SET
        status = CASE WHEN ok THEN
            'approved'
        ELSE
            'rejected'
        END,
        approved_by = auth.uid (),
        approved_at = now()
    WHERE
        id = rid;
    UPDATE
        profiles
    SET
        ROLE = CASE WHEN ok THEN
            'rescuer'::app_role
        ELSE
            'adopter'::app_role
        END
    WHERE
        id = rid
        AND ROLE != 'admin';
    IF NOT ok THEN
        UPDATE
            cats
        SET
            status = 'paused'
        WHERE
            rescuer_id = rid
            AND status != 'adopted';
        FOR ROW IN
        SELECT
            a.id
        FROM
            applications a
            JOIN cats c ON c.id = a.cat_id
        WHERE
            c.rescuer_id = rid
            AND a.status IN ('pending', 'reviewing', 'approved')
        ORDER BY
            a.id
        FOR UPDATE
            OF a LOOP
                UPDATE
                    agreements
                SET
                    voided_at = now(),
                    void_reason = 'Rescuer approval withdrawn'
                WHERE
                    application_id = row.id
                    AND voided_at IS NULL;
                UPDATE
                    applications
                SET
                    status = 'cancelled',
                    closed_at = now(),
                    updated_at = now(),
                    note = CASE WHEN (
                        SELECT
                            locale
                        FROM
                            profiles
                        WHERE
                            id = adopter_id) = 'ar' THEN
                        'تم إيقاف المنقذ مؤقتاً. أُغلق طلبك ويمكنك التقديم لقط آخر.'
                    ELSE
                        'This rescuer is no longer approved. Your application is closed and you can apply for another cat.'
                    END
                WHERE
                    id = row.id;
                UPDATE
                    reminders
                SET
                    done_at = now()
                WHERE
                    application_id = row.id
                    AND done_at IS NULL;
                UPDATE
                    email_outbox
                SET
                    cancelled_at = now()
                WHERE
                    entity_id = row.id
                    AND kind = 'agreement'
                    AND sent_at IS NULL;
            END LOOP;
    END IF;
    INSERT INTO email_outbox (recipient_id, kind, entity_id)
        VALUES (rid, 'rescuer_review', rid);
    RETURN jsonb_build_object('id', rid);
END
$$;


--
-- Name: run_maintenance(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.run_maintenance() RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
    health jsonb;
    retention jsonb;
BEGIN
    health = maintenance_health (NULL, 50);
    PERFORM
        maintenance_media (NULL, 50);
    PERFORM
        maintenance_reminders (50);
    retention = maintenance_retention (100);
    PERFORM
        queue_due_chats ();
    RETURN health || retention || jsonb_build_object('paused', health -> 'paused');
END
$$;


--
-- Name: save_listing_update(jsonb); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.save_listing_update(p jsonb) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
    uid uuid = auth.uid ();
    cid uuid;
    d jsonb;
    h jsonb;
    s jsonb;
    target cats;
    old_data jsonb;
    keep_live boolean = FALSE;
    review_copy jsonb;
    pair uuid;
    body text;
    result jsonb;
    checked date = (now() at time zone 'Asia/Dubai')::date;
BEGIN
    SELECT
        data
    INTO
        s
    FROM
        settings;
    PERFORM
        consume_rate ('listings', 15, 60);
    IF NOT EXISTS (
        SELECT
            1
        FROM
            rescuers
        WHERE
            id = uid
            AND status = 'approved') THEN
    RAISE EXCEPTION 'securityError';
END IF;
    d = p -> 'cat';
    cid = (d ->> 'id')::uuid;
    h = (d -> 'health') - 'verified_at' - 'verified_by';
    foreach body IN ARRAY ARRAY[h ->> 'passport_path', h ->> 'certificate_path'] LOOP
        IF coalesce(body, '')!='' AND body NOT LIKE uid::text || '/' || cid::text || '/%' THEN
            RAISE EXCEPTION 'documents';
        END IF;
    END LOOP;
    d = (
        SELECT
            jsonb_object_agg(key, value)
        FROM
            jsonb_each(d)
        WHERE
            key = ANY (ARRAY['name', 'name_ar', 'dob', 'estimated', 'sex', 'colour', 'type', 'emirate', 'area', 'tags', 'story_en', 'story_ar', 'medical_en', 'medical_ar', 'fee', 'photos', 'video_url', 'bonded_id', 'ready_from']));
    IF EXISTS (
        SELECT
            1
        FROM
            cats
        WHERE
            id = cid
            AND rescuer_id != uid) THEN
    RAISE EXCEPTION 'securityError';
END IF;
    PERFORM
        1
    FROM
        media_assets
    WHERE
        owner_id = uid
        AND cat_id = cid
    ORDER BY
        path
    FOR UPDATE;
    PERFORM
        1
    FROM
        cats
    WHERE
        id = ANY (bond_ids (cid))
    ORDER BY
        id
    FOR UPDATE;
    SELECT
        *
    INTO
        target
    FROM
        cats
    WHERE
        id = cid
    FOR UPDATE;
    IF target.id IS NOT NULL THEN
        SELECT
            jsonb_object_agg(key, value)
        INTO
            old_data
        FROM
            jsonb_each(target.data)
        WHERE
            key = ANY (ARRAY['name', 'name_ar', 'dob', 'estimated', 'sex', 'colour', 'type', 'emirate', 'area', 'tags', 'story_en', 'story_ar', 'medical_en', 'medical_ar', 'fee', 'photos', 'video_url', 'bonded_id', 'ready_from']);
        IF target.status = 'adopted' THEN
            RAISE EXCEPTION 'listingUnavailable';
        END IF;
        keep_live = target.status IN ('available', 'reserved')
            AND EXISTS (SELECT 1 FROM health_records WHERE cat_id = cid AND verified_at IS NOT NULL)
            AND (old_data - ARRAY['name', 'name_ar', 'story_en', 'story_ar', 'medical_en', 'medical_ar', 'bonded_id'])
              = (d - ARRAY['name', 'name_ar', 'story_en', 'story_ar', 'medical_en', 'medical_ar', 'bonded_id'])
            AND coalesce(old_data ->> 'bonded_id', '') = coalesce(d ->> 'bonded_id', '');
        IF target.status = 'reserved' AND NOT keep_live THEN
            RAISE EXCEPTION 'reservedEditConflict';
        END IF;
    END IF;
    IF length(coalesce(d ->> 'name', ''))<1 or(length(coalesce(d->>'story_en','')) < 1 AND length(coalesce(d ->> 'story_ar', ''))<1) or d->>'emirate' not in ('dubai','abu_dhabi','sharjah','ajman','ras_al_khaimah','fujairah','umm_al_quwain') or length(coalesce(d->>'area','')) > 100 THEN
        RAISE EXCEPTION 'required';
    END IF;
    IF jsonb_array_length(coalesce(d -> 'photos', '[]')) > 8 OR coalesce((d ->> 'fee')::numeric, 0)
        NOT BETWEEN 0 AND (s ->> 'fee_cap')::numeric THEN
        RAISE EXCEPTION 'fee';
    END IF;
    IF EXISTS (
        SELECT
            1
        FROM
            jsonb_array_elements(coalesce(d -> 'photos', '[]')) f
        WHERE
            NOT valid_cat_media_url (f ->> 'url', uid, cid, FALSE)
            OR (coalesce(f ->> 'alt_en', '')=''
                    AND coalesce(f ->> 'alt_ar', '')='')) THEN
                RAISE EXCEPTION 'photos';
END IF;
    IF nullif (d ->> 'video_url', '') IS NOT NULL AND NOT valid_cat_media_url (d ->> 'video_url', uid, cid, TRUE) THEN
        RAISE EXCEPTION 'photos';
    END IF;
    pair = nullif (d ->> 'bonded_id', '')::uuid;
    IF EXISTS (
        SELECT
            1
        FROM
            cats old
            JOIN applications a ON (a.cat_id = OLD.id
                    OR a.cat_id = nullif (OLD.data ->> 'bonded_id', '')::uuid) where old.id=cid and a.status in ('approved','completed') and coalesce(old.data->>'bonded_id','') IS DISTINCT FROM coalesce(d ->> 'bonded_id', '')) THEN
                RAISE EXCEPTION 'securityError';
END IF;
    IF NOT keep_live AND pair IS NOT NULL AND (pair = cid OR NOT EXISTS (
        SELECT
            1
        FROM
            cats
        WHERE
            id = pair AND rescuer_id = uid AND status NOT IN ('reserved', 'adopted') AND (nullif (data ->> 'bonded_id', '') IS NULL OR data ->> 'bonded_id' = cid::text))) THEN
        RAISE EXCEPTION 'securityError';
    END IF;
    review_copy = review_listing_text(d);
    d = review_copy -> 'listing';
    IF coalesce((review_copy ->> 'flagged')::boolean, FALSE) THEN
        INSERT INTO reports (reporter_id, target_id, target_type, reason)
        SELECT uid, cid, 'cat', 'Listing copy needs review'
        WHERE NOT EXISTS (
            SELECT 1 FROM reports WHERE target_type = 'cat' AND target_id = cid
                AND reason = 'Listing copy needs review' AND NOT resolved
        );
    END IF;
    IF keep_live THEN
        IF old_data = d AND EXISTS (SELECT 1 FROM health_records WHERE cat_id = cid AND data = h) THEN
            DELETE FROM listing_updates WHERE cat_id = cid;
            RETURN jsonb_build_object('id', cid, 'queued', FALSE);
        END IF;
        INSERT INTO listing_updates(cat_id, data, health)
        VALUES (cid, d, h)
        ON CONFLICT (cat_id) DO UPDATE SET
            data = excluded.data, health = excluded.health, revision = gen_random_uuid(), submitted_at = now();
        INSERT INTO email_outbox(recipient_id, kind, entity_id, payload)
        SELECT id, 'admin_listing', cid, jsonb_build_object('name', d ->> 'name')
        FROM profiles WHERE role = 'admin' AND deleted_at IS NULL;
        RETURN jsonb_build_object('id', cid, 'queued', TRUE);
    ELSE
        DELETE FROM listing_updates WHERE cat_id=cid;
        PERFORM
            pause_pair (cid);
        IF pair IS NOT NULL THEN
            PERFORM
                pause_pair (pair);
        END IF;
        -- Remove old reciprocal bond, then atomically establish the new one.
        UPDATE
            cats
        SET
            data = data - 'bonded_id',
            status = CASE WHEN status = 'available' THEN
                'paused'::cat_status
            ELSE
                status
            END
        WHERE
            rescuer_id = uid
            AND data ->> 'bonded_id' = cid::text
            AND id IS DISTINCT FROM pair;
        INSERT INTO cats (id, rescuer_id, status, data)
            VALUES (cid, uid, 'draft', d)
        ON CONFLICT (id)
            DO UPDATE SET
                data = excluded.data,
                status = 'draft';
        INSERT INTO health_records
            VALUES (cid, h, NULL, NULL)
        ON CONFLICT (cat_id)
            DO UPDATE SET
                data = excluded.data,
                verified_at = NULL,
                verified_by = NULL;
        IF pair IS NOT NULL THEN
            UPDATE
                cats
            SET
                data = jsonb_set(data, '{bonded_id}', to_jsonb (cid::text))
            WHERE
                id = pair;
        END IF;
        IF coalesce((p ->> 'review')::boolean, FALSE) THEN
            IF cardinality(health_errors (cid, TRUE)) > 0 AND NOT ((s ->> 'coming_soon')::boolean AND nullif (d ->> 'ready_from', '') IS NOT NULL AND (d ->> 'ready_from')::date >= checked AND jsonb_array_length(d -> 'photos') BETWEEN 3 AND 8) THEN
                RAISE EXCEPTION 'gateFailed';
            END IF;
            UPDATE
                cats
            SET
                status = 'in_review'
            WHERE
                id = cid;
        END IF;
    END IF;
    RETURN result;
END
$$;


--
-- Name: sign_adoption(jsonb); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.sign_adoption(p jsonb) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
    aid uuid = (p ->> 'id')::uuid;
    a applications;
    c cats;
    terms jsonb;
    lang text = p ->> 'locale';
    cid uuid;
BEGIN
    SELECT
        *
    INTO
        a
    FROM
        applications
    WHERE
        id = aid;
    SELECT
        *
    INTO
        c
    FROM
        cats
    WHERE
        id = a.cat_id;
    IF a.adopter_id IS DISTINCT FROM auth.uid () THEN
        RAISE EXCEPTION 'securityError';
    END IF;
    PERFORM
        1
    FROM
        cats
    WHERE
        id = ANY (bond_ids (c.id))
    ORDER BY
        id
    FOR UPDATE;
    PERFORM
        1
    FROM
        applications
    WHERE
        id = aid
    FOR UPDATE;
    IF a.status != 'approved' OR length(trim(coalesce(p ->> 'name', ''))) < 2 OR NOT coalesce((p ->> 'consent')::boolean, FALSE) OR lang NOT IN ('en', 'ar') THEN
        RAISE EXCEPTION 'required';
    END IF;
    foreach cid IN ARRAY bond_ids (c.id)
    LOOP
        IF NOT cached_ready (cid) OR NOT EXISTS (
            SELECT
                1
            FROM
                cats
            WHERE
                id = cid AND status = 'reserved') THEN
            RAISE EXCEPTION 'agreementNotReady';
        END IF;
    END LOOP;
    terms = qitta_agreement_terms ();
    IF (p ->> 'version')::int IS DISTINCT FROM (terms ->> 'version')::int THEN
        RAISE EXCEPTION 'agreementChanged';
    END IF;
    INSERT INTO agreements (application_id, typed_name, consent, locale, version, clauses, cat_snapshot, spay_by, rescuer_snapshot, fee_snapshot, requires_rescuer_confirmation)
    VALUES
        (aid,
        LEFT (p ->> 'name', 150), TRUE, lang, (terms ->> 'version')::int, terms -> lang, (
            SELECT
                jsonb_agg(jsonb_build_object('id', x.id, 'name', x.data ->> 'name', 'name_ar', x.data ->> 'name_ar', 'dob', x.data ->> 'dob', 'microchip', h.data ->> 'microchip', 'fee', coalesce((x.data ->> 'fee')::numeric, 0), 'spay_by', h.data ->> 'spay_by')
            ORDER BY x.id)
            FROM
                cats x
                JOIN health_records h ON h.cat_id = x.id
            WHERE
                x.id = ANY (bond_ids (c.id))),
            (
                SELECT
                    min(nullif (h.data ->> 'spay_by', '')::date)
                FROM
                    health_records h
                WHERE
                    cat_id = ANY (bond_ids (c.id))
                    AND NOT (h.data ->> 'neutered')::boolean),
                (
                    SELECT
                        jsonb_build_object('id', r.id, 'name', r.name, 'name_ar', r.name_ar)
                    FROM
                        rescuers r
                    WHERE
                        r.id = c.rescuer_id), (
                        SELECT
                            sum(coalesce((data ->> 'fee')::numeric, 0))
                        FROM
                            cats
                        WHERE
                            id = ANY (bond_ids (c.id))), TRUE);
    INSERT INTO email_outbox (recipient_id, kind, entity_id)
    VALUES (c.rescuer_id, 'agreement_confirmation', aid);
    RETURN jsonb_build_object('id', aid);
END
$$;


--
-- Name: start_maintenance(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.start_maintenance() RETURNS void
    LANGUAGE sql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
    UPDATE
        maintenance_state
    SET
        cycle_day = (now() at time zone 'Asia/Dubai')::date,
        cursor_value = NULL,
        completed_at = NULL,
        updated_at = now()
    WHERE
        completed_at IS NOT NULL
        AND cycle_day IS DISTINCT FROM (now() at time zone 'Asia/Dubai')::date
$$;


--
-- Name: unread_count(uuid, uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.unread_count(aid uuid, viewer uuid) RETURNS bigint
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
    SELECT
        count(*)
    FROM
        messages m
        JOIN applications a ON a.id = m.application_id
        JOIN cats c ON c.id = a.cat_id
    WHERE
        m.application_id = aid
        AND viewer IN (a.adopter_id, c.rescuer_id)
        AND m.sender_id != viewer
        AND m.message_no > coalesce((
            SELECT
                last_read_no
            FROM application_reads
            WHERE
                application_id = aid
                AND user_id = viewer), 0)
$$;


--
-- Name: valid_cat_media_url(text, uuid, uuid, boolean); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.valid_cat_media_url(value text, owner uuid, cid uuid, video boolean DEFAULT false) RETURNS boolean
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
    SELECT
        EXISTS (
            SELECT
                1
            FROM
                media_assets m
                JOIN storage.objects o ON o.name = m.path
                    AND o.bucket_id = 'cat-media'
            WHERE
                NOT EXISTS (
                    SELECT
                        1
                    FROM
                        storage_cleanup_jobs j
                    WHERE
                        j.bucket = 'cat-media'
                        AND j.path = m.path)
                    AND m.public_url = value
                    AND m.owner_id = OWNER
                    AND m.cat_id = cid
                    AND m.path LIKE OWNER::text || '/' || cid::text || '/%'
                    AND (
                        CASE WHEN video THEN
                            m.content_type = 'video/mp4'
                        ELSE
                            m.content_type IN ('image/webp', 'image/jpeg')
                        END))
$$;


--
-- Name: account_deletion_challenges; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.account_deletion_challenges (
    actor_id uuid NOT NULL,
    session_id uuid NOT NULL,
    code_digest text NOT NULL,
    expires_at timestamp with time zone NOT NULL,
    attempts integer DEFAULT 0 NOT NULL,
    CONSTRAINT account_deletion_challenges_attempts_check CHECK (((attempts >= 0) AND (attempts <= 5))),
    CONSTRAINT account_deletion_challenges_code_digest_check CHECK ((code_digest ~ '^[0-9a-f]{64}$'::text))
);


--
-- Name: account_deletions; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.account_deletions (
    actor_id uuid NOT NULL,
    requested_at timestamp with time zone DEFAULT now() NOT NULL,
    completed_at timestamp with time zone,
    last_error text
);


--
-- Name: adopter_profiles; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.adopter_profiles (
    id uuid NOT NULL,
    data jsonb NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: agreement_configuration; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.agreement_configuration (
    singleton boolean DEFAULT true NOT NULL,
    current_version integer NOT NULL,
    CONSTRAINT agreement_configuration_singleton_check CHECK (singleton)
);


--
-- Name: agreement_versions; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.agreement_versions (
    version integer NOT NULL,
    en jsonb NOT NULL,
    ar jsonb NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: application_reads; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.application_reads (
    application_id uuid NOT NULL,
    user_id uuid NOT NULL,
    last_read_no bigint DEFAULT 0 NOT NULL,
    notified_no bigint DEFAULT 0 NOT NULL,
    last_notice_at timestamp with time zone,
    last_delivered_at timestamp with time zone
);


--
-- Name: audit_log; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.audit_log (
    id bigint NOT NULL,
    actor uuid,
    action text NOT NULL,
    entity_id text,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: audit_log_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

ALTER TABLE public.audit_log ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.audit_log_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: cat_health_cache; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.cat_health_cache (
    cat_id uuid NOT NULL,
    errors text[] NOT NULL,
    publish_errors text[] NOT NULL,
    valid_until date,
    checked_on date NOT NULL
);


--
-- Name: cats; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.cats (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    rescuer_id uuid NOT NULL,
    status public.cat_status DEFAULT 'draft'::public.cat_status NOT NULL,
    data jsonb NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    published_at timestamp with time zone,
    adopted_at timestamp with time zone
);


--
-- Name: checkin_uploads; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.checkin_uploads (
    path text NOT NULL,
    owner_id uuid NOT NULL,
    application_id uuid NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: checkins; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.checkins (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    application_id uuid NOT NULL,
    body text NOT NULL,
    photo text,
    public boolean DEFAULT false NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    publication_requested boolean DEFAULT false NOT NULL,
    moderation_status text DEFAULT 'private'::text NOT NULL,
    CONSTRAINT checkins_body_check CHECK (((length(body) >= 10) AND (length(body) <= 5000))),
    CONSTRAINT checkins_moderation_status_check CHECK ((moderation_status = ANY (ARRAY['private'::text, 'pending'::text, 'approved'::text, 'rejected'::text])))
);


--
-- Name: content; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.content (
    key text NOT NULL,
    en text NOT NULL,
    ar text NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: health_records; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.health_records (
    cat_id uuid NOT NULL,
    data jsonb NOT NULL,
    verified_at timestamp with time zone,
    verified_by uuid
);


--
-- Name: listing_updates; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.listing_updates (
    cat_id uuid NOT NULL,
    revision uuid DEFAULT gen_random_uuid() NOT NULL,
    data jsonb NOT NULL,
    health jsonb NOT NULL,
    submitted_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: maintenance_failures; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.maintenance_failures (
    step text NOT NULL,
    entity_key text NOT NULL,
    last_error text NOT NULL,
    last_attempt_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: maintenance_state; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.maintenance_state (
    step text NOT NULL,
    cycle_day date,
    cursor_value text,
    completed_at timestamp with time zone,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT maintenance_state_step_check CHECK ((step = ANY (ARRAY['health'::text, 'media'::text, 'reminders'::text, 'retention'::text])))
);


--
-- Name: media_assets; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.media_assets (
    path text NOT NULL,
    owner_id uuid NOT NULL,
    cat_id uuid NOT NULL,
    content_type text NOT NULL,
    public_url text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT media_assets_content_type_check CHECK ((content_type = ANY (ARRAY['image/webp'::text, 'image/jpeg'::text, 'video/mp4'::text])))
);


--
-- Name: messages; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.messages (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    application_id uuid NOT NULL,
    sender_id uuid NOT NULL,
    text text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    message_no bigint NOT NULL,
    CONSTRAINT messages_text_check CHECK (((length(text) >= 1) AND (length(text) <= 2000)))
);

ALTER TABLE ONLY public.messages REPLICA IDENTITY FULL;


--
-- Name: messages_message_no_seq; Type: SEQUENCE; Schema: public; Owner: -
--

ALTER TABLE public.messages ALTER COLUMN message_no ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.messages_message_no_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: profiles; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.profiles (
    id uuid NOT NULL,
    role public.app_role DEFAULT 'adopter'::public.app_role NOT NULL,
    full_name text DEFAULT ''::text NOT NULL,
    adult boolean DEFAULT false NOT NULL,
    consent_at timestamp with time zone,
    locale text DEFAULT 'en'::text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    auth_user_id uuid,
    deleted_at timestamp with time zone,
    CONSTRAINT profiles_locale_check CHECK ((locale = ANY (ARRAY['en'::text, 'ar'::text])))
);


--
-- Name: rate_buckets; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.rate_buckets (
    user_id uuid NOT NULL,
    kind text NOT NULL,
    bucket timestamp with time zone NOT NULL,
    count integer NOT NULL
);


--
-- Name: reminders; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.reminders (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    recipient_id uuid NOT NULL,
    application_id uuid,
    cat_id uuid,
    kind text NOT NULL,
    due_at timestamp with time zone NOT NULL,
    done_at timestamp with time zone
);


--
-- Name: reports; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.reports (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    reporter_id uuid,
    target_id uuid,
    target_type text NOT NULL,
    reason text NOT NULL,
    resolved boolean DEFAULT false NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT reports_reason_check CHECK (((length(reason) >= 3) AND (length(reason) <= 5000))),
    CONSTRAINT reports_target_type_check CHECK ((target_type = ANY (ARRAY['cat'::text, 'rescuer'::text, 'application'::text, 'user'::text])))
);


--
-- Name: saved_cats; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.saved_cats (
    user_id uuid NOT NULL,
    cat_id uuid NOT NULL
);


--
-- Name: settings; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.settings (
    id boolean DEFAULT true NOT NULL,
    data jsonb DEFAULT '{"fee_cap": 750, "coming_soon": false, "recheck_days": 183, "waiting_days": 60, "min_age_weeks": 16, "application_cap": 3, "health_valid_days": 30}'::jsonb NOT NULL,
    CONSTRAINT boolean_coming_soon CHECK ((NOT (jsonb_typeof((data -> 'coming_soon'::text)) IS DISTINCT FROM 'boolean'::text))),
    CONSTRAINT settings_id_check CHECK (id),
    CONSTRAINT valid_media_quotas CHECK (public.media_quotas_valid(data))
);


--
-- Name: storage_cleanup_jobs; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.storage_cleanup_jobs (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    bucket text NOT NULL,
    path text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    next_attempt_at timestamp with time zone DEFAULT now() NOT NULL,
    attempts integer DEFAULT 0 NOT NULL,
    last_error text
);


--
-- Name: account_deletion_challenges account_deletion_challenges_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.account_deletion_challenges
    ADD CONSTRAINT account_deletion_challenges_pkey PRIMARY KEY (actor_id);


--
-- Name: account_deletions account_deletions_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.account_deletions
    ADD CONSTRAINT account_deletions_pkey PRIMARY KEY (actor_id);


--
-- Name: adopter_profiles adopter_profiles_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.adopter_profiles
    ADD CONSTRAINT adopter_profiles_pkey PRIMARY KEY (id);


--
-- Name: agreement_configuration agreement_configuration_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.agreement_configuration
    ADD CONSTRAINT agreement_configuration_pkey PRIMARY KEY (singleton);


--
-- Name: agreement_versions agreement_versions_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.agreement_versions
    ADD CONSTRAINT agreement_versions_pkey PRIMARY KEY (version);


--
-- Name: agreements agreements_application_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.agreements
    ADD CONSTRAINT agreements_application_id_key UNIQUE (application_id);


--
-- Name: agreements agreements_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.agreements
    ADD CONSTRAINT agreements_pkey PRIMARY KEY (id);


--
-- Name: application_reads application_reads_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.application_reads
    ADD CONSTRAINT application_reads_pkey PRIMARY KEY (application_id, user_id);


--
-- Name: applications applications_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.applications
    ADD CONSTRAINT applications_pkey PRIMARY KEY (id);


--
-- Name: audit_log audit_log_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.audit_log
    ADD CONSTRAINT audit_log_pkey PRIMARY KEY (id);


--
-- Name: cat_health_cache cat_health_cache_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.cat_health_cache
    ADD CONSTRAINT cat_health_cache_pkey PRIMARY KEY (cat_id);


--
-- Name: cats cats_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.cats
    ADD CONSTRAINT cats_pkey PRIMARY KEY (id);


--
-- Name: checkin_uploads checkin_uploads_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.checkin_uploads
    ADD CONSTRAINT checkin_uploads_pkey PRIMARY KEY (path);


--
-- Name: checkins checkins_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.checkins
    ADD CONSTRAINT checkins_pkey PRIMARY KEY (id);


--
-- Name: content content_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.content
    ADD CONSTRAINT content_pkey PRIMARY KEY (key);


--
-- Name: email_outbox email_outbox_dedupe_key_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.email_outbox
    ADD CONSTRAINT email_outbox_dedupe_key_key UNIQUE (dedupe_key);


--
-- Name: email_outbox email_outbox_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.email_outbox
    ADD CONSTRAINT email_outbox_pkey PRIMARY KEY (id);


--
-- Name: health_records health_records_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.health_records
    ADD CONSTRAINT health_records_pkey PRIMARY KEY (cat_id);


--
-- Name: listing_updates listing_updates_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.listing_updates
    ADD CONSTRAINT listing_updates_pkey PRIMARY KEY (cat_id);


--
-- Name: maintenance_failures maintenance_failures_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.maintenance_failures
    ADD CONSTRAINT maintenance_failures_pkey PRIMARY KEY (step, entity_key);


--
-- Name: maintenance_state maintenance_state_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.maintenance_state
    ADD CONSTRAINT maintenance_state_pkey PRIMARY KEY (step);


--
-- Name: media_assets media_assets_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.media_assets
    ADD CONSTRAINT media_assets_pkey PRIMARY KEY (path);


--
-- Name: media_assets media_assets_public_url_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.media_assets
    ADD CONSTRAINT media_assets_public_url_key UNIQUE (public_url);


--
-- Name: messages messages_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.messages
    ADD CONSTRAINT messages_pkey PRIMARY KEY (id);


--
-- Name: profiles profiles_auth_user_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.profiles
    ADD CONSTRAINT profiles_auth_user_id_key UNIQUE (auth_user_id);


--
-- Name: profiles profiles_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.profiles
    ADD CONSTRAINT profiles_pkey PRIMARY KEY (id);


--
-- Name: rate_buckets rate_buckets_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.rate_buckets
    ADD CONSTRAINT rate_buckets_pkey PRIMARY KEY (user_id, kind, bucket);


--
-- Name: reminders reminder_per_cat; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.reminders
    ADD CONSTRAINT reminder_per_cat UNIQUE (application_id, cat_id, kind, due_at);


--
-- Name: reminders reminders_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.reminders
    ADD CONSTRAINT reminders_pkey PRIMARY KEY (id);


--
-- Name: reports reports_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.reports
    ADD CONSTRAINT reports_pkey PRIMARY KEY (id);


--
-- Name: rescuers rescuers_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.rescuers
    ADD CONSTRAINT rescuers_pkey PRIMARY KEY (id);


--
-- Name: saved_cats saved_cats_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.saved_cats
    ADD CONSTRAINT saved_cats_pkey PRIMARY KEY (user_id, cat_id);


--
-- Name: settings settings_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.settings
    ADD CONSTRAINT settings_pkey PRIMARY KEY (id);


--
-- Name: storage_cleanup_jobs storage_cleanup_jobs_bucket_path_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.storage_cleanup_jobs
    ADD CONSTRAINT storage_cleanup_jobs_bucket_path_key UNIQUE (bucket, path);


--
-- Name: storage_cleanup_jobs storage_cleanup_jobs_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.storage_cleanup_jobs
    ADD CONSTRAINT storage_cleanup_jobs_pkey PRIMARY KEY (id);


--
-- Name: applications_open_chat; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX applications_open_chat ON public.applications USING btree (id) WHERE public.chat_accepts_messages(status);


--
-- Name: apps_adopter; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX apps_adopter ON public.applications USING btree (adopter_id, status);


--
-- Name: apps_cat; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX apps_cat ON public.applications USING btree (cat_id);


--
-- Name: apps_review_order; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX apps_review_order ON public.applications USING btree (created_at DESC, id DESC);


--
-- Name: cats_active_feed; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX cats_active_feed ON public.cats USING btree (created_at DESC) WHERE (status = ANY (ARRAY['available'::public.cat_status, 'reserved'::public.cat_status, 'coming_soon'::public.cat_status]));


--
-- Name: cats_browse; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX cats_browse ON public.cats USING btree (status, created_at);


--
-- Name: cats_catalogue_order; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX cats_catalogue_order ON public.cats USING btree (COALESCE(published_at, created_at), id) WHERE (status = ANY (ARRAY['available'::public.cat_status, 'reserved'::public.cat_status, 'coming_soon'::public.cat_status]));


--
-- Name: cats_listing_review; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX cats_listing_review ON public.cats USING btree (created_at DESC, id DESC) WHERE (status = ANY (ARRAY['in_review'::public.cat_status, 'paused'::public.cat_status, 'coming_soon'::public.cat_status]));


--
-- Name: cats_media_references; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX cats_media_references ON public.cats USING gin (data);


--
-- Name: cats_owner; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX cats_owner ON public.cats USING btree (rescuer_id);


--
-- Name: chat_due_candidates; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX chat_due_candidates ON public.application_reads USING btree (application_id, user_id, last_delivered_at);


--
-- Name: checkins_application; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX checkins_application ON public.checkins USING btree (application_id, created_at DESC);


--
-- Name: checkins_moderation_queue; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX checkins_moderation_queue ON public.checkins USING btree (created_at DESC, id DESC) WHERE (publication_requested AND (moderation_status = ANY (ARRAY['pending'::text, 'approved'::text])));


--
-- Name: listing_updates_queue; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX listing_updates_queue ON public.listing_updates USING btree (submitted_at DESC, cat_id);


--
-- Name: media_cleanup_age_path; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX media_cleanup_age_path ON public.media_assets USING btree (created_at, path);


--
-- Name: messages_app; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX messages_app ON public.messages USING btree (application_id, created_at);


--
-- Name: messages_sequence; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX messages_sequence ON public.messages USING btree (message_no);


--
-- Name: messages_thread_cursor; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX messages_thread_cursor ON public.messages USING btree (application_id, created_at DESC, id DESC);


--
-- Name: messages_unread; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX messages_unread ON public.messages USING btree (application_id, message_no);


--
-- Name: one_active_application_per_cat; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX one_active_application_per_cat ON public.applications USING btree (cat_id, adopter_id) WHERE (status <> ALL (ARRAY['withdrawn'::text, 'declined'::text, 'cancelled'::text, 'returned'::text]));


--
-- Name: one_approved_home; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX one_approved_home ON public.applications USING btree (cat_id) WHERE (status = ANY (ARRAY['approved'::text, 'completed'::text]));


--
-- Name: outbox_pending; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX outbox_pending ON public.email_outbox USING btree (created_at) WHERE (sent_at IS NULL);


--
-- Name: proposed_media_references; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX proposed_media_references ON public.listing_updates USING gin (data);


--
-- Name: reminders_due; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX reminders_due ON public.reminders USING btree (due_at) WHERE (done_at IS NULL);


--
-- Name: reports_open_queue; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX reports_open_queue ON public.reports USING btree (created_at DESC, id DESC) WHERE (NOT resolved);


--
-- Name: rescuers_pending_queue; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX rescuers_pending_queue ON public.rescuers USING btree (created_at DESC, id DESC) WHERE (status = 'pending'::text);


--
-- Name: unread_pending_email; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX unread_pending_email ON public.email_outbox USING btree (recipient_id, entity_id) WHERE ((kind = 'unread_chat'::text) AND (sent_at IS NULL) AND (cancelled_at IS NULL));


--
-- Name: applications app_notifications; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER app_notifications AFTER INSERT OR UPDATE ON public.applications FOR EACH ROW EXECUTE FUNCTION public.application_event();


--
-- Name: agreements audit_agreements; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER audit_agreements AFTER INSERT OR DELETE OR UPDATE ON public.agreements FOR EACH ROW EXECUTE FUNCTION public.audit_mutation();


--
-- Name: applications audit_applications; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER audit_applications AFTER INSERT OR DELETE OR UPDATE ON public.applications FOR EACH ROW EXECUTE FUNCTION public.audit_mutation();


--
-- Name: cats audit_cats; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER audit_cats AFTER INSERT OR DELETE OR UPDATE ON public.cats FOR EACH ROW EXECUTE FUNCTION public.audit_mutation();


--
-- Name: content audit_content; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER audit_content AFTER INSERT OR DELETE OR UPDATE ON public.content FOR EACH ROW EXECUTE FUNCTION public.audit_mutation();


--
-- Name: health_records audit_health_records; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER audit_health_records AFTER INSERT OR DELETE OR UPDATE ON public.health_records FOR EACH ROW EXECUTE FUNCTION public.audit_mutation();


--
-- Name: profiles audit_profiles; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER audit_profiles AFTER INSERT OR DELETE OR UPDATE ON public.profiles FOR EACH ROW EXECUTE FUNCTION public.audit_mutation();


--
-- Name: reports audit_reports; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER audit_reports AFTER INSERT OR DELETE OR UPDATE ON public.reports FOR EACH ROW EXECUTE FUNCTION public.audit_mutation();


--
-- Name: rescuers audit_rescuers; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER audit_rescuers AFTER INSERT OR DELETE OR UPDATE ON public.rescuers FOR EACH ROW EXECUTE FUNCTION public.audit_mutation();


--
-- Name: settings audit_settings; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER audit_settings AFTER INSERT OR DELETE OR UPDATE ON public.settings FOR EACH ROW EXECUTE FUNCTION public.audit_mutation();


--
-- Name: cats enforce_gate; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER enforce_gate BEFORE UPDATE ON public.cats FOR EACH ROW EXECUTE FUNCTION public.enforce_cat_gate();


--
-- Name: cats health_cache_cat; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER health_cache_cat AFTER INSERT OR UPDATE OF data ON public.cats FOR EACH ROW EXECUTE FUNCTION public.refresh_health_trigger();


--
-- Name: media_assets health_cache_media; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER health_cache_media AFTER INSERT OR DELETE OR UPDATE ON public.media_assets FOR EACH ROW EXECUTE FUNCTION public.refresh_health_trigger();


--
-- Name: health_records health_cache_record; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER health_cache_record AFTER INSERT OR UPDATE ON public.health_records FOR EACH ROW EXECUTE FUNCTION public.refresh_health_trigger();


--
-- Name: settings health_cache_settings; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER health_cache_settings AFTER UPDATE ON public.settings FOR EACH ROW EXECUTE FUNCTION public.refresh_health_trigger();


--
-- Name: agreement_versions immutable_terms; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER immutable_terms BEFORE DELETE OR UPDATE ON public.agreement_versions FOR EACH ROW EXECUTE FUNCTION public.immutable_agreement_version();


--
-- Name: cats listing_queue_mail; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER listing_queue_mail AFTER INSERT OR UPDATE ON public.cats FOR EACH ROW EXECUTE FUNCTION public.notify_admin_queue();


--
-- Name: email_outbox outbox_context; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER outbox_context BEFORE INSERT ON public.email_outbox FOR EACH ROW EXECUTE FUNCTION public.enrich_outbox();


--
-- Name: reports report_queue_mail; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER report_queue_mail AFTER INSERT ON public.reports FOR EACH ROW EXECUTE FUNCTION public.notify_admin_queue();


--
-- Name: rescuers rescuer_identity_change; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER rescuer_identity_change AFTER UPDATE ON public.rescuers FOR EACH ROW EXECUTE FUNCTION public.flag_rescuer_identity_change();


--
-- Name: rescuers rescuer_queue_mail; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER rescuer_queue_mail AFTER INSERT OR UPDATE ON public.rescuers FOR EACH ROW EXECUTE FUNCTION public.notify_admin_queue();


--
-- Name: checkins tail_queue_mail; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER tail_queue_mail AFTER INSERT OR UPDATE ON public.checkins FOR EACH ROW EXECUTE FUNCTION public.notify_admin_queue();


--
-- Name: messages unread_message; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER unread_message AFTER INSERT ON public.messages FOR EACH ROW EXECUTE FUNCTION public.message_event();


--
-- Name: account_deletion_challenges account_deletion_challenges_actor_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.account_deletion_challenges
    ADD CONSTRAINT account_deletion_challenges_actor_id_fkey FOREIGN KEY (actor_id) REFERENCES public.profiles(id) ON DELETE CASCADE;


--
-- Name: adopter_profiles adopter_profiles_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.adopter_profiles
    ADD CONSTRAINT adopter_profiles_id_fkey FOREIGN KEY (id) REFERENCES public.profiles(id) ON DELETE CASCADE;


--
-- Name: agreement_configuration agreement_configuration_current_version_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.agreement_configuration
    ADD CONSTRAINT agreement_configuration_current_version_fkey FOREIGN KEY (current_version) REFERENCES public.agreement_versions(version);


--
-- Name: agreements agreements_application_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.agreements
    ADD CONSTRAINT agreements_application_id_fkey FOREIGN KEY (application_id) REFERENCES public.applications(id) ON DELETE CASCADE;


--
-- Name: agreements agreements_rescuer_confirmed_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.agreements
    ADD CONSTRAINT agreements_rescuer_confirmed_by_fkey FOREIGN KEY (rescuer_confirmed_by) REFERENCES public.profiles(id);


--
-- Name: application_reads application_reads_application_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.application_reads
    ADD CONSTRAINT application_reads_application_id_fkey FOREIGN KEY (application_id) REFERENCES public.applications(id) ON DELETE CASCADE;


--
-- Name: application_reads application_reads_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.application_reads
    ADD CONSTRAINT application_reads_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.profiles(id) ON DELETE CASCADE;


--
-- Name: applications applications_adopter_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.applications
    ADD CONSTRAINT applications_adopter_id_fkey FOREIGN KEY (adopter_id) REFERENCES public.profiles(id) ON DELETE CASCADE;


--
-- Name: applications applications_cat_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.applications
    ADD CONSTRAINT applications_cat_id_fkey FOREIGN KEY (cat_id) REFERENCES public.cats(id) ON DELETE CASCADE;


--
-- Name: audit_log audit_log_actor_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.audit_log
    ADD CONSTRAINT audit_log_actor_fkey FOREIGN KEY (actor) REFERENCES public.profiles(id) ON DELETE SET NULL;


--
-- Name: cat_health_cache cat_health_cache_cat_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.cat_health_cache
    ADD CONSTRAINT cat_health_cache_cat_id_fkey FOREIGN KEY (cat_id) REFERENCES public.cats(id) ON DELETE CASCADE;


--
-- Name: cats cats_rescuer_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.cats
    ADD CONSTRAINT cats_rescuer_id_fkey FOREIGN KEY (rescuer_id) REFERENCES public.rescuers(id) ON DELETE CASCADE;


--
-- Name: checkin_uploads checkin_uploads_application_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.checkin_uploads
    ADD CONSTRAINT checkin_uploads_application_id_fkey FOREIGN KEY (application_id) REFERENCES public.applications(id) ON DELETE CASCADE;


--
-- Name: checkin_uploads checkin_uploads_owner_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.checkin_uploads
    ADD CONSTRAINT checkin_uploads_owner_id_fkey FOREIGN KEY (owner_id) REFERENCES public.profiles(id);


--
-- Name: checkins checkins_application_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.checkins
    ADD CONSTRAINT checkins_application_id_fkey FOREIGN KEY (application_id) REFERENCES public.applications(id) ON DELETE CASCADE;


--
-- Name: email_outbox email_outbox_recipient_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.email_outbox
    ADD CONSTRAINT email_outbox_recipient_id_fkey FOREIGN KEY (recipient_id) REFERENCES public.profiles(id) ON DELETE CASCADE;


--
-- Name: health_records health_records_cat_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.health_records
    ADD CONSTRAINT health_records_cat_id_fkey FOREIGN KEY (cat_id) REFERENCES public.cats(id) ON DELETE CASCADE;


--
-- Name: health_records health_records_verified_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.health_records
    ADD CONSTRAINT health_records_verified_by_fkey FOREIGN KEY (verified_by) REFERENCES public.profiles(id) ON DELETE SET NULL;


--
-- Name: listing_updates listing_updates_cat_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.listing_updates
    ADD CONSTRAINT listing_updates_cat_id_fkey FOREIGN KEY (cat_id) REFERENCES public.cats(id) ON DELETE CASCADE;


--
-- Name: media_assets media_assets_owner_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.media_assets
    ADD CONSTRAINT media_assets_owner_id_fkey FOREIGN KEY (owner_id) REFERENCES public.profiles(id);


--
-- Name: messages messages_application_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.messages
    ADD CONSTRAINT messages_application_id_fkey FOREIGN KEY (application_id) REFERENCES public.applications(id) ON DELETE CASCADE;


--
-- Name: messages messages_sender_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.messages
    ADD CONSTRAINT messages_sender_id_fkey FOREIGN KEY (sender_id) REFERENCES public.profiles(id) ON DELETE CASCADE;


--
-- Name: profiles profiles_auth_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.profiles
    ADD CONSTRAINT profiles_auth_user_id_fkey FOREIGN KEY (auth_user_id) REFERENCES auth.users(id) ON DELETE SET NULL;


--
-- Name: reminders reminders_application_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.reminders
    ADD CONSTRAINT reminders_application_id_fkey FOREIGN KEY (application_id) REFERENCES public.applications(id) ON DELETE CASCADE;


--
-- Name: reminders reminders_cat_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.reminders
    ADD CONSTRAINT reminders_cat_id_fkey FOREIGN KEY (cat_id) REFERENCES public.cats(id) ON DELETE CASCADE;


--
-- Name: reminders reminders_recipient_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.reminders
    ADD CONSTRAINT reminders_recipient_id_fkey FOREIGN KEY (recipient_id) REFERENCES public.profiles(id) ON DELETE CASCADE;


--
-- Name: reports reports_reporter_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.reports
    ADD CONSTRAINT reports_reporter_id_fkey FOREIGN KEY (reporter_id) REFERENCES public.profiles(id) ON DELETE CASCADE;


--
-- Name: rescuers rescuers_approved_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.rescuers
    ADD CONSTRAINT rescuers_approved_by_fkey FOREIGN KEY (approved_by) REFERENCES public.profiles(id) ON DELETE SET NULL;


--
-- Name: rescuers rescuers_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.rescuers
    ADD CONSTRAINT rescuers_id_fkey FOREIGN KEY (id) REFERENCES public.profiles(id) ON DELETE CASCADE;


--
-- Name: saved_cats saved_cats_cat_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.saved_cats
    ADD CONSTRAINT saved_cats_cat_id_fkey FOREIGN KEY (cat_id) REFERENCES public.cats(id) ON DELETE CASCADE;


--
-- Name: saved_cats saved_cats_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.saved_cats
    ADD CONSTRAINT saved_cats_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.profiles(id) ON DELETE CASCADE;


--
-- Name: account_deletion_challenges; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.account_deletion_challenges ENABLE ROW LEVEL SECURITY;

--
-- Name: account_deletions; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.account_deletions ENABLE ROW LEVEL SECURITY;

--
-- Name: audit_log admin_audit; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY admin_audit ON public.audit_log FOR SELECT TO authenticated USING (public.is_admin());


--
-- Name: adopter_profiles; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.adopter_profiles ENABLE ROW LEVEL SECURITY;

--
-- Name: agreement_configuration; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.agreement_configuration ENABLE ROW LEVEL SECURITY;

--
-- Name: agreement_versions; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.agreement_versions ENABLE ROW LEVEL SECURITY;

--
-- Name: agreements; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.agreements ENABLE ROW LEVEL SECURITY;

--
-- Name: application_reads; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.application_reads ENABLE ROW LEVEL SECURITY;

--
-- Name: applications; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.applications ENABLE ROW LEVEL SECURITY;

--
-- Name: audit_log; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.audit_log ENABLE ROW LEVEL SECURITY;

--
-- Name: cat_health_cache; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.cat_health_cache ENABLE ROW LEVEL SECURITY;

--
-- Name: cats; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.cats ENABLE ROW LEVEL SECURITY;

--
-- Name: checkin_uploads; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.checkin_uploads ENABLE ROW LEVEL SECURITY;

--
-- Name: checkins; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.checkins ENABLE ROW LEVEL SECURITY;

--
-- Name: content; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.content ENABLE ROW LEVEL SECURITY;

--
-- Name: email_outbox; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.email_outbox ENABLE ROW LEVEL SECURITY;

--
-- Name: health_records; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.health_records ENABLE ROW LEVEL SECURITY;

--
-- Name: listing_updates; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.listing_updates ENABLE ROW LEVEL SECURITY;

--
-- Name: maintenance_failures; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.maintenance_failures ENABLE ROW LEVEL SECURITY;

--
-- Name: maintenance_state; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.maintenance_state ENABLE ROW LEVEL SECURITY;

--
-- Name: media_assets; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.media_assets ENABLE ROW LEVEL SECURITY;

--
-- Name: messages; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.messages ENABLE ROW LEVEL SECURITY;

--
-- Name: adopter_profiles own_adopter_profile; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY own_adopter_profile ON public.adopter_profiles FOR SELECT TO authenticated USING (((id = auth.uid()) OR public.is_admin()));


--
-- Name: profiles own_profile; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY own_profile ON public.profiles FOR SELECT TO authenticated USING (((id = auth.uid()) OR public.is_admin()));


--
-- Name: reminders own_reminder; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY own_reminder ON public.reminders FOR SELECT TO authenticated USING (((recipient_id = auth.uid()) OR public.is_admin()));


--
-- Name: reports own_report; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY own_report ON public.reports FOR SELECT TO authenticated USING (((reporter_id = auth.uid()) OR public.is_admin()));


--
-- Name: rescuers own_rescuer; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY own_rescuer ON public.rescuers FOR SELECT TO authenticated USING (((id = auth.uid()) OR public.is_admin()));


--
-- Name: saved_cats own_saved; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY own_saved ON public.saved_cats FOR SELECT TO authenticated USING ((user_id = auth.uid()));


--
-- Name: cats owner_cat; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY owner_cat ON public.cats FOR SELECT TO authenticated USING ((public.owns_cat(id) OR public.is_admin()));


--
-- Name: agreements participant_agreement; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY participant_agreement ON public.agreements FOR SELECT TO authenticated USING (public.can_access_app(application_id));


--
-- Name: applications participant_application; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY participant_application ON public.applications FOR SELECT TO authenticated USING (public.can_access_app(id));


--
-- Name: checkins participant_checkin; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY participant_checkin ON public.checkins FOR SELECT TO authenticated USING (public.can_access_app(application_id));


--
-- Name: messages participant_messages; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY participant_messages ON public.messages FOR SELECT TO authenticated USING (public.can_access_app(application_id));


--
-- Name: health_records private_health; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY private_health ON public.health_records FOR SELECT TO authenticated USING ((public.owns_cat(cat_id) OR public.is_admin()));


--
-- Name: profiles; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.profiles ENABLE ROW LEVEL SECURITY;

--
-- Name: listing_updates proposals_read; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY proposals_read ON public.listing_updates FOR SELECT USING ((public.is_admin() OR (EXISTS ( SELECT 1
   FROM public.cats
  WHERE ((cats.id = listing_updates.cat_id) AND (cats.rescuer_id = auth.uid()))))));


--
-- Name: content public_content; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY public_content ON public.content FOR SELECT USING (true);


--
-- Name: settings public_settings; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY public_settings ON public.settings FOR SELECT USING (true);


--
-- Name: rate_buckets; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.rate_buckets ENABLE ROW LEVEL SECURITY;

--
-- Name: application_reads receipts_read; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY receipts_read ON public.application_reads FOR SELECT USING ((user_id = auth.uid()));


--
-- Name: reminders; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.reminders ENABLE ROW LEVEL SECURITY;

--
-- Name: reports; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.reports ENABLE ROW LEVEL SECURITY;

--
-- Name: rescuers; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.rescuers ENABLE ROW LEVEL SECURITY;

--
-- Name: saved_cats; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.saved_cats ENABLE ROW LEVEL SECURITY;

--
-- Name: settings; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.settings ENABLE ROW LEVEL SECURITY;

--
-- Name: storage_cleanup_jobs; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.storage_cleanup_jobs ENABLE ROW LEVEL SECURITY;

--
-- PostgreSQL database dump complete
--

-- Qitta reference data
--
-- PostgreSQL database dump
--


-- Dumped from database version 18.3
-- Dumped by pg_dump version 18.3

SET LOCAL statement_timeout = 0;
SET LOCAL lock_timeout = 0;
SET LOCAL idle_in_transaction_session_timeout = 0;
SET LOCAL transaction_timeout = 0;
SET LOCAL client_encoding = 'UTF8';
SET LOCAL standard_conforming_strings = on;
SET LOCAL search_path = '';
SET LOCAL check_function_bodies = false;
SET LOCAL xmloption = content;
SET LOCAL client_min_messages = warning;
SET LOCAL row_security = off;

--
-- Data for Name: agreement_versions; Type: TABLE DATA; Schema: public; Owner: -
--

INSERT INTO public.agreement_versions (version, en, ar, created_at) VALUES (2, '["I will keep this cat indoors, with secure window screens and a fully netted balcony if used.", "I will never abandon this cat or release them outdoors.", "If I cannot keep this cat, or relocate without them, I will return them to the rescuer.", "I will keep rabies vaccinations and all boosters current and provide appropriate veterinary care.", "I will transfer the microchip and register the cat in my name with the relevant municipality.", "I will never declaw this cat.", "I agree to follow-up check-ins on day 3, week 2 and month 3.", "I will complete any vet-authorised spay / neuter exception by the date recorded below."]', '["سأبقي القطة داخل البيت مع شبك آمن للنوافذ وشرفة محمية بالكامل عند استخدامها.", "لن أتخلى عن القطة أو أطلقها في الخارج أبداً.", "إذا تعذّر علي الاحتفاظ بالقطة أو انتقلت دونها، سأعيدها إلى المنقذ.", "سأحافظ على لقاح السعار والجرعات المعززة وأوفر الرعاية البيطرية المناسبة.", "سأنقل تسجيل الشريحة وأسجل القطة باسمي لدى البلدية المختصة.", "لن أجري عملية نزع مخالب القطة أبداً.", "أوافق على المتابعة في اليوم الثالث والأسبوع الثاني والشهر الثالث.", "سأنجز التعقيم المسموح بتأجيله بيطرياً قبل الموعد المسجل أدناه."]', now());


--
-- Data for Name: agreement_configuration; Type: TABLE DATA; Schema: public; Owner: -
--

INSERT INTO public.agreement_configuration (singleton, current_version) VALUES (true, 2);


--
-- Data for Name: content; Type: TABLE DATA; Schema: public; Owner: -
--



--
-- Data for Name: maintenance_state; Type: TABLE DATA; Schema: public; Owner: -
--

INSERT INTO public.maintenance_state (step, cycle_day, cursor_value, completed_at, updated_at) VALUES ('health', NULL, NULL, now(), now());
INSERT INTO public.maintenance_state (step, cycle_day, cursor_value, completed_at, updated_at) VALUES ('media', NULL, NULL, now(), now());
INSERT INTO public.maintenance_state (step, cycle_day, cursor_value, completed_at, updated_at) VALUES ('reminders', NULL, NULL, now(), now());
INSERT INTO public.maintenance_state (step, cycle_day, cursor_value, completed_at, updated_at) VALUES ('retention', NULL, NULL, now(), now());


--
-- Data for Name: settings; Type: TABLE DATA; Schema: public; Owner: -
--

INSERT INTO public.settings (id, data) VALUES (true, '{"fee_cap": 750, "coming_soon": false, "recheck_days": 183, "waiting_days": 60, "min_age_weeks": 16, "application_cap": 3, "media_day_limit": 64, "media_hour_limit": 32, "health_valid_days": 30}');


--
-- PostgreSQL database dump complete
--

SET LOCAL search_path = public, extensions;

-- Explicit privileges survive Supabase default grants.
REVOKE ALL ON FUNCTION public.action_delta(p jsonb, result jsonb) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.action_delta(p jsonb, result jsonb) TO service_role;
REVOKE ALL ON FUNCTION public.agreement_downloadable(aid uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.agreement_downloadable(aid uuid) TO service_role;
GRANT EXECUTE ON FUNCTION public.agreement_downloadable(aid uuid) TO authenticated;
REVOKE ALL ON FUNCTION public.agreement_view(g agreements) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.agreement_view(g agreements) TO service_role;
REVOKE ALL ON FUNCTION public.application_event() FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.application_event() TO service_role;
REVOKE ALL ON FUNCTION public.application_summary(a applications, viewer uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.application_summary(a applications, viewer uuid) TO service_role;
REVOKE ALL ON FUNCTION public.audit_mutation() FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.audit_mutation() TO service_role;
REVOKE ALL ON FUNCTION public.authorize_account_deletion(actor uuid, session_key uuid, digest text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.authorize_account_deletion(actor uuid, session_key uuid, digest text) TO service_role;
REVOKE ALL ON FUNCTION public.bond_ids(cid uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.bond_ids(cid uuid) TO service_role;
REVOKE ALL ON FUNCTION public.browse_cats() FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.browse_cats() TO service_role;
GRANT EXECUTE ON FUNCTION public.browse_cats() TO anon;
GRANT EXECUTE ON FUNCTION public.browse_cats() TO authenticated;
REVOKE ALL ON FUNCTION public.cached_ready(cid uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.cached_ready(cid uuid) TO service_role;
REVOKE ALL ON FUNCTION public.can_access_app(aid uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.can_access_app(aid uuid) TO service_role;
GRANT EXECUTE ON FUNCTION public.can_access_app(aid uuid) TO authenticated;
REVOKE ALL ON FUNCTION public.cat_projection(cid uuid, private_health boolean) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.cat_projection(cid uuid, private_health boolean) TO service_role;
REVOKE ALL ON FUNCTION public.chat_accepts_messages(value text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.chat_accepts_messages(value text) TO service_role;
REVOKE ALL ON FUNCTION public.chat_email_pending(task_id uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.chat_email_pending(task_id uuid) TO service_role;
REVOKE ALL ON FUNCTION public.claim_email_batch(batch_size integer) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.claim_email_batch(batch_size integer) TO service_role;
REVOKE ALL ON FUNCTION public.confirm_adoption(p jsonb) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.confirm_adoption(p jsonb) TO service_role;
REVOKE ALL ON FUNCTION public.consume_media_rate(actor_id uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.consume_media_rate(actor_id uuid) TO service_role;
REVOKE ALL ON FUNCTION public.consume_rate(kind_name text, max_count integer, minutes integer) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.consume_rate(kind_name text, max_count integer, minutes integer) TO service_role;
REVOKE ALL ON FUNCTION public.email_failed(task_id uuid, details text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.email_failed(task_id uuid, details text) TO service_role;
REVOKE ALL ON FUNCTION public.enforce_cat_gate() FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.enforce_cat_gate() TO service_role;
REVOKE ALL ON FUNCTION public.enqueue_unread_email(aid uuid, recipient uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.enqueue_unread_email(aid uuid, recipient uuid) TO service_role;
REVOKE ALL ON FUNCTION public.enrich_outbox() FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.enrich_outbox() TO service_role;
REVOKE ALL ON FUNCTION public.flag_rescuer_identity_change() FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.flag_rescuer_identity_change() TO service_role;
REVOKE ALL ON FUNCTION public.handle_signup() FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.handle_signup() TO service_role;
REVOKE ALL ON FUNCTION public.health_errors(cid uuid, publish_check boolean) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.health_errors(cid uuid, publish_check boolean) TO service_role;
REVOKE ALL ON FUNCTION public.immutable_agreement_version() FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.immutable_agreement_version() TO service_role;
REVOKE ALL ON FUNCTION public.is_admin() FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.is_admin() TO service_role;
GRANT EXECUTE ON FUNCTION public.is_admin() TO authenticated;
REVOKE ALL ON FUNCTION public.is_public_cat(cid uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.is_public_cat(cid uuid) TO service_role;
GRANT EXECUTE ON FUNCTION public.is_public_cat(cid uuid) TO authenticated;
REVOKE ALL ON FUNCTION public.issue_deletion_challenge(actor uuid, session_key uuid, digest text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.issue_deletion_challenge(actor uuid, session_key uuid, digest text) TO service_role;
REVOKE ALL ON FUNCTION public.maintenance_health(after_id uuid, page_size integer) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.maintenance_health(after_id uuid, page_size integer) TO service_role;
REVOKE ALL ON FUNCTION public.maintenance_media(after_path text, page_size integer) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.maintenance_media(after_path text, page_size integer) TO service_role;
REVOKE ALL ON FUNCTION public.maintenance_next(step_name text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.maintenance_next(step_name text) TO service_role;
REVOKE ALL ON FUNCTION public.maintenance_reminders(page_size integer) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.maintenance_reminders(page_size integer) TO service_role;
REVOKE ALL ON FUNCTION public.maintenance_reminders_page(after_id uuid, page_size integer) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.maintenance_reminders_page(after_id uuid, page_size integer) TO service_role;
REVOKE ALL ON FUNCTION public.maintenance_retention(page_size integer) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.maintenance_retention(page_size integer) TO service_role;
REVOKE ALL ON FUNCTION public.mark_application_read(p jsonb) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.mark_application_read(p jsonb) TO service_role;
REVOKE ALL ON FUNCTION public.mark_email_delivered(task_id uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.mark_email_delivered(task_id uuid) TO service_role;
REVOKE ALL ON FUNCTION public.mask_contact(value text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.mask_contact(value text) TO service_role;
REVOKE ALL ON FUNCTION public.media_quotas_valid(value jsonb) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.media_quotas_valid(value jsonb) TO service_role;
REVOKE ALL ON FUNCTION public.media_referenced(asset_url text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.media_referenced(asset_url text) TO service_role;
REVOKE ALL ON FUNCTION public.message_event() FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.message_event() TO service_role;
REVOKE ALL ON FUNCTION public.normalize_contact_digits(value text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.normalize_contact_digits(value text) TO service_role;
REVOKE ALL ON FUNCTION public.notify_admin_queue() FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.notify_admin_queue() TO service_role;
REVOKE ALL ON FUNCTION public.owns_cat(cid uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.owns_cat(cid uuid) TO service_role;
GRANT EXECUTE ON FUNCTION public.owns_cat(cid uuid) TO authenticated;
REVOKE ALL ON FUNCTION public.pause_pair(cid uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.pause_pair(cid uuid) TO service_role;
REVOKE ALL ON FUNCTION public.prepare_account_deletion(actor_id uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.prepare_account_deletion(actor_id uuid) TO service_role;
REVOKE ALL ON FUNCTION public.publicly_visible(cid uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.publicly_visible(cid uuid) TO service_role;
REVOKE ALL ON FUNCTION public.publish_pair(p jsonb, soon boolean) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.publish_pair(p jsonb, soon boolean) TO service_role;
REVOKE ALL ON FUNCTION public.qitta_action(p jsonb) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.qitta_action(p jsonb) TO service_role;
REVOKE ALL ON FUNCTION public.qitta_action_as(actor_id uuid, p jsonb) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.qitta_action_as(actor_id uuid, p jsonb) TO service_role;
REVOKE ALL ON FUNCTION public.qitta_admin_queue(queue text, before_at timestamp with time zone, before_id uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.qitta_admin_queue(queue text, before_at timestamp with time zone, before_id uuid) TO service_role;
GRANT EXECUTE ON FUNCTION public.qitta_admin_queue(queue text, before_at timestamp with time zone, before_id uuid) TO authenticated;
REVOKE ALL ON FUNCTION public.qitta_agreement_terms() FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.qitta_agreement_terms() TO service_role;
GRANT EXECUTE ON FUNCTION public.qitta_agreement_terms() TO anon;
GRANT EXECUTE ON FUNCTION public.qitta_agreement_terms() TO authenticated;
REVOKE ALL ON FUNCTION public.qitta_application(aid uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.qitta_application(aid uuid) TO service_role;
GRANT EXECUTE ON FUNCTION public.qitta_application(aid uuid) TO authenticated;
REVOKE ALL ON FUNCTION public.qitta_catalogue(filters jsonb) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.qitta_catalogue(filters jsonb) TO service_role;
GRANT EXECUTE ON FUNCTION public.qitta_catalogue(filters jsonb) TO anon;
GRANT EXECUTE ON FUNCTION public.qitta_catalogue(filters jsonb) TO authenticated;
REVOKE ALL ON FUNCTION public.qitta_export() FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.qitta_export() TO service_role;
GRANT EXECUTE ON FUNCTION public.qitta_export() TO authenticated;
REVOKE ALL ON FUNCTION public.qitta_messages(aid uuid, before_at timestamp with time zone, before_id uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.qitta_messages(aid uuid, before_at timestamp with time zone, before_id uuid) TO service_role;
GRANT EXECUTE ON FUNCTION public.qitta_messages(aid uuid, before_at timestamp with time zone, before_id uuid) TO authenticated;
REVOKE ALL ON FUNCTION public.qitta_public_cat(cid uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.qitta_public_cat(cid uuid) TO service_role;
GRANT EXECUTE ON FUNCTION public.qitta_public_cat(cid uuid) TO anon;
GRANT EXECUTE ON FUNCTION public.qitta_public_cat(cid uuid) TO authenticated;
REVOKE ALL ON FUNCTION public.qitta_public_listing(cid uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.qitta_public_listing(cid uuid) TO service_role;
GRANT EXECUTE ON FUNCTION public.qitta_public_listing(cid uuid) TO anon;
GRANT EXECUTE ON FUNCTION public.qitta_public_listing(cid uuid) TO authenticated;
REVOKE ALL ON FUNCTION public.qitta_rescuer_contact(rid uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.qitta_rescuer_contact(rid uuid) TO service_role;
GRANT EXECUTE ON FUNCTION public.qitta_rescuer_contact(rid uuid) TO authenticated;
REVOKE ALL ON FUNCTION public.qitta_tails(page_size integer, before_at timestamp with time zone, before_id uuid, cat_filter uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.qitta_tails(page_size integer, before_at timestamp with time zone, before_id uuid, cat_filter uuid) TO service_role;
GRANT EXECUTE ON FUNCTION public.qitta_tails(page_size integer, before_at timestamp with time zone, before_id uuid, cat_filter uuid) TO anon;
GRANT EXECUTE ON FUNCTION public.qitta_tails(page_size integer, before_at timestamp with time zone, before_id uuid, cat_filter uuid) TO authenticated;
REVOKE ALL ON FUNCTION public.qitta_workspace() FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.qitta_workspace() TO service_role;
GRANT EXECUTE ON FUNCTION public.qitta_workspace() TO authenticated;
REVOKE ALL ON FUNCTION public.queue_due_chats() FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.queue_due_chats() TO service_role;
REVOKE ALL ON FUNCTION public.refresh_cat_health(cid uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.refresh_cat_health(cid uuid) TO service_role;
REVOKE ALL ON FUNCTION public.refresh_health_trigger() FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.refresh_health_trigger() TO service_role;
REVOKE ALL ON FUNCTION public.rescuer_card(r rescuers) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.rescuer_card(r rescuers) TO service_role;
REVOKE ALL ON FUNCTION public.review_listing_text(listing jsonb) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.review_listing_text(listing jsonb) TO service_role;
REVOKE ALL ON FUNCTION public.review_rescuer(p jsonb) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.review_rescuer(p jsonb) TO service_role;
REVOKE ALL ON FUNCTION public.run_maintenance() FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.run_maintenance() TO service_role;
REVOKE ALL ON FUNCTION public.save_listing_update(p jsonb) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.save_listing_update(p jsonb) TO service_role;
REVOKE ALL ON FUNCTION public.sign_adoption(p jsonb) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.sign_adoption(p jsonb) TO service_role;
REVOKE ALL ON FUNCTION public.start_maintenance() FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.start_maintenance() TO service_role;
REVOKE ALL ON FUNCTION public.unread_count(aid uuid, viewer uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.unread_count(aid uuid, viewer uuid) TO service_role;
REVOKE ALL ON FUNCTION public.valid_cat_media_url(value text, owner uuid, cid uuid, video boolean) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.valid_cat_media_url(value text, owner uuid, cid uuid, video boolean) TO service_role;
REVOKE ALL ON SEQUENCE public.audit_log_id_seq FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON SEQUENCE public.audit_log_id_seq TO anon;
GRANT UPDATE ON SEQUENCE public.audit_log_id_seq TO anon;
GRANT USAGE ON SEQUENCE public.audit_log_id_seq TO anon;
GRANT SELECT ON SEQUENCE public.audit_log_id_seq TO authenticated;
GRANT UPDATE ON SEQUENCE public.audit_log_id_seq TO authenticated;
GRANT USAGE ON SEQUENCE public.audit_log_id_seq TO authenticated;
GRANT SELECT ON SEQUENCE public.audit_log_id_seq TO service_role;
GRANT UPDATE ON SEQUENCE public.audit_log_id_seq TO service_role;
GRANT USAGE ON SEQUENCE public.audit_log_id_seq TO service_role;
REVOKE ALL ON SEQUENCE public.messages_message_no_seq FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON SEQUENCE public.messages_message_no_seq TO anon;
GRANT UPDATE ON SEQUENCE public.messages_message_no_seq TO anon;
GRANT USAGE ON SEQUENCE public.messages_message_no_seq TO anon;
GRANT SELECT ON SEQUENCE public.messages_message_no_seq TO authenticated;
GRANT UPDATE ON SEQUENCE public.messages_message_no_seq TO authenticated;
GRANT USAGE ON SEQUENCE public.messages_message_no_seq TO authenticated;
GRANT SELECT ON SEQUENCE public.messages_message_no_seq TO service_role;
GRANT UPDATE ON SEQUENCE public.messages_message_no_seq TO service_role;
GRANT USAGE ON SEQUENCE public.messages_message_no_seq TO service_role;
REVOKE ALL ON TABLE public.account_deletion_challenges FROM PUBLIC, anon, authenticated, service_role;
GRANT INSERT ON TABLE public.account_deletion_challenges TO service_role;
GRANT SELECT ON TABLE public.account_deletion_challenges TO service_role;
GRANT UPDATE ON TABLE public.account_deletion_challenges TO service_role;
GRANT DELETE ON TABLE public.account_deletion_challenges TO service_role;
GRANT TRUNCATE ON TABLE public.account_deletion_challenges TO service_role;
GRANT REFERENCES ON TABLE public.account_deletion_challenges TO service_role;
GRANT TRIGGER ON TABLE public.account_deletion_challenges TO service_role;
GRANT MAINTAIN ON TABLE public.account_deletion_challenges TO service_role;
REVOKE ALL ON TABLE public.account_deletions FROM PUBLIC, anon, authenticated, service_role;
GRANT INSERT ON TABLE public.account_deletions TO anon;
GRANT SELECT ON TABLE public.account_deletions TO anon;
GRANT UPDATE ON TABLE public.account_deletions TO anon;
GRANT DELETE ON TABLE public.account_deletions TO anon;
GRANT TRUNCATE ON TABLE public.account_deletions TO anon;
GRANT REFERENCES ON TABLE public.account_deletions TO anon;
GRANT TRIGGER ON TABLE public.account_deletions TO anon;
GRANT MAINTAIN ON TABLE public.account_deletions TO anon;
GRANT INSERT ON TABLE public.account_deletions TO authenticated;
GRANT SELECT ON TABLE public.account_deletions TO authenticated;
GRANT UPDATE ON TABLE public.account_deletions TO authenticated;
GRANT DELETE ON TABLE public.account_deletions TO authenticated;
GRANT TRUNCATE ON TABLE public.account_deletions TO authenticated;
GRANT REFERENCES ON TABLE public.account_deletions TO authenticated;
GRANT TRIGGER ON TABLE public.account_deletions TO authenticated;
GRANT MAINTAIN ON TABLE public.account_deletions TO authenticated;
GRANT INSERT ON TABLE public.account_deletions TO service_role;
GRANT SELECT ON TABLE public.account_deletions TO service_role;
GRANT UPDATE ON TABLE public.account_deletions TO service_role;
GRANT DELETE ON TABLE public.account_deletions TO service_role;
GRANT TRUNCATE ON TABLE public.account_deletions TO service_role;
GRANT REFERENCES ON TABLE public.account_deletions TO service_role;
GRANT TRIGGER ON TABLE public.account_deletions TO service_role;
GRANT MAINTAIN ON TABLE public.account_deletions TO service_role;
REVOKE ALL ON TABLE public.adopter_profiles FROM PUBLIC, anon, authenticated, service_role;
GRANT INSERT ON TABLE public.adopter_profiles TO service_role;
GRANT SELECT ON TABLE public.adopter_profiles TO service_role;
GRANT UPDATE ON TABLE public.adopter_profiles TO service_role;
GRANT DELETE ON TABLE public.adopter_profiles TO service_role;
GRANT TRUNCATE ON TABLE public.adopter_profiles TO service_role;
GRANT REFERENCES ON TABLE public.adopter_profiles TO service_role;
GRANT TRIGGER ON TABLE public.adopter_profiles TO service_role;
GRANT MAINTAIN ON TABLE public.adopter_profiles TO service_role;
GRANT SELECT ON TABLE public.adopter_profiles TO authenticated;
REVOKE ALL ON TABLE public.agreement_configuration FROM PUBLIC, anon, authenticated, service_role;
GRANT INSERT ON TABLE public.agreement_configuration TO service_role;
GRANT SELECT ON TABLE public.agreement_configuration TO service_role;
GRANT UPDATE ON TABLE public.agreement_configuration TO service_role;
GRANT DELETE ON TABLE public.agreement_configuration TO service_role;
GRANT TRUNCATE ON TABLE public.agreement_configuration TO service_role;
GRANT REFERENCES ON TABLE public.agreement_configuration TO service_role;
GRANT TRIGGER ON TABLE public.agreement_configuration TO service_role;
GRANT MAINTAIN ON TABLE public.agreement_configuration TO service_role;
REVOKE ALL ON TABLE public.agreement_versions FROM PUBLIC, anon, authenticated, service_role;
GRANT INSERT ON TABLE public.agreement_versions TO service_role;
GRANT SELECT ON TABLE public.agreement_versions TO service_role;
GRANT UPDATE ON TABLE public.agreement_versions TO service_role;
GRANT DELETE ON TABLE public.agreement_versions TO service_role;
GRANT TRUNCATE ON TABLE public.agreement_versions TO service_role;
GRANT REFERENCES ON TABLE public.agreement_versions TO service_role;
GRANT TRIGGER ON TABLE public.agreement_versions TO service_role;
GRANT MAINTAIN ON TABLE public.agreement_versions TO service_role;
REVOKE ALL ON TABLE public.agreements FROM PUBLIC, anon, authenticated, service_role;
GRANT INSERT ON TABLE public.agreements TO service_role;
GRANT SELECT ON TABLE public.agreements TO service_role;
GRANT UPDATE ON TABLE public.agreements TO service_role;
GRANT DELETE ON TABLE public.agreements TO service_role;
GRANT TRUNCATE ON TABLE public.agreements TO service_role;
GRANT REFERENCES ON TABLE public.agreements TO service_role;
GRANT TRIGGER ON TABLE public.agreements TO service_role;
GRANT MAINTAIN ON TABLE public.agreements TO service_role;
GRANT SELECT ON TABLE public.agreements TO authenticated;
REVOKE ALL ON TABLE public.application_reads FROM PUBLIC, anon, authenticated, service_role;
GRANT INSERT ON TABLE public.application_reads TO anon;
GRANT SELECT ON TABLE public.application_reads TO anon;
GRANT UPDATE ON TABLE public.application_reads TO anon;
GRANT DELETE ON TABLE public.application_reads TO anon;
GRANT TRUNCATE ON TABLE public.application_reads TO anon;
GRANT REFERENCES ON TABLE public.application_reads TO anon;
GRANT TRIGGER ON TABLE public.application_reads TO anon;
GRANT MAINTAIN ON TABLE public.application_reads TO anon;
GRANT INSERT ON TABLE public.application_reads TO authenticated;
GRANT SELECT ON TABLE public.application_reads TO authenticated;
GRANT UPDATE ON TABLE public.application_reads TO authenticated;
GRANT DELETE ON TABLE public.application_reads TO authenticated;
GRANT TRUNCATE ON TABLE public.application_reads TO authenticated;
GRANT REFERENCES ON TABLE public.application_reads TO authenticated;
GRANT TRIGGER ON TABLE public.application_reads TO authenticated;
GRANT MAINTAIN ON TABLE public.application_reads TO authenticated;
GRANT INSERT ON TABLE public.application_reads TO service_role;
GRANT SELECT ON TABLE public.application_reads TO service_role;
GRANT UPDATE ON TABLE public.application_reads TO service_role;
GRANT DELETE ON TABLE public.application_reads TO service_role;
GRANT TRUNCATE ON TABLE public.application_reads TO service_role;
GRANT REFERENCES ON TABLE public.application_reads TO service_role;
GRANT TRIGGER ON TABLE public.application_reads TO service_role;
GRANT MAINTAIN ON TABLE public.application_reads TO service_role;
REVOKE ALL ON TABLE public.applications FROM PUBLIC, anon, authenticated, service_role;
GRANT INSERT ON TABLE public.applications TO service_role;
GRANT SELECT ON TABLE public.applications TO service_role;
GRANT UPDATE ON TABLE public.applications TO service_role;
GRANT DELETE ON TABLE public.applications TO service_role;
GRANT TRUNCATE ON TABLE public.applications TO service_role;
GRANT REFERENCES ON TABLE public.applications TO service_role;
GRANT TRIGGER ON TABLE public.applications TO service_role;
GRANT MAINTAIN ON TABLE public.applications TO service_role;
GRANT SELECT ON TABLE public.applications TO authenticated;
REVOKE ALL ON TABLE public.audit_log FROM PUBLIC, anon, authenticated, service_role;
GRANT INSERT ON TABLE public.audit_log TO service_role;
GRANT SELECT ON TABLE public.audit_log TO service_role;
GRANT UPDATE ON TABLE public.audit_log TO service_role;
GRANT DELETE ON TABLE public.audit_log TO service_role;
GRANT TRUNCATE ON TABLE public.audit_log TO service_role;
GRANT REFERENCES ON TABLE public.audit_log TO service_role;
GRANT TRIGGER ON TABLE public.audit_log TO service_role;
GRANT MAINTAIN ON TABLE public.audit_log TO service_role;
GRANT SELECT ON TABLE public.audit_log TO authenticated;
REVOKE ALL ON TABLE public.cat_health_cache FROM PUBLIC, anon, authenticated, service_role;
GRANT INSERT ON TABLE public.cat_health_cache TO anon;
GRANT SELECT ON TABLE public.cat_health_cache TO anon;
GRANT UPDATE ON TABLE public.cat_health_cache TO anon;
GRANT DELETE ON TABLE public.cat_health_cache TO anon;
GRANT TRUNCATE ON TABLE public.cat_health_cache TO anon;
GRANT REFERENCES ON TABLE public.cat_health_cache TO anon;
GRANT TRIGGER ON TABLE public.cat_health_cache TO anon;
GRANT MAINTAIN ON TABLE public.cat_health_cache TO anon;
GRANT INSERT ON TABLE public.cat_health_cache TO authenticated;
GRANT SELECT ON TABLE public.cat_health_cache TO authenticated;
GRANT UPDATE ON TABLE public.cat_health_cache TO authenticated;
GRANT DELETE ON TABLE public.cat_health_cache TO authenticated;
GRANT TRUNCATE ON TABLE public.cat_health_cache TO authenticated;
GRANT REFERENCES ON TABLE public.cat_health_cache TO authenticated;
GRANT TRIGGER ON TABLE public.cat_health_cache TO authenticated;
GRANT MAINTAIN ON TABLE public.cat_health_cache TO authenticated;
GRANT INSERT ON TABLE public.cat_health_cache TO service_role;
GRANT SELECT ON TABLE public.cat_health_cache TO service_role;
GRANT UPDATE ON TABLE public.cat_health_cache TO service_role;
GRANT DELETE ON TABLE public.cat_health_cache TO service_role;
GRANT TRUNCATE ON TABLE public.cat_health_cache TO service_role;
GRANT REFERENCES ON TABLE public.cat_health_cache TO service_role;
GRANT TRIGGER ON TABLE public.cat_health_cache TO service_role;
GRANT MAINTAIN ON TABLE public.cat_health_cache TO service_role;
REVOKE ALL ON TABLE public.cats FROM PUBLIC, anon, authenticated, service_role;
GRANT INSERT ON TABLE public.cats TO service_role;
GRANT SELECT ON TABLE public.cats TO service_role;
GRANT UPDATE ON TABLE public.cats TO service_role;
GRANT DELETE ON TABLE public.cats TO service_role;
GRANT TRUNCATE ON TABLE public.cats TO service_role;
GRANT REFERENCES ON TABLE public.cats TO service_role;
GRANT TRIGGER ON TABLE public.cats TO service_role;
GRANT MAINTAIN ON TABLE public.cats TO service_role;
GRANT SELECT ON TABLE public.cats TO authenticated;
REVOKE ALL ON TABLE public.checkin_uploads FROM PUBLIC, anon, authenticated, service_role;
GRANT INSERT ON TABLE public.checkin_uploads TO service_role;
GRANT SELECT ON TABLE public.checkin_uploads TO service_role;
GRANT UPDATE ON TABLE public.checkin_uploads TO service_role;
GRANT DELETE ON TABLE public.checkin_uploads TO service_role;
GRANT TRUNCATE ON TABLE public.checkin_uploads TO service_role;
GRANT REFERENCES ON TABLE public.checkin_uploads TO service_role;
GRANT TRIGGER ON TABLE public.checkin_uploads TO service_role;
GRANT MAINTAIN ON TABLE public.checkin_uploads TO service_role;
REVOKE ALL ON TABLE public.checkins FROM PUBLIC, anon, authenticated, service_role;
GRANT INSERT ON TABLE public.checkins TO service_role;
GRANT SELECT ON TABLE public.checkins TO service_role;
GRANT UPDATE ON TABLE public.checkins TO service_role;
GRANT DELETE ON TABLE public.checkins TO service_role;
GRANT TRUNCATE ON TABLE public.checkins TO service_role;
GRANT REFERENCES ON TABLE public.checkins TO service_role;
GRANT TRIGGER ON TABLE public.checkins TO service_role;
GRANT MAINTAIN ON TABLE public.checkins TO service_role;
GRANT SELECT ON TABLE public.checkins TO authenticated;
REVOKE ALL ON TABLE public.content FROM PUBLIC, anon, authenticated, service_role;
GRANT INSERT ON TABLE public.content TO service_role;
GRANT SELECT ON TABLE public.content TO service_role;
GRANT UPDATE ON TABLE public.content TO service_role;
GRANT DELETE ON TABLE public.content TO service_role;
GRANT TRUNCATE ON TABLE public.content TO service_role;
GRANT REFERENCES ON TABLE public.content TO service_role;
GRANT TRIGGER ON TABLE public.content TO service_role;
GRANT MAINTAIN ON TABLE public.content TO service_role;
GRANT SELECT ON TABLE public.content TO anon;
GRANT SELECT ON TABLE public.content TO authenticated;
REVOKE ALL ON TABLE public.email_outbox FROM PUBLIC, anon, authenticated, service_role;
GRANT INSERT ON TABLE public.email_outbox TO service_role;
GRANT SELECT ON TABLE public.email_outbox TO service_role;
GRANT UPDATE ON TABLE public.email_outbox TO service_role;
GRANT DELETE ON TABLE public.email_outbox TO service_role;
GRANT TRUNCATE ON TABLE public.email_outbox TO service_role;
GRANT REFERENCES ON TABLE public.email_outbox TO service_role;
GRANT TRIGGER ON TABLE public.email_outbox TO service_role;
GRANT MAINTAIN ON TABLE public.email_outbox TO service_role;
REVOKE ALL ON TABLE public.health_records FROM PUBLIC, anon, authenticated, service_role;
GRANT INSERT ON TABLE public.health_records TO service_role;
GRANT SELECT ON TABLE public.health_records TO service_role;
GRANT UPDATE ON TABLE public.health_records TO service_role;
GRANT DELETE ON TABLE public.health_records TO service_role;
GRANT TRUNCATE ON TABLE public.health_records TO service_role;
GRANT REFERENCES ON TABLE public.health_records TO service_role;
GRANT TRIGGER ON TABLE public.health_records TO service_role;
GRANT MAINTAIN ON TABLE public.health_records TO service_role;
GRANT SELECT ON TABLE public.health_records TO authenticated;
REVOKE ALL ON TABLE public.listing_updates FROM PUBLIC, anon, authenticated, service_role;
GRANT INSERT ON TABLE public.listing_updates TO anon;
GRANT SELECT ON TABLE public.listing_updates TO anon;
GRANT UPDATE ON TABLE public.listing_updates TO anon;
GRANT DELETE ON TABLE public.listing_updates TO anon;
GRANT TRUNCATE ON TABLE public.listing_updates TO anon;
GRANT REFERENCES ON TABLE public.listing_updates TO anon;
GRANT TRIGGER ON TABLE public.listing_updates TO anon;
GRANT MAINTAIN ON TABLE public.listing_updates TO anon;
GRANT INSERT ON TABLE public.listing_updates TO authenticated;
GRANT SELECT ON TABLE public.listing_updates TO authenticated;
GRANT UPDATE ON TABLE public.listing_updates TO authenticated;
GRANT DELETE ON TABLE public.listing_updates TO authenticated;
GRANT TRUNCATE ON TABLE public.listing_updates TO authenticated;
GRANT REFERENCES ON TABLE public.listing_updates TO authenticated;
GRANT TRIGGER ON TABLE public.listing_updates TO authenticated;
GRANT MAINTAIN ON TABLE public.listing_updates TO authenticated;
GRANT INSERT ON TABLE public.listing_updates TO service_role;
GRANT SELECT ON TABLE public.listing_updates TO service_role;
GRANT UPDATE ON TABLE public.listing_updates TO service_role;
GRANT DELETE ON TABLE public.listing_updates TO service_role;
GRANT TRUNCATE ON TABLE public.listing_updates TO service_role;
GRANT REFERENCES ON TABLE public.listing_updates TO service_role;
GRANT TRIGGER ON TABLE public.listing_updates TO service_role;
GRANT MAINTAIN ON TABLE public.listing_updates TO service_role;
REVOKE ALL ON TABLE public.maintenance_failures FROM PUBLIC, anon, authenticated, service_role;
GRANT INSERT ON TABLE public.maintenance_failures TO service_role;
GRANT SELECT ON TABLE public.maintenance_failures TO service_role;
GRANT UPDATE ON TABLE public.maintenance_failures TO service_role;
GRANT DELETE ON TABLE public.maintenance_failures TO service_role;
GRANT TRUNCATE ON TABLE public.maintenance_failures TO service_role;
GRANT REFERENCES ON TABLE public.maintenance_failures TO service_role;
GRANT TRIGGER ON TABLE public.maintenance_failures TO service_role;
GRANT MAINTAIN ON TABLE public.maintenance_failures TO service_role;
REVOKE ALL ON TABLE public.maintenance_state FROM PUBLIC, anon, authenticated, service_role;
GRANT INSERT ON TABLE public.maintenance_state TO service_role;
GRANT SELECT ON TABLE public.maintenance_state TO service_role;
GRANT UPDATE ON TABLE public.maintenance_state TO service_role;
GRANT DELETE ON TABLE public.maintenance_state TO service_role;
GRANT TRUNCATE ON TABLE public.maintenance_state TO service_role;
GRANT REFERENCES ON TABLE public.maintenance_state TO service_role;
GRANT TRIGGER ON TABLE public.maintenance_state TO service_role;
GRANT MAINTAIN ON TABLE public.maintenance_state TO service_role;
REVOKE ALL ON TABLE public.media_assets FROM PUBLIC, anon, authenticated, service_role;
GRANT INSERT ON TABLE public.media_assets TO service_role;
GRANT SELECT ON TABLE public.media_assets TO service_role;
GRANT UPDATE ON TABLE public.media_assets TO service_role;
GRANT DELETE ON TABLE public.media_assets TO service_role;
GRANT TRUNCATE ON TABLE public.media_assets TO service_role;
GRANT REFERENCES ON TABLE public.media_assets TO service_role;
GRANT TRIGGER ON TABLE public.media_assets TO service_role;
GRANT MAINTAIN ON TABLE public.media_assets TO service_role;
REVOKE ALL ON TABLE public.messages FROM PUBLIC, anon, authenticated, service_role;
GRANT INSERT ON TABLE public.messages TO service_role;
GRANT SELECT ON TABLE public.messages TO service_role;
GRANT UPDATE ON TABLE public.messages TO service_role;
GRANT DELETE ON TABLE public.messages TO service_role;
GRANT TRUNCATE ON TABLE public.messages TO service_role;
GRANT REFERENCES ON TABLE public.messages TO service_role;
GRANT TRIGGER ON TABLE public.messages TO service_role;
GRANT MAINTAIN ON TABLE public.messages TO service_role;
GRANT SELECT ON TABLE public.messages TO authenticated;
REVOKE ALL ON TABLE public.profiles FROM PUBLIC, anon, authenticated, service_role;
GRANT INSERT ON TABLE public.profiles TO service_role;
GRANT SELECT ON TABLE public.profiles TO service_role;
GRANT UPDATE ON TABLE public.profiles TO service_role;
GRANT DELETE ON TABLE public.profiles TO service_role;
GRANT TRUNCATE ON TABLE public.profiles TO service_role;
GRANT REFERENCES ON TABLE public.profiles TO service_role;
GRANT TRIGGER ON TABLE public.profiles TO service_role;
GRANT MAINTAIN ON TABLE public.profiles TO service_role;
GRANT SELECT ON TABLE public.profiles TO authenticated;
REVOKE ALL ON TABLE public.rate_buckets FROM PUBLIC, anon, authenticated, service_role;
GRANT INSERT ON TABLE public.rate_buckets TO service_role;
GRANT SELECT ON TABLE public.rate_buckets TO service_role;
GRANT UPDATE ON TABLE public.rate_buckets TO service_role;
GRANT DELETE ON TABLE public.rate_buckets TO service_role;
GRANT TRUNCATE ON TABLE public.rate_buckets TO service_role;
GRANT REFERENCES ON TABLE public.rate_buckets TO service_role;
GRANT TRIGGER ON TABLE public.rate_buckets TO service_role;
GRANT MAINTAIN ON TABLE public.rate_buckets TO service_role;
REVOKE ALL ON TABLE public.reminders FROM PUBLIC, anon, authenticated, service_role;
GRANT INSERT ON TABLE public.reminders TO service_role;
GRANT SELECT ON TABLE public.reminders TO service_role;
GRANT UPDATE ON TABLE public.reminders TO service_role;
GRANT DELETE ON TABLE public.reminders TO service_role;
GRANT TRUNCATE ON TABLE public.reminders TO service_role;
GRANT REFERENCES ON TABLE public.reminders TO service_role;
GRANT TRIGGER ON TABLE public.reminders TO service_role;
GRANT MAINTAIN ON TABLE public.reminders TO service_role;
GRANT SELECT ON TABLE public.reminders TO authenticated;
REVOKE ALL ON TABLE public.reports FROM PUBLIC, anon, authenticated, service_role;
GRANT INSERT ON TABLE public.reports TO service_role;
GRANT SELECT ON TABLE public.reports TO service_role;
GRANT UPDATE ON TABLE public.reports TO service_role;
GRANT DELETE ON TABLE public.reports TO service_role;
GRANT TRUNCATE ON TABLE public.reports TO service_role;
GRANT REFERENCES ON TABLE public.reports TO service_role;
GRANT TRIGGER ON TABLE public.reports TO service_role;
GRANT MAINTAIN ON TABLE public.reports TO service_role;
GRANT SELECT ON TABLE public.reports TO authenticated;
REVOKE ALL ON TABLE public.rescuers FROM PUBLIC, anon, authenticated, service_role;
GRANT INSERT ON TABLE public.rescuers TO service_role;
GRANT SELECT ON TABLE public.rescuers TO service_role;
GRANT UPDATE ON TABLE public.rescuers TO service_role;
GRANT DELETE ON TABLE public.rescuers TO service_role;
GRANT TRUNCATE ON TABLE public.rescuers TO service_role;
GRANT REFERENCES ON TABLE public.rescuers TO service_role;
GRANT TRIGGER ON TABLE public.rescuers TO service_role;
GRANT MAINTAIN ON TABLE public.rescuers TO service_role;
REVOKE ALL ON TABLE public.saved_cats FROM PUBLIC, anon, authenticated, service_role;
GRANT INSERT ON TABLE public.saved_cats TO service_role;
GRANT SELECT ON TABLE public.saved_cats TO service_role;
GRANT UPDATE ON TABLE public.saved_cats TO service_role;
GRANT DELETE ON TABLE public.saved_cats TO service_role;
GRANT TRUNCATE ON TABLE public.saved_cats TO service_role;
GRANT REFERENCES ON TABLE public.saved_cats TO service_role;
GRANT TRIGGER ON TABLE public.saved_cats TO service_role;
GRANT MAINTAIN ON TABLE public.saved_cats TO service_role;
GRANT SELECT ON TABLE public.saved_cats TO authenticated;
REVOKE ALL ON TABLE public.settings FROM PUBLIC, anon, authenticated, service_role;
GRANT INSERT ON TABLE public.settings TO service_role;
GRANT SELECT ON TABLE public.settings TO service_role;
GRANT UPDATE ON TABLE public.settings TO service_role;
GRANT DELETE ON TABLE public.settings TO service_role;
GRANT TRUNCATE ON TABLE public.settings TO service_role;
GRANT REFERENCES ON TABLE public.settings TO service_role;
GRANT TRIGGER ON TABLE public.settings TO service_role;
GRANT MAINTAIN ON TABLE public.settings TO service_role;
GRANT SELECT ON TABLE public.settings TO anon;
GRANT SELECT ON TABLE public.settings TO authenticated;
REVOKE ALL ON TABLE public.storage_cleanup_jobs FROM PUBLIC, anon, authenticated, service_role;
GRANT INSERT ON TABLE public.storage_cleanup_jobs TO anon;
GRANT SELECT ON TABLE public.storage_cleanup_jobs TO anon;
GRANT UPDATE ON TABLE public.storage_cleanup_jobs TO anon;
GRANT DELETE ON TABLE public.storage_cleanup_jobs TO anon;
GRANT TRUNCATE ON TABLE public.storage_cleanup_jobs TO anon;
GRANT REFERENCES ON TABLE public.storage_cleanup_jobs TO anon;
GRANT TRIGGER ON TABLE public.storage_cleanup_jobs TO anon;
GRANT MAINTAIN ON TABLE public.storage_cleanup_jobs TO anon;
GRANT INSERT ON TABLE public.storage_cleanup_jobs TO authenticated;
GRANT SELECT ON TABLE public.storage_cleanup_jobs TO authenticated;
GRANT UPDATE ON TABLE public.storage_cleanup_jobs TO authenticated;
GRANT DELETE ON TABLE public.storage_cleanup_jobs TO authenticated;
GRANT TRUNCATE ON TABLE public.storage_cleanup_jobs TO authenticated;
GRANT REFERENCES ON TABLE public.storage_cleanup_jobs TO authenticated;
GRANT TRIGGER ON TABLE public.storage_cleanup_jobs TO authenticated;
GRANT MAINTAIN ON TABLE public.storage_cleanup_jobs TO authenticated;
GRANT INSERT ON TABLE public.storage_cleanup_jobs TO service_role;
GRANT SELECT ON TABLE public.storage_cleanup_jobs TO service_role;
GRANT UPDATE ON TABLE public.storage_cleanup_jobs TO service_role;
GRANT DELETE ON TABLE public.storage_cleanup_jobs TO service_role;
GRANT TRUNCATE ON TABLE public.storage_cleanup_jobs TO service_role;
GRANT REFERENCES ON TABLE public.storage_cleanup_jobs TO service_role;
GRANT TRIGGER ON TABLE public.storage_cleanup_jobs TO service_role;
GRANT MAINTAIN ON TABLE public.storage_cleanup_jobs TO service_role;

GRANT SELECT (id) ON TABLE public.rescuers TO authenticated;
GRANT SELECT (name) ON TABLE public.rescuers TO authenticated;
GRANT SELECT (name_ar) ON TABLE public.rescuers TO authenticated;
GRANT SELECT (kind) ON TABLE public.rescuers TO authenticated;
GRANT SELECT (emirates) ON TABLE public.rescuers TO authenticated;
GRANT SELECT (instagram) ON TABLE public.rescuers TO authenticated;
GRANT SELECT (website) ON TABLE public.rescuers TO authenticated;
GRANT SELECT (clinic) ON TABLE public.rescuers TO authenticated;
GRANT SELECT (whatsapp_public) ON TABLE public.rescuers TO authenticated;
GRANT SELECT (status) ON TABLE public.rescuers TO authenticated;
GRANT SELECT (approved_by) ON TABLE public.rescuers TO authenticated;
GRANT SELECT (approved_at) ON TABLE public.rescuers TO authenticated;
GRANT SELECT (created_at) ON TABLE public.rescuers TO authenticated;

-- Supabase-managed schema integration
INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
 VALUES ('agreements','agreements','f','5242880','{application/pdf}');
INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
 VALUES ('cat-media','cat-media','t','16777216','{image/webp,image/jpeg,video/mp4}');
INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
 VALUES ('checkins','checkins','f','5242880','{image/webp,image/jpeg}');
INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
 VALUES ('vet-documents','vet-documents','f','10485760','{application/pdf,image/jpeg,image/png}');

CREATE POLICY agreement_participants ON storage.objects AS PERMISSIVE FOR SELECT TO authenticated USING (((bucket_id = 'agreements'::text) AND (EXISTS ( SELECT 1
   FROM agreements g
  WHERE ((g.document_path = objects.name) AND (g.voided_at IS NULL) AND ((NOT g.requires_rescuer_confirmation) OR (g.rescuer_confirmed_at IS NOT NULL)) AND can_access_app(g.application_id))))));
CREATE POLICY read_checkins ON storage.objects AS PERMISSIVE FOR SELECT TO authenticated USING (((bucket_id = 'checkins'::text) AND (EXISTS ( SELECT 1
   FROM checkins k
  WHERE ((k.photo = objects.name) AND can_access_app(k.application_id))))));
CREATE POLICY read_vet_files ON storage.objects AS PERMISSIVE FOR SELECT TO authenticated USING (((bucket_id = 'vet-documents'::text) AND (EXISTS ( SELECT 1
   FROM profiles
  WHERE ((profiles.id = auth.uid()) AND (profiles.deleted_at IS NULL)))) AND (((storage.foldername(name))[1] = (auth.uid())::text) OR is_admin())));
CREATE POLICY upload_vet_files ON storage.objects AS PERMISSIVE FOR INSERT TO authenticated WITH CHECK (((bucket_id = 'vet-documents'::text) AND ((storage.foldername(name))[1] = (auth.uid())::text) AND (EXISTS ( SELECT 1
   FROM rescuers
  WHERE ((rescuers.id = auth.uid()) AND (rescuers.status = 'approved'::text))))));

CREATE TRIGGER on_qitta_signup AFTER INSERT ON auth.users FOR EACH ROW EXECUTE FUNCTION handle_signup();

ALTER PUBLICATION supabase_realtime ADD TABLE public.application_reads;
ALTER PUBLICATION supabase_realtime ADD TABLE public.applications;
ALTER PUBLICATION supabase_realtime ADD TABLE public.messages;
ALTER PUBLICATION supabase_realtime ADD TABLE public.profiles;

COMMIT;
