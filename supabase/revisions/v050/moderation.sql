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
