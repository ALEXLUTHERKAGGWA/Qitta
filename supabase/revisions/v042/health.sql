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

