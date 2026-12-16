CREATE OR REPLACE FUNCTION public.bond_ids (cid uuid)
    RETURNS uuid[]
    LANGUAGE sql
    STABLE
    SECURITY DEFINER
    SET search_path = public
    AS $$
    SELECT
        array_remove(ARRAY[c.id, nullif (c.data ->> 'bonded_id', '')::uuid], NULL)
    FROM
        cats c
    WHERE
        c.id = cid
$$;

CREATE OR REPLACE FUNCTION public.refresh_cat_health (cid uuid)
    RETURNS void
    LANGUAGE plpgsql
    SECURITY DEFINER
    SET search_path = public
    AS $$
DECLARE
    h jsonb;
    s jsonb;
BEGIN
    SELECT
        data
    INTO
        h
    FROM
        health_records
    WHERE
        cat_id = cid;
    IF h IS NULL THEN
        RETURN;
    END IF;
    SELECT
        data
    INTO
        s
    FROM
        settings;
    INSERT INTO cat_health_cache
    VALUES
        (cid, health_errors (cid, FALSE), health_errors (cid, TRUE), least (nullif (h ->> 'booster_due', '')::date,nullif(h->>'checked_at','')::date + (s ->> 'recheck_days')::integer, CASE WHEN NOT coalesce((h ->> 'neutered')::boolean, FALSE) THEN
                    nullif (h ->> 'spay_by', '')::date
                ELSE
                    'infinity'::date
                END),
            (now() at time zone 'Asia/Dubai')::date)
    ON CONFLICT (cat_id)
        DO UPDATE SET
            errors = excluded.errors,
            publish_errors = excluded.publish_errors,
            valid_until = excluded.valid_until,
            checked_on = excluded.checked_on;
END
$$;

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

CREATE TRIGGER health_cache_cat
    AFTER INSERT OR UPDATE OF data ON public.cats FOR EACH ROW
    EXECUTE FUNCTION public.refresh_health_trigger ();

CREATE TRIGGER health_cache_record
    AFTER INSERT OR UPDATE ON public.health_records FOR EACH ROW
    EXECUTE FUNCTION public.refresh_health_trigger ();

CREATE TRIGGER health_cache_media
    AFTER INSERT OR DELETE OR UPDATE ON public.media_assets FOR EACH ROW
    EXECUTE FUNCTION public.refresh_health_trigger ();

CREATE TRIGGER health_cache_settings
    AFTER UPDATE ON public.settings FOR EACH ROW
    EXECUTE FUNCTION public.refresh_health_trigger ();

CREATE OR REPLACE FUNCTION public.cached_ready (cid uuid)
    RETURNS boolean
    LANGUAGE sql
    STABLE
    SECURITY DEFINER
    SET search_path = public
    AS $$
    SELECT
        coalesce((
            SELECT
                cardinality(k.errors) = 0
            AND k.valid_until >= (now() at time zone 'Asia/Dubai')::date
        AND h.verified_at IS NOT NULL FROM cat_health_cache k
        JOIN health_records h ON h.cat_id = k.cat_id
        WHERE
            k.cat_id = cid), FALSE)
$$;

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
                AND (c.status IN ('adopted', 'coming_soon')
                    OR cached_ready (b.id))))
        FROM cats c
    WHERE
        c.id = cid), FALSE)
$$;

CREATE OR REPLACE FUNCTION public.cat_projection (cid uuid, private_health boolean DEFAULT FALSE)
    RETURNS jsonb
    LANGUAGE sql
    STABLE
    SECURITY DEFINER
    SET search_path = public
    AS $$
    SELECT
        c.data || jsonb_build_object('id', c.id, 'rescuer_id', c.rescuer_id, 'status', c.status, 'created_at', c.created_at, 'published_at', c.published_at, 'health', (
                CASE WHEN private_health THEN
                    h.data
                ELSE
                    h.data - 'microchip' - 'passport_path' - 'certificate_path'
                END) || jsonb_build_object('verified_at', h.verified_at)) || CASE WHEN private_health THEN
            jsonb_build_object('pending_update', (
                    SELECT
                        jsonb_build_object('revision', u.revision, 'data', u.data, 'health', u.health, 'submitted_at', u.submitted_at)
                    FROM listing_updates u
                    WHERE
                        u.cat_id = c.id))
        ELSE
            '{}'::jsonb
        END
    FROM
        cats c
        JOIN health_records h ON h.cat_id = c.id
    WHERE
        c.id = cid
