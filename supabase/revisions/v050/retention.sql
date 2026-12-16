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
