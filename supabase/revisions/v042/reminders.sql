CREATE OR REPLACE FUNCTION public.maintenance_reminders_page (after_id uuid DEFAULT NULL, page_size integer DEFAULT 50)
    RETURNS jsonb
    LANGUAGE plpgsql
    SECURITY DEFINER
    SET search_path = public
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

CREATE OR REPLACE FUNCTION public.maintenance_reminders (page_size integer DEFAULT 50)
    RETURNS jsonb
    LANGUAGE sql
    SECURITY DEFINER
    SET search_path = public
    AS $$
    SELECT
        maintenance_reminders_page (NULL, page_size)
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

