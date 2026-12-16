CREATE OR REPLACE FUNCTION public.qitta_admin_queue(queue text, before_at timestamptz DEFAULT NULL, before_id uuid DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE
    ids uuid[];
    app_ids uuid[];
    cat_ids uuid[];
    rescuer_ids uuid[];
    result jsonb = '{}';
    cursor_row jsonb;
    page_size constant integer = 20;
BEGIN
    IF NOT is_admin() THEN RAISE EXCEPTION 'securityError'; END IF;
    IF queue = 'stats' THEN
        RETURN jsonb_build_object('stats', jsonb_build_object(
            'listed', (SELECT count(*) FROM cats WHERE status IN ('available','reserved','coming_soon')),
            'adopted', (SELECT count(*) FROM cats WHERE status = 'adopted'),
            'avg', (SELECT round(avg(extract(epoch FROM (a.completed_at - coalesce(c.published_at,c.created_at))) / 86400))
                FROM applications a JOIN cats c ON c.id = a.cat_id WHERE a.status = 'completed'),
            'emirates', coalesce((SELECT jsonb_object_agg(emirate, total) FROM
                (SELECT data ->> 'emirate' emirate, count(*) total FROM cats
                 WHERE data ->> 'emirate' IS NOT NULL GROUP BY 1) counts), '{}')
        ));
    ELSIF queue = 'audit' THEN
        RETURN jsonb_build_object('audit', coalesce((SELECT jsonb_agg(jsonb_build_object(
            'at', created_at, 'action', action, 'actor', actor) ORDER BY id DESC)
            FROM (SELECT id,created_at,action,actor FROM audit_log ORDER BY id DESC LIMIT 80) entries), '[]'));
    ELSIF queue NOT IN ('rescuerQueue', 'listingQueue', 'flags', 'tails', 'applications') THEN
        RAISE EXCEPTION 'validationError';
    END IF;
    WITH candidates AS (
        SELECT id, created_at at FROM rescuers WHERE queue = 'rescuerQueue' AND status = 'pending'
        UNION ALL
        SELECT c.id, coalesce(u.submitted_at,c.created_at) at
        FROM cats c LEFT JOIN listing_updates u ON u.cat_id = c.id
        WHERE queue = 'listingQueue' AND (c.status IN ('in_review','paused','coming_soon') OR u.cat_id IS NOT NULL)
        UNION ALL
        SELECT id, created_at FROM reports WHERE queue = 'flags' AND NOT resolved
        UNION ALL
        SELECT id, created_at FROM checkins WHERE queue = 'tails' AND publication_requested
          AND moderation_status IN ('pending','approved')
        UNION ALL
        SELECT id, created_at FROM applications WHERE queue = 'applications'
    ), page AS MATERIALIZED (
        SELECT id, at FROM candidates
        WHERE before_at IS NULL OR (at,id) < (before_at,before_id)
        ORDER BY at DESC, id DESC LIMIT page_size + 1
    )
    SELECT (SELECT array_agg(id ORDER BY at DESC,id DESC) FROM page),
           (SELECT jsonb_build_object('before_at',at,'before_id',id) FROM page
            ORDER BY at DESC,id DESC OFFSET page_size - 1 LIMIT 1)
    INTO ids, cursor_row;
    IF coalesce(cardinality(ids),0) <= page_size THEN cursor_row = NULL; END IF;
    ids = ids[1:page_size];

    IF queue = 'rescuerQueue' THEN
        rescuer_ids = ids;
    ELSIF queue = 'listingQueue' THEN
        SELECT array_agg(DISTINCT cid) INTO cat_ids FROM
            (SELECT unnest(bond_ids(id)) cid FROM unnest(ids) id) cats_in_pair;
    ELSIF queue = 'flags' THEN
        SELECT jsonb_agg(to_jsonb(r) ORDER BY r.created_at DESC,r.id DESC),
            array_agg(r.target_id) FILTER (WHERE r.target_type = 'application'),
            array_agg(r.target_id) FILTER (WHERE r.target_type = 'cat'),
            array_agg(r.target_id) FILTER (WHERE r.target_type IN ('rescuer','user'))
        INTO result, app_ids, cat_ids, rescuer_ids FROM reports r WHERE r.id = ANY(ids);
        result = jsonb_build_object('reports', coalesce(result,'[]'));
    ELSIF queue = 'tails' THEN
        SELECT jsonb_agg(to_jsonb(k) ORDER BY k.created_at DESC,k.id DESC), array_agg(k.application_id)
        INTO result, app_ids FROM checkins k WHERE k.id = ANY(ids);
        result = jsonb_build_object('checkins',coalesce(result,'[]'));
    ELSE
        app_ids = ids;
    END IF;
    IF app_ids IS NOT NULL THEN
        result = result || jsonb_build_object('apps', coalesce((SELECT jsonb_agg(application_summary(a,auth.uid())
            ORDER BY a.created_at DESC,a.id DESC) FROM applications a WHERE a.id = ANY(app_ids)), '[]'));
        cat_ids = coalesce(cat_ids,'{}') || ARRAY(SELECT a.cat_id FROM applications a WHERE a.id = ANY(app_ids));
    END IF;
    IF cat_ids IS NOT NULL THEN
        result = result || jsonb_build_object('cats',coalesce((SELECT jsonb_agg(cat_projection(c.id,TRUE))
            FROM cats c WHERE c.id = ANY(cat_ids)), '[]'));
        rescuer_ids = coalesce(rescuer_ids,'{}') || ARRAY(SELECT c.rescuer_id FROM cats c WHERE c.id = ANY(cat_ids));
    END IF;
    IF rescuer_ids IS NOT NULL THEN
        result = result || jsonb_build_object('rescuers',coalesce((SELECT jsonb_agg(to_jsonb(r)
            ORDER BY r.created_at DESC,r.id DESC) FROM rescuers r WHERE r.id = ANY(rescuer_ids)), '[]'));
    END IF;
    RETURN result || jsonb_build_object('next', cursor_row);
END
$$;
