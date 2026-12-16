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

