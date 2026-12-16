BEGIN;
-- Do not trust default privileges on a public-schema table, including on upgraded projects.
ALTER TABLE public.agreement_versions ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.agreement_versions FROM PUBLIC, anon, authenticated;
CREATE TABLE public.agreement_configuration (
    singleton boolean PRIMARY KEY DEFAULT TRUE CHECK (singleton),
    current_version integer NOT NULL REFERENCES public.agreement_versions (version)
);
ALTER TABLE public.agreement_configuration ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.agreement_configuration FROM PUBLIC, anon, authenticated;
GRANT SELECT, INSERT, UPDATE ON public.agreement_configuration TO service_role;
-- Version 2 is the reviewed version shipped with 0.4.0. Never select an unreviewed maximum.
INSERT INTO public.agreement_configuration (singleton, current_version)
    VALUES (TRUE, 2);
CREATE TABLE public.maintenance_state (
    step text PRIMARY KEY CHECK (step IN ('health', 'media', 'reminders', 'retention')),
    cycle_day date,
    cursor_value text,
    completed_at timestamptz,
    updated_at timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE public.maintenance_state ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.maintenance_state FROM PUBLIC, anon, authenticated;
GRANT SELECT, INSERT, UPDATE ON public.maintenance_state TO service_role;
INSERT INTO public.maintenance_state (step, completed_at)
SELECT
    unnest(ARRAY['health', 'media', 'reminders', 'retention']),
    now();
CREATE TABLE public.maintenance_failures (
    step text NOT NULL,
    entity_key text NOT NULL,
    last_error text NOT NULL,
    last_attempt_at timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (step, entity_key)
);
ALTER TABLE public.maintenance_failures ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.maintenance_failures FROM PUBLIC, anon, authenticated;
GRANT ALL ON public.maintenance_failures TO service_role;
-- Durable intents cover a crashed request between uploading a private check-in photo and saving it.
CREATE TABLE public.checkin_uploads (
    path text PRIMARY KEY,
    owner_id uuid NOT NULL REFERENCES public.profiles (id),
    application_id uuid NOT NULL REFERENCES public.applications (id) ON DELETE CASCADE,
    created_at timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE public.checkin_uploads ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.checkin_uploads FROM PUBLIC, anon, authenticated;
GRANT ALL ON public.checkin_uploads TO service_role;
CREATE INDEX chat_due_candidates ON public.application_reads (application_id, user_id, last_delivered_at);
CREATE INDEX media_cleanup_age_path ON public.media_assets (created_at, path);
CREATE INDEX applications_open_chat ON public.applications (id)
WHERE
    status IN ('pending', 'reviewing', 'approved');


CREATE OR REPLACE FUNCTION public.qitta_agreement_terms ()
    RETURNS jsonb
    LANGUAGE sql
    STABLE
    SECURITY DEFINER
    SET search_path = public
    AS $$
    SELECT
        jsonb_build_object('version', v.version, 'en', v.en, 'ar', v.ar)
    FROM
        agreement_configuration c
        JOIN agreement_versions v ON v.version = c.current_version
    WHERE
        c.singleton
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
            AND voided_at IS NULL
            AND ended_at IS NULL) THEN
    RAISE EXCEPTION 'agreementInactive';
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
                AND g.ended_at IS NULL
                AND public.can_access_app (g.application_id)));

REVOKE ALL ON FUNCTION public.agreement_downloadable (uuid) FROM PUBLIC, anon, authenticated;