$$;

CREATE OR REPLACE FUNCTION public.qitta_public_cat (cid uuid)
    RETURNS jsonb
    LANGUAGE sql
    STABLE
    SECURITY DEFINER
    SET search_path = public
    AS $$
    SELECT
        cat_projection (cid, FALSE)
    WHERE
        publicly_visible (cid)
$$;

CREATE OR REPLACE FUNCTION public.browse_cats ()
    RETURNS jsonb
    LANGUAGE sql
    STABLE
    SECURITY DEFINER
    SET search_path = public
    AS $$
    SELECT
        jsonb_build_object('cats', coalesce((
                SELECT
                    jsonb_agg(cat_projection (c.id, FALSE)
                ORDER BY c.published_at DESC)
                FROM cats c
                WHERE
                    c.status IN ('available', 'reserved', 'coming_soon')
                    AND publicly_visible (c.id)), '[]'), 'rescuers', coalesce((
                SELECT
                    jsonb_agg(jsonb_build_object('id', r.id, 'name', r.name, 'name_ar', r.name_ar, 'kind', r.kind, 'emirates', r.emirates, 'instagram', r.instagram, 'website', r.website, 'status', r.status, 'whatsapp_public', r.whatsapp_public, 'whatsapp', CASE WHEN r.whatsapp_public THEN
                                r.whatsapp
                            ELSE
                                ''
                            END))
                FROM rescuers r
                WHERE
                    r.status = 'approved'
                    AND EXISTS (
                        SELECT
                            1
                        FROM profiles
                        WHERE
                            id = r.id
                            AND deleted_at IS NULL)), '[]'), 'settings', (
                    SELECT
                        data
                    FROM settings), 'content', coalesce((
                    SELECT
                        jsonb_object_agg(key, jsonb_build_object('en', en, 'ar', ar))
                FROM content), '{}'))
$$;

CREATE OR REPLACE FUNCTION public.qitta_tails (page_size integer DEFAULT 6, before_at timestamptz DEFAULT NULL, before_id uuid DEFAULT NULL, cat_filter uuid DEFAULT NULL)
    RETURNS jsonb
    LANGUAGE sql
    STABLE
    SECURITY DEFINER
    SET search_path = public
    AS $$
    WITH page AS (
        SELECT
            k.id,
            k.body,
            k.photo,
            k.created_at,
            a.cat_id,
            c.data ->> 'name' cat_name,
            c.data ->> 'name_ar' cat_name_ar
        FROM
            checkins k
            JOIN applications a ON a.id = k.application_id
            JOIN cats c ON c.id = a.cat_id
        WHERE
            k.public
            AND k.publication_requested
            AND k.moderation_status = 'approved'
            AND a.status = 'completed'
            AND (cat_filter IS NULL
                OR a.cat_id = cat_filter)
            AND (before_at IS NULL
                OR (k.created_at,
                    k.id) < (before_at,
                    coalesce(before_id, 'ffffffff-ffff-ffff-ffff-ffffffffffff'::uuid)))
        ORDER BY
            k.created_at DESC,
            k.id DESC
        LIMIT least (greatest (page_size, 1), 20) + 1
),
visible AS (
    SELECT
        *
    FROM
        page
    ORDER BY
        created_at DESC,
        id DESC
    LIMIT least (greatest (page_size, 1), 20))
SELECT
    jsonb_build_object('happy_tails', coalesce((
            SELECT
                jsonb_agg(to_jsonb (v)
            ORDER BY created_at DESC, id DESC)
            FROM visible v), '[]'), 'has_more', (
        SELECT
            count(*) > least (greatest (page_size, 1), 20)
        FROM page))
$$;

