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