GRANT EXECUTE ON FUNCTION public.agreement_downloadable (uuid) TO authenticated, service_role;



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
        keep_live = target.status IN ('available', 'reserved')
            AND EXISTS (
                SELECT
                    1
                FROM
                    health_records hr
                WHERE
                    hr.cat_id = cid
                    AND hr.verified_at IS NOT NULL
                    AND hr.data = h)
            AND (old_data - ARRAY['name', 'name_ar', 'story_en', 'story_ar']) = (d - ARRAY['name', 'name_ar', 'story_en', 'story_ar'])
            AND NOT ((coalesce(d ->> 'name', '') || ' ' || coalesce(d ->> 'name_ar', '') || ' ' || coalesce(d ->> 'story_en', '') || ' ' || coalesce(d ->> 'story_ar', '')) ~* '(for\s+sale|breeder|deposit|للبيع|عربون)');
        IF target.status = 'adopted' THEN
            RAISE EXCEPTION 'listingUnavailable';
        END IF;
        IF target.status IN ('available', 'reserved') AND NOT keep_live AND EXISTS (
            SELECT
                1
            FROM
                health_records
            WHERE
                cat_id = cid AND verified_at IS NOT NULL) AND (old_data - ARRAY['name', 'name_ar', 'story_en', 'story_ar', 'bonded_id']) = (d - ARRAY['name', 'name_ar', 'story_en', 'story_ar', 'bonded_id']) AND NOT ((coalesce(d ->> 'story_en', '') || ' ' || coalesce(d ->> 'story_ar', ''))~*'(for\s+sale|breeder|deposit|للبيع|عربون)') and coalesce(old_data->>'bonded_id','') = coalesce(d ->> 'bonded_id', '') THEN
            INSERT INTO listing_updates (cat_id, data, health)
                VALUES (cid, d, h)
            ON CONFLICT (cat_id)
                DO UPDATE SET
                    data = excluded.data, health = excluded.health, revision = gen_random_uuid (), submitted_at = now();
            INSERT INTO email_outbox (recipient_id, kind, entity_id, payload)
            SELECT
                id,
                'admin_listing',
                cid,
                jsonb_build_object('name', d ->> 'name')
            FROM
                profiles
            WHERE
                ROLE = 'admin'
                AND deleted_at IS NULL;
            RETURN jsonb_build_object('id', cid);
        END IF;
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
    IF keep_live THEN
        UPDATE
            cats
        SET
            data = d
        WHERE
            id = cid;
        UPDATE
            listing_updates
        SET
            data = data || jsonb_build_object('name', d -> 'name', 'name_ar', d -> 'name_ar', 'story_en', d -> 'story_en', 'story_ar', d -> 'story_ar'),
            revision = gen_random_uuid ()
        WHERE
            cat_id = cid;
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
    IF (coalesce(d ->> 'name', '') || ' ' || coalesce(d ->> 'name_ar', '') || ' ' || coalesce(d ->> 'story_en', '') || ' ' || coalesce(d ->> 'story_ar', '')) ~* '(for\s+sale|breeder|deposit|للبيع|عربون)' THEN
        INSERT INTO reports (reporter_id, target_id, target_type, reason)
            VALUES (uid, cid, 'cat', 'Auto flag');
    END IF;
    result = jsonb_build_object('id', cid);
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
        IF u.cat_id IS NOT NULL THEN
            IF (p -> 'revisions' ->> cid::text) IS DISTINCT FROM u.revision::text THEN
                RAISE EXCEPTION 'updateConflict';
            END IF;
            UPDATE
                cats
            SET
                data = u.data
            WHERE
                id = cid;
            UPDATE
                health_records
            SET
                data = u.health,
                verified_at = NULL,
                verified_by = NULL
            WHERE
                cat_id = cid;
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
                    AND u.cat_id IS NULL));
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
                cat_id = cid;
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

CREATE OR REPLACE FUNCTION public.review_rescuer (p jsonb)
    RETURNS jsonb
    LANGUAGE plpgsql
    SECURITY DEFINER
    SET search_path = public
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
ELSIF op IN ('message', 'change_application', 'withdraw', 'schedule', 'share_contact', 'agreement', 'handover', 'checkin', 'cancel_adoption', 'return_cat') THEN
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
        IF app.status IN ('declined', 'withdrawn', 'cancelled', 'returned') THEN
            RAISE EXCEPTION 'listingUnavailable';
        END IF;
        body = trim(coalesce(p ->> 'text',''));
        IF body !~ '\S' OR char_length(body) NOT BETWEEN 1 AND 2000 THEN RAISE EXCEPTION 'validationError'; END IF;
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
ELSIF op = 'handover' THEN
    IF app.status != 'approved' OR NOT EXISTS (
        SELECT
            1
        FROM
            agreements
        WHERE
            application_id = v_id AND voided_at IS NULL AND ended_at IS NULL) THEN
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
        IF char_length(body) NOT BETWEEN 10 AND 5000 THEN RAISE EXCEPTION 'validationError'; END IF;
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
    PERFORM
        consume_rate ('reports', 10, 60);
        IF p->>'target_type' NOT IN ('cat','rescuer','application','user') OR char_length(trim(p->>'reason')) NOT BETWEEN 3 AND 5000 THEN RAISE EXCEPTION 'validationError'; END IF;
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
    d = p -> 'settings';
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



CREATE OR REPLACE FUNCTION public.publicly_visible (cid uuid)
    RETURNS boolean
    LANGUAGE sql
    STABLE
    SECURITY DEFINER
    SET search_path = public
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
    IF NEW.kind IN ('application', 'application_received', 'status', 'meeting', 'agreement', 'reminder', 'unread_chat') THEN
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



-- Use the existing (application_id,message_no) index. Closed and already-notified
-- threads are filtered without taking receipt locks; only due work reaches enqueue.
CREATE OR REPLACE FUNCTION public.queue_due_chats ()
    RETURNS void
    LANGUAGE plpgsql
    SECURITY DEFINER
    SET search_path = public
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
        a.status IN ('pending', 'reviewing', 'approved')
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



CREATE OR REPLACE FUNCTION public.consume_media_rate (actor_id uuid)
    RETURNS void
    LANGUAGE plpgsql
    SECURITY DEFINER
    SET search_path = public
    AS $$
