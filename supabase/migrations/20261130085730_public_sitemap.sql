-- Preserve the last known meaningful date on older listings until they change.
ALTER TABLE public.cats ADD COLUMN IF NOT EXISTS updated_at timestamptz;
ALTER TABLE public.cats ALTER COLUMN updated_at SET DEFAULT now();

CREATE OR REPLACE FUNCTION public.set_cat_updated_at()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
    IF (NEW.data, NEW.status, NEW.published_at, NEW.rescuer_id)
        IS DISTINCT FROM (OLD.data, OLD.status, OLD.published_at, OLD.rescuer_id) THEN
        NEW.updated_at := statement_timestamp();
    ELSE
        NEW.updated_at := OLD.updated_at;
    END IF;
    RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION public.set_cat_updated_at() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS cat_updated_at ON public.cats;
CREATE TRIGGER cat_updated_at BEFORE UPDATE ON public.cats
    FOR EACH ROW EXECUTE FUNCTION public.set_cat_updated_at();

-- Return only URL identifiers and dates for the same public listings exposed by
-- the catalogue. Keyset pagination avoids offset drift while publishing changes.
CREATE OR REPLACE FUNCTION public.qitta_sitemap(after_id uuid DEFAULT NULL)
RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = ''
AS $$
    SELECT coalesce(jsonb_agg(entry ORDER BY entry.id), '[]'::jsonb)
    FROM (
        SELECT c.id,
            greatest(c.updated_at, c.published_at, c.created_at, h.verified_at) AS last_modified
        FROM public.cats c
        JOIN public.health_records h ON h.cat_id = c.id
        WHERE (after_id IS NULL OR c.id > after_id)
            AND c.status IN ('available', 'reserved', 'coming_soon')
            AND public.publicly_visible(c.id)
        ORDER BY c.id
        LIMIT 2000
    ) entry;
$$;
REVOKE ALL ON FUNCTION public.qitta_sitemap(uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.qitta_sitemap(uuid) TO anon, authenticated;
