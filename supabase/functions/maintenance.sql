CREATE OR REPLACE FUNCTION public.valid_cat_media_url (value text, OWNER uuid, cid uuid, video boolean DEFAULT FALSE)
    RETURNS boolean
    LANGUAGE sql
    STABLE
    SECURITY DEFINER
    SET search_path = public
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

CREATE OR REPLACE FUNCTION public.media_referenced (asset_url text)
    RETURNS boolean
    LANGUAGE sql
    STABLE
    SECURITY DEFINER
    SET search_path = public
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

CREATE OR REPLACE FUNCTION public.run_maintenance ()
    RETURNS jsonb
    LANGUAGE plpgsql
    SECURITY DEFINER
    SET search_path = public
    AS $$
DECLARE
    ROW record;
    today date = (now() at time zone 'Asia/Dubai')::date;
    paused int = 0;
    purged int = 0;
BEGIN
    PERFORM
        1
    FROM
        media_assets
    ORDER BY
        path
    FOR UPDATE;
    INSERT INTO storage_cleanup_jobs (bucket, path)
    SELECT
        'cat-media',
        path
    FROM
        media_assets
    WHERE
        created_at < now() - interval '24 hours'
        AND NOT media_referenced (public_url)
    ON CONFLICT
        DO NOTHING;
    PERFORM
        1
    FROM
        cats
    WHERE
        status IN ('available', 'reserved', 'coming_soon')
    ORDER BY
        id
    FOR UPDATE;
    FOR ROW IN
    SELECT
        id
    FROM
        cats
    WHERE
        status IN ('available', 'reserved', 'coming_soon')
    ORDER BY
        id LOOP
            PERFORM
                refresh_cat_health (row.id);
        END LOOP;
    FOR ROW IN
    SELECT
        c.id,
        c.rescuer_id
    FROM
        cats c
    WHERE
        c.status IN ('available', 'reserved')
        AND NOT cached_ready (c.id)
        LOOP
            PERFORM
                pause_pair (row.id);
            INSERT INTO email_outbox (recipient_id, kind, entity_id)
                VALUES (row.rescuer_id, 'health_update', row.id);
            paused = paused + 1;
        END LOOP;
    INSERT INTO email_outbox (recipient_id, kind, entity_id, payload, dedupe_key)
    SELECT
        c.rescuer_id,
        'health_reminder',
        c.id,
        jsonb_build_object('due_at', v.due, 'failing_items', jsonb_build_array(v.kind)),
        c.id::text || ':' || v.kind || ':' || v.due::text
    FROM
        cats c
        JOIN health_records h ON h.cat_id = c.id
        CROSS JOIN LATERAL (
            VALUES ('vaccines', (h.data ->> 'booster_due')::date),
                ('check', (h.data ->> 'checked_at')::date + (
                        SELECT
                            (data ->> 'recheck_days')::int
                        FROM
                            settings))) v (kind, due)
    WHERE
        c.status IN ('available', 'reserved')
        AND v.due BETWEEN today AND today + 14
    ON CONFLICT (dedupe_key)
        DO NOTHING;
    FOR ROW IN
    SELECT
        *
    FROM
        reminders
    WHERE
        due_at <= now()
        AND done_at IS NULL
    FOR UPDATE
        SKIP LOCKED LOOP
            INSERT INTO email_outbox (recipient_id, kind, entity_id, payload)
                VALUES (row.recipient_id, 'reminder', row.application_id, jsonb_build_object('kind', row.kind, 'cat_id', row.cat_id));
            UPDATE
                reminders
            SET
                done_at = now()
            WHERE
                id = row.id;
            IF row.kind = 'annual_care' THEN
                INSERT INTO reminders (recipient_id, application_id, cat_id, kind, due_at)
                    VALUES (row.recipient_id, row.application_id, row.cat_id, 'annual_care', row.due_at + interval '1 year')
                ON CONFLICT
                    DO NOTHING;
            END IF;
        END LOOP;
    PERFORM
        queue_due_chats ();
    DELETE FROM email_outbox
    WHERE created_at < now() - interval '6 months'
        OR entity_id IN (
            SELECT
                id
            FROM
                applications
            WHERE
                status IN ('declined', 'withdrawn', 'cancelled')
                AND coalesce(closed_at, declined_at, updated_at) < now() - interval '6 months'
                AND NOT EXISTS (
                    SELECT
                        1
                    FROM
                        agreements
                    WHERE
                        application_id = applications.id));
    DELETE FROM applications
    WHERE status IN ('declined', 'withdrawn', 'cancelled')
        AND coalesce(closed_at, declined_at, updated_at) < now() - interval '6 months'
        AND NOT EXISTS (
            SELECT
                1
            FROM
                agreements
            WHERE
                application_id = applications.id);
    get diagnostics purged = row_count;
    DELETE FROM rate_buckets
    WHERE bucket < now() - interval '2 days';
    RETURN jsonb_build_object('paused', paused, 'declined_purged', purged);
END
$$;

