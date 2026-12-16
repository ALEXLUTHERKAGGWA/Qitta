CREATE OR REPLACE FUNCTION public.consume_media_rate (actor_id uuid)
    RETURNS void
    LANGUAGE plpgsql
    SECURITY DEFINER
    SET search_path = public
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