DECLARE
    previous_sub text = current_setting('request.jwt.claim.sub', TRUE);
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
    -- Roughly eight complete listings a day, with a short burst allowance.
    PERFORM
        consume_rate ('media_hour', 32, 60);
    PERFORM
        consume_rate ('media_day', 64, 1440);
    PERFORM
        set_config('request.jwt.claim.sub', coalesce(previous_sub, ''), TRUE);
END
$$;

-- Approved identity edits remain live, but are explicitly flagged and emailed to admins.
-- Existing audit records retain before/after values; the flag links to the current identity.
CREATE OR REPLACE FUNCTION public.flag_rescuer_identity_change ()
    RETURNS TRIGGER
    LANGUAGE plpgsql
    SECURITY DEFINER
    SET search_path = public
    AS $$
BEGIN
    IF OLD.status = 'approved' AND NEW.status = 'approved' AND (to_jsonb (OLD) - ARRAY['status', 'approved_by', 'approved_at']) IS DISTINCT FROM (to_jsonb (NEW) - ARRAY['status', 'approved_by', 'approved_at']) THEN
        INSERT INTO reports (reporter_id, target_id, target_type, reason)
            VALUES (NEW.id, NEW.id, 'rescuer', 'Identity changed after approval');
    END IF;
    RETURN NEW;
END
$$;

CREATE TRIGGER rescuer_identity_change
    AFTER UPDATE ON public.rescuers
    FOR EACH ROW
    EXECUTE FUNCTION public.flag_rescuer_identity_change ();



-- Each batch is a separate service RPC transaction in the HTTP coordinator.
-- Health/media cursors bound locks to a small page; a bad health row is isolated.
CREATE OR REPLACE FUNCTION public.maintenance_health (after_id uuid DEFAULT NULL, page_size integer DEFAULT 50)
    RETURNS jsonb
    LANGUAGE plpgsql
    SECURITY DEFINER
    SET search_path = public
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

CREATE OR REPLACE FUNCTION public.maintenance_media (after_path text DEFAULT NULL, page_size integer DEFAULT 50)
    RETURNS jsonb
    LANGUAGE plpgsql
    SECURITY DEFINER
    SET search_path = public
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

CREATE OR REPLACE FUNCTION public.maintenance_reminders (page_size integer DEFAULT 50)
    RETURNS jsonb
    LANGUAGE plpgsql
    SECURITY DEFINER
    SET search_path = public
    AS $$
DECLARE
    reminder_row record;
    c record;
    processed integer = 0;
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
        AND NOT EXISTS (
            SELECT
                1
            FROM
                email_outbox e
            WHERE
                e.entity_id = cats.id
                AND e.kind = 'health_reminder'
                AND e.dedupe_key = cats.id::text || ':health:' || md5(h.data::text))
    ORDER BY
        cats.id
    LIMIT least (greatest (page_size, 1), 100)
    LOOP
        processed = processed + 1;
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
        ON CONFLICT (dedupe_key)
            DO NOTHING;
            -- A marker avoids repeatedly selecting an already-notified record in a batch loop.
            INSERT INTO email_outbox (recipient_id, kind, entity_id, payload, dedupe_key, cancelled_at)
                VALUES (c.rescuer_id, 'health_reminder_marker', c.id, '{}', c.id::text || ':health:' || md5(c.data::text), now())
            ON CONFLICT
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
RETURN jsonb_build_object('processed', processed, 'complete', processed < least (greatest (page_size, 1), 100));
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

CREATE OR REPLACE FUNCTION public.start_maintenance ()
    RETURNS void
    LANGUAGE sql
    SECURITY DEFINER
    SET search_path = public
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

CREATE OR REPLACE FUNCTION public.maintenance_next (step_name text)
    RETURNS jsonb
    LANGUAGE plpgsql
    SECURITY DEFINER
    SET search_path = public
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
        result = maintenance_reminders (50);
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

-- Compatibility for manual SQL checks. HTTP production runs each step as a separate RPC.
CREATE OR REPLACE FUNCTION public.run_maintenance ()
    RETURNS jsonb
    LANGUAGE plpgsql
    SECURITY DEFINER
    SET search_path = public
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



REVOKE ALL ON FUNCTION public.maintenance_health (uuid, integer), public.maintenance_media (text, integer), public.maintenance_reminders (integer), public.maintenance_retention (integer), public.start_maintenance (), public.maintenance_next (text), public.consume_media_rate (uuid), public.flag_rescuer_identity_change () FROM PUBLIC, anon, authenticated;

GRANT EXECUTE ON FUNCTION public.maintenance_health (uuid, integer), public.maintenance_media (text, integer), public.maintenance_reminders (integer), public.maintenance_retention (integer), public.start_maintenance (), public.maintenance_next (text), public.consume_media_rate (uuid) TO service_role;

COMMIT;

