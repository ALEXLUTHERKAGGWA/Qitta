BEGIN;
-- Upload quotas do not affect any of the cached health checks.
CREATE OR REPLACE FUNCTION public.refresh_health_trigger ()
    RETURNS TRIGGER
    LANGUAGE plpgsql
    SECURITY DEFINER
    SET search_path = public
    AS $$
DECLARE
    cid uuid;
BEGIN
    IF TG_TABLE_NAME = 'settings' THEN
        IF (OLD.data - ARRAY['media_hour_limit', 'media_day_limit']) IS NOT DISTINCT FROM (NEW.data - ARRAY['media_hour_limit', 'media_day_limit']) THEN
            RETURN NEW;
        END IF;
        FOR cid IN
        SELECT
            id
        FROM
            cats
        ORDER BY
            id LOOP
                PERFORM
                    refresh_cat_health (cid);
            END LOOP;
    ELSIF TG_TABLE_NAME = 'cats' THEN
        PERFORM
            refresh_cat_health (NEW.id);
    ELSE
        PERFORM
            refresh_cat_health (coalesce(NEW.cat_id, OLD.cat_id));
    END IF;
    RETURN coalesce(new, old);
END
$$;
UPDATE
    public.settings
SET
    data = '{"media_hour_limit":32,"media_day_limit":64}'::jsonb || data;
CREATE OR REPLACE FUNCTION public.media_quotas_valid (value jsonb)
    RETURNS boolean
    LANGUAGE sql
    IMMUTABLE
    AS $$
    SELECT
        CASE WHEN jsonb_typeof(value -> 'media_hour_limit') = 'number'
            AND jsonb_typeof(value -> 'media_day_limit') = 'number' THEN
            (value ->> 'media_hour_limit')::numeric BETWEEN 9 AND 500
            AND (value ->> 'media_day_limit')::numeric BETWEEN 9 AND 5000
            AND (value ->> 'media_hour_limit')::numeric = trunc((value ->> 'media_hour_limit')::numeric)
            AND (value ->> 'media_day_limit')::numeric = trunc((value ->> 'media_day_limit')::numeric)
            AND (value ->> 'media_hour_limit')::numeric <= (value ->> 'media_day_limit')::numeric
        ELSE
            FALSE
        END
$$;
ALTER TABLE public.settings
    ADD CONSTRAINT valid_media_quotas CHECK (public.media_quotas_valid (data));
