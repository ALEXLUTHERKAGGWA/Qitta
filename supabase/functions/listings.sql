CREATE OR REPLACE FUNCTION public.pause_pair (cid uuid)
    RETURNS void
    LANGUAGE plpgsql
    SECURITY DEFINER
    SET search_path = public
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
    foreach body IN ARRAY ARRAY[h ->> 'passport_path', h ->> 'certificate_path'] LOOP
        IF coalesce(body, '')!='' AND body NOT LIKE uid::text || '/' || cid::text || '/%' THEN
            RAISE EXCEPTION 'documents';
        END IF;
    END LOOP;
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
    IF EXISTS (
        SELECT
            1
        FROM
            cats a
        WHERE
            a.id = cid
            AND nullif (a.data ->> 'bonded_id', '') IS NOT NULL
            AND NOT EXISTS (
                SELECT
                    1
                FROM
                    cats b
                WHERE
                    b.id = (a.data ->> 'bonded_id')::uuid
                    AND b.rescuer_id = a.rescuer_id
                    AND b.data ->> 'bonded_id' = a.id::text)) THEN
        RAISE EXCEPTION 'pairUnavailable';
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

