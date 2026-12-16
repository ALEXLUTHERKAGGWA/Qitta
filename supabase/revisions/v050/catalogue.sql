CREATE OR REPLACE FUNCTION public.rescuer_card(r public.rescuers)
RETURNS jsonb LANGUAGE sql IMMUTABLE SET search_path = public AS $$
    SELECT to_jsonb(r) - ARRAY['whatsapp', 'clinic', 'approved_by', 'approved_at']
$$;

CREATE OR REPLACE FUNCTION public.qitta_catalogue(filters jsonb DEFAULT '{}')
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
    WITH config AS (
        SELECT data, (now() AT TIME ZONE 'Asia/Dubai')::date today,
            least(greatest(coalesce((filters ->> 'offset')::integer, 0), 0), 1000000) start_at,
            12 page_size
        FROM settings
    ), candidates AS MATERIALIZED (
        SELECT c.id, c.rescuer_id, coalesce(c.published_at, c.created_at) listed_at,
            coalesce(c.published_at, c.created_at) <= config.today
                - (config.data ->> 'waiting_days')::integer AS waiting
        FROM cats c CROSS JOIN config
        WHERE c.status IN ('available', 'reserved', 'coming_soon')
          AND (filters ->> 'emirate' IS NULL OR c.data ->> 'emirate' = filters ->> 'emirate')
          AND (filters ->> 'sex' IS NULL OR c.data ->> 'sex' = filters ->> 'sex')
          AND CASE filters ->> 'age'
            WHEN 'kitten' THEN (c.data ->> 'dob')::date > config.today - interval '1 year'
            WHEN 'adult' THEN (c.data ->> 'dob')::date <= config.today - interval '1 year'
                AND (c.data ->> 'dob')::date > config.today - interval '7 years'
            WHEN 'senior' THEN (c.data ->> 'dob')::date <= config.today - interval '7 years'
            ELSE TRUE END
          AND (filters ->> 'tab' IS DISTINCT FROM 'bonded' OR nullif(c.data ->> 'bonded_id', '') IS NOT NULL)
          AND (filters ->> 'tab' IS DISTINCT FROM 'waiting' OR coalesce(c.published_at,c.created_at)
                <= config.today - (config.data ->> 'waiting_days')::integer)
          AND (filters ->> 'maxFee' IS NULL OR coalesce((c.data ->> 'fee')::numeric, 0) <= (filters ->> 'maxFee')::numeric)
          AND (filters ->> 'special' IS DISTINCT FROM 'true' OR (c.data -> 'tags') ? 'special')
          AND (filters -> 'tags' IS NULL OR (c.data -> 'tags') @> (filters -> 'tags'))
          AND (filters ->> 'query' IS NULL OR strpos(lower(concat_ws(' ', c.data ->> 'name', c.data ->> 'name_ar')),
                lower(filters ->> 'query')) > 0)
          AND (filters ->> 'travel' IS DISTINCT FROM 'true' OR EXISTS (
              SELECT 1 FROM health_records h WHERE h.cat_id = c.id
                AND nullif(h.data ->> 'chip_date', '') <= nullif(h.data ->> 'rabies_date', '')
          ))
          AND publicly_visible(c.id)
        ORDER BY
          CASE WHEN filters ->> 'sort' = 'longest' THEN coalesce(c.published_at,c.created_at) END ASC,
          waiting DESC, listed_at DESC, c.id DESC
        LIMIT (SELECT page_size + 1 FROM config) OFFSET (SELECT start_at FROM config)
    ), page AS (
        SELECT * FROM candidates LIMIT (SELECT page_size FROM config)
    )
    SELECT jsonb_build_object(
        'cats', coalesce((SELECT jsonb_agg(cat_projection(id, FALSE) ORDER BY
            CASE WHEN filters ->> 'sort' = 'longest' THEN listed_at END ASC,
            waiting DESC, listed_at DESC, id DESC) FROM page), '[]'),
        'rescuers', coalesce((SELECT jsonb_agg(rescuer_card(r)) FROM rescuers r
            WHERE r.id IN (SELECT rescuer_id FROM page)), '[]'),
        'next_offset', CASE WHEN (SELECT count(*) FROM candidates) > config.page_size
            THEN config.start_at + config.page_size END,
        'settings', config.data,
        'content', coalesce((SELECT jsonb_object_agg(key, jsonb_build_object('en', en, 'ar', ar)) FROM content), '{}')
    ) FROM config
$$;

CREATE OR REPLACE FUNCTION public.browse_cats()
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
    SELECT qitta_catalogue()
$$;

CREATE OR REPLACE FUNCTION public.qitta_public_listing(cid uuid)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
    SELECT jsonb_build_object('cat', cat,
        'rescuers', coalesce((SELECT jsonb_agg(rescuer_card(r)) FROM rescuers r
            WHERE r.id = (cat ->> 'rescuer_id')::uuid AND r.status = 'approved'), '[]'))
    FROM (SELECT qitta_public_cat(cid) cat) result
$$;
