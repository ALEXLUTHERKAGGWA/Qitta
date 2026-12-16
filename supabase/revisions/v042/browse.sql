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
                    jsonb_agg(jsonb_build_object('id', r.id, 'name', r.name, 'name_ar', r.name_ar, 'kind', r.kind, 'emirates', r.emirates, 'instagram', r.instagram, 'website', r.website, 'status', r.status, 'whatsapp_public', r.whatsapp_public, 'whatsapp', ''))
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

