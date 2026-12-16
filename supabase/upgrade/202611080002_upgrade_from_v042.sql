BEGIN;

ALTER TABLE public.agreements
    ADD COLUMN requires_rescuer_confirmation boolean NOT NULL DEFAULT FALSE,
    ADD COLUMN rescuer_typed_name text,
    ADD COLUMN rescuer_confirmed_at timestamptz,
    ADD COLUMN rescuer_confirmed_by uuid REFERENCES public.profiles(id),
    ADD CONSTRAINT agreement_rescuer_confirmation_complete CHECK (
        (rescuer_confirmed_at IS NULL AND rescuer_typed_name IS NULL AND rescuer_confirmed_by IS NULL)
        OR (requires_rescuer_confirmation AND rescuer_confirmed_at IS NOT NULL
            AND rescuer_typed_name IS NOT NULL AND char_length(rescuer_typed_name) BETWEEN 2 AND 150
            AND rescuer_confirmed_by IS NOT NULL)
    );

CREATE TABLE public.account_deletion_challenges (
    actor_id uuid PRIMARY KEY REFERENCES public.profiles(id) ON DELETE CASCADE,
    session_id uuid NOT NULL,
    code_digest text NOT NULL CHECK (code_digest ~ '^[0-9a-f]{64}$'),
    expires_at timestamptz NOT NULL,
    attempts integer NOT NULL DEFAULT 0 CHECK (attempts BETWEEN 0 AND 5)
);
ALTER TABLE public.account_deletion_challenges ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.account_deletion_challenges FROM PUBLIC, anon, authenticated;

CREATE INDEX checkins_application ON public.checkins (application_id, created_at DESC);
CREATE INDEX checkins_moderation_queue ON public.checkins (created_at DESC, id DESC)
    WHERE publication_requested AND moderation_status IN ('pending', 'approved');
CREATE INDEX rescuers_pending_queue ON public.rescuers (created_at DESC, id DESC)
    WHERE status = 'pending';
CREATE INDEX reports_open_queue ON public.reports (created_at DESC, id DESC) WHERE NOT resolved;
CREATE INDEX cats_catalogue_order ON public.cats ((coalesce(published_at, created_at)), id)
    WHERE status IN ('available', 'reserved', 'coming_soon');
CREATE INDEX listing_updates_queue ON public.listing_updates (submitted_at DESC, cat_id);
CREATE INDEX cats_listing_review ON public.cats (created_at DESC, id DESC)
    WHERE status IN ('in_review','paused','coming_soon');
CREATE INDEX apps_review_order ON public.applications (created_at DESC, id DESC);

UPDATE storage.buckets SET file_size_limit = 16777216 WHERE id = 'cat-media';


CREATE OR REPLACE FUNCTION public.normalize_contact_digits(value text)
RETURNS text LANGUAGE sql IMMUTABLE AS $$
    SELECT translate(value, '٠١٢٣٤٥٦٧٨٩۰۱۲۳۴۵۶۷۸۹', '01234567890123456789')
$$;

create or replace function public.mask_contact(value text) returns text language sql immutable set search_path=public as $$select regexp_replace(regexp_replace(normalize_contact_digits(value),'[^\s@]+@[^\s@]+\.[^\s@]+','[•••]','g'),'(?<![0-9])(?![0-9]{2}[ /-][0-9]{2}[ /-][0-9]{4}(?![0-9]))((\+?971|00971)[ ()-]*5([ ()-]*[0-9]){8}|05([ ()-]*[0-9]){8})(?![0-9])','[•••]','g')$$;

CREATE OR REPLACE FUNCTION public.review_listing_text(listing jsonb)
RETURNS jsonb LANGUAGE plpgsql IMMUTABLE SET search_path = public AS $$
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

CREATE OR REPLACE FUNCTION public.save_listing_update (p jsonb)
    RETURNS jsonb
    LANGUAGE plpgsql
    SECURITY DEFINER
    SET search_path = public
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

CREATE OR REPLACE FUNCTION public.publish_pair (p jsonb, soon boolean DEFAULT FALSE)
    RETURNS jsonb
    LANGUAGE plpgsql
    SECURITY DEFINER
    SET search_path = public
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


CREATE OR REPLACE FUNCTION public.qitta_rescuer_contact (rid uuid)
    RETURNS jsonb
    LANGUAGE plpgsql
    SECURITY DEFINER
    SET search_path = public
    AS $$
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
$$;


