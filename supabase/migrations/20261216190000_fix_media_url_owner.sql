-- Fix valid_cat_media_url always returning false on real Supabase:
-- the unqualified parameter name `owner` bound to storage.objects.owner
-- instead of the function argument, so every listing failed the photos
-- health gate at publish. The PGlite test fixture's storage.objects has
-- no owner column, which hid the bug. Rename parameters unambiguously.
DROP FUNCTION IF EXISTS public.valid_cat_media_url(text, uuid, uuid, boolean);
CREATE FUNCTION public.valid_cat_media_url(p_value text, p_owner uuid, p_cid uuid, p_video boolean DEFAULT false)
RETURNS boolean
LANGUAGE sql
STABLE SECURITY DEFINER
SET search_path TO 'public'
AS $$
    SELECT EXISTS (
        SELECT 1
        FROM media_assets m
        JOIN storage.objects o ON o.name = m.path AND o.bucket_id = 'cat-media'
        WHERE NOT EXISTS (
                SELECT 1 FROM storage_cleanup_jobs j
                WHERE j.bucket = 'cat-media' AND j.path = m.path)
            AND m.public_url = p_value
            AND m.owner_id = p_owner
            AND m.cat_id = p_cid
            AND m.path LIKE p_owner::text || '/' || p_cid::text || '/%'
            AND (CASE WHEN p_video THEN m.content_type = 'video/mp4'
                      ELSE m.content_type IN ('image/webp', 'image/jpeg') END))
$$;

REVOKE ALL ON FUNCTION public.valid_cat_media_url(text, uuid, uuid, boolean) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.valid_cat_media_url(text, uuid, uuid, boolean) TO service_role;