-- A service caller delivers the code to the authenticated account's confirmed email.
CREATE OR REPLACE FUNCTION public.issue_deletion_challenge(actor uuid, session_key uuid, digest text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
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

CREATE OR REPLACE FUNCTION public.authorize_account_deletion(actor uuid, session_key uuid, digest text)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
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


CREATE OR REPLACE FUNCTION public.sign_adoption (p jsonb)
    RETURNS jsonb
    LANGUAGE plpgsql
    SECURITY DEFINER
    SET search_path = public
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

CREATE OR REPLACE FUNCTION public.confirm_adoption(p jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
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

CREATE OR REPLACE FUNCTION public.agreement_downloadable (aid uuid)
    RETURNS boolean
    LANGUAGE plpgsql
    STABLE
    SECURITY DEFINER
    SET search_path = public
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

DROP POLICY agreement_participants ON storage.objects;

CREATE POLICY agreement_participants ON storage.objects
    FOR SELECT TO authenticated
    USING (bucket_id = 'agreements'
        AND EXISTS (
            SELECT
                1
            FROM
                public.agreements g
            WHERE
                g.document_path = name
                AND g.voided_at IS NULL
                AND (NOT g.requires_rescuer_confirmation OR g.rescuer_confirmed_at IS NOT NULL)
                AND public.can_access_app (g.application_id)));


CREATE OR REPLACE FUNCTION public.rescuer_card(r public.rescuers)
RETURNS jsonb LANGUAGE sql IMMUTABLE SET search_path = public AS $$
    SELECT to_jsonb(r) - ARRAY['whatsapp', 'clinic', 'approved_by', 'approved_at']
$$;

CREATE OR REPLACE FUNCTION public.qitta_catalogue(filters jsonb DEFAULT '{}')
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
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

CREATE OR REPLACE FUNCTION public.browse_cats()
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
    SELECT qitta_catalogue()
$$;

CREATE OR REPLACE FUNCTION public.qitta_public_listing(cid uuid)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
    SELECT jsonb_build_object('cat', cat,
        'rescuers', coalesce((SELECT jsonb_agg(rescuer_card(r)) FROM rescuers r
            WHERE r.id = (cat ->> 'rescuer_id')::uuid AND r.status = 'approved'), '[]'))
    FROM (SELECT qitta_public_cat(cid) cat) result
$$;


CREATE OR REPLACE FUNCTION public.agreement_view(g public.agreements)
RETURNS jsonb LANGUAGE sql STABLE SET search_path = public AS $$
    SELECT jsonb_build_object('id', g.id, 'name', g.typed_name, 'at', g.signed_at,
        'version', g.version, 'clauses', g.clauses, 'cats', g.cat_snapshot,
        'spay_by', g.spay_by, 'voided_at', g.voided_at, 'ended_at', g.ended_at,
        'rescuer', g.rescuer_snapshot, 'fee', g.fee_snapshot, 'locale', g.locale,
        'requires_rescuer_confirmation', g.requires_rescuer_confirmation,
        'rescuer_typed_name', g.rescuer_typed_name, 'rescuer_confirmed_at', g.rescuer_confirmed_at)
$$;

CREATE OR REPLACE FUNCTION public.application_summary(a public.applications, viewer uuid)
RETURNS jsonb LANGUAGE sql STABLE SET search_path = public AS $$
    SELECT to_jsonb(a) || jsonb_build_object(
        'unread_count', unread_count(a.id, viewer),
        'last_read_no', coalesce((SELECT last_read_no FROM application_reads
            WHERE application_id = a.id AND user_id = viewer), 0),
        'last_message_no', coalesce((SELECT max(message_no) FROM messages WHERE application_id = a.id), 0),
        'messages', '[]'::jsonb,
        'agreement', (SELECT agreement_view(g) FROM agreements g WHERE g.application_id = a.id))
$$;

CREATE OR REPLACE FUNCTION public.qitta_application(aid uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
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

CREATE OR REPLACE FUNCTION public.qitta_workspace()
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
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


CREATE OR REPLACE FUNCTION public.qitta_admin_queue(queue text, before_at timestamptz DEFAULT NULL, before_id uuid DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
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


CREATE OR REPLACE FUNCTION public.qitta_action (p jsonb)
    RETURNS jsonb
    LANGUAGE plpgsql
    SECURITY DEFINER
    SET search_path = public
    AS $$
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
$$;


CREATE OR REPLACE FUNCTION public.action_delta (p jsonb, result jsonb)
    RETURNS jsonb
    LANGUAGE plpgsql
    STABLE
    SECURITY DEFINER
    SET search_path = public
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


CREATE OR REPLACE FUNCTION public.enrich_outbox ()
    RETURNS TRIGGER
    LANGUAGE plpgsql
    SECURITY DEFINER
    SET search_path = public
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


CREATE OR REPLACE FUNCTION public.maintenance_retention (page_size integer DEFAULT 100)
    RETURNS jsonb
    LANGUAGE plpgsql
    SECURITY DEFINER
    SET search_path = public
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


REVOKE ALL ON FUNCTION
    public.normalize_contact_digits(text), public.review_listing_text(jsonb),
    public.confirm_adoption(jsonb), public.agreement_view(public.agreements),
    public.rescuer_card(public.rescuers), public.application_summary(public.applications, uuid),
    public.issue_deletion_challenge(uuid, uuid, text), public.authorize_account_deletion(uuid, uuid, text),
    public.qitta_catalogue(jsonb), public.qitta_public_listing(uuid), public.qitta_admin_queue(text, timestamptz, uuid)
FROM PUBLIC, anon, authenticated;

GRANT EXECUTE ON FUNCTION public.qitta_catalogue(jsonb), public.qitta_public_listing(uuid) TO anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.qitta_admin_queue(text, timestamptz, uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.issue_deletion_challenge(uuid, uuid, text),
    public.authorize_account_deletion(uuid, uuid, text) TO service_role;

COMMIT;
