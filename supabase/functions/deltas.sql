CREATE OR REPLACE FUNCTION public.action_delta (p jsonb, result jsonb)
    RETURNS jsonb
    LANGUAGE plpgsql
    STABLE
    SECURITY DEFINER
    SET search_path = public
    AS $$
DECLARE
    op text = p ->> 'action';
    uid uuid = auth.uid ();
    aid uuid;
    cid uuid;
    patch jsonb = '{}';
    ids uuid[];
BEGIN
    IF op IN ('apply', 'message', 'change_application', 'withdraw', 'schedule', 'share_contact', 'agreement', 'handover', 'cancel_adoption', 'return_cat', 'mark_read') THEN
        aid = coalesce(nullif (result ->> 'id', '')::uuid,nullif(p->>'id','')::uuid);
        SELECT cat_id INTO cid FROM applications WHERE id=aid;
        ids=bond_ids(cid);
        patch = jsonb_build_object('apps', jsonb_build_array(qitta_application (aid) -> 'application'), 'cats', qitta_application (aid) -> 'cats', 'app_statuses', coalesce((
                SELECT
                    jsonb_agg(jsonb_build_object('id', a.id, 'status', a.status, 'note', a.note))
                FROM applications a
                WHERE
                    can_access_app (a.id)
                    AND a.cat_id = ANY (ids)), '[]'));
    END IF;
    IF op IN ('save_listing', 'publish', 'pause_listing', 'coming_soon') THEN
        cid = coalesce(nullif (result ->> 'id', '')::uuid,nullif(p->>'id','')::uuid);
        ids = bond_ids (cid);
        patch = patch || jsonb_build_object('cats', coalesce((
                SELECT
                    jsonb_agg(cat_projection (c.id, TRUE))
                FROM cats c
                WHERE
                    c.id = ANY (ids)), '[]'));
    END IF;
    IF op = 'save_profile' THEN
        patch = patch || jsonb_build_object('profile', (
                SELECT
                    data
                FROM adopter_profiles
                WHERE
                    id = uid));
    END IF;
    IF op = 'save_cat' THEN
        patch = patch || jsonb_build_object('saved', coalesce((
                SELECT
                    jsonb_agg(cat_id)
                FROM saved_cats
                WHERE
                    user_id = uid), '[]'));
    END IF;
    IF op IN ('save_rescuer', 'approve_rescuer') THEN
        patch = patch || jsonb_build_object('rescuers', coalesce((
                SELECT
                    jsonb_agg(to_jsonb (r))
                FROM rescuers r
                WHERE
                    r.id = uid
                    OR is_admin ()), '[]'), 'cats', coalesce((
            SELECT
                jsonb_agg(cat_projection (c.id, TRUE))
            FROM cats c
            WHERE
                c.rescuer_id = coalesce(nullif (p ->> 'id', '')::uuid, uid)), '[]'));
    END IF;
    IF op = 'set_settings' THEN
        patch = patch || jsonb_build_object('settings', (
                SELECT
                    data
                FROM settings));
    END IF;
    IF op = 'set_content' THEN
        patch = patch || jsonb_build_object('content', (
                SELECT
                    jsonb_object_agg(key, jsonb_build_object('en', en, 'ar', ar))
                FROM content));
    END IF;
    IF op IN ('checkin', 'moderate_tail', 'unpublish_tail') THEN
        patch = patch || jsonb_build_object('checkins', coalesce((
                SELECT
                    jsonb_agg(to_jsonb (k))
                FROM checkins k
                WHERE
                    can_access_app (k.application_id)), '[]'));
    END IF;
    IF op IN ('report', 'resolve') THEN
        patch = patch || jsonb_build_object('reports', coalesce((
                SELECT
                    jsonb_agg(to_jsonb (r))
                FROM reports r
                WHERE
                    is_admin ()), '[]'));
    END IF;
    RETURN patch || jsonb_build_object('actor_profile', (
            SELECT
                jsonb_build_object('role', ROLE, 'name', full_name)
            FROM profiles
            WHERE
                id = uid));
END
$$;

CREATE OR REPLACE FUNCTION public.qitta_action_as (actor_id uuid, p jsonb)
    RETURNS jsonb
    LANGUAGE plpgsql
    SECURITY DEFINER
    SET search_path = public
    AS $$
DECLARE
    result jsonb;
    old_sub text = current_setting('request.jwt.claim.sub', TRUE);
    old_claims text = current_setting('request.jwt.claims', TRUE);
BEGIN
    IF actor_id IS NULL OR NOT EXISTS (
        SELECT
            1
        FROM
            profiles
        WHERE
            id = actor_id AND deleted_at IS NULL) THEN
        RAISE EXCEPTION 'securityError';
    END IF;
    PERFORM
        set_config('request.jwt.claim.sub', actor_id::text, TRUE);
    PERFORM
        set_config('request.jwt.claims', jsonb_build_object('sub', actor_id, 'role', 'authenticated')::text, TRUE);
    PERFORM
        set_config('qitta.email_queued', 'false', TRUE);
    result = qitta_action (p);
    result = result || jsonb_build_object('patch', action_delta (p, result), 'email_queued', coalesce(current_setting('qitta.email_queued', TRUE), 'false') = 'true');
    PERFORM
        set_config('request.jwt.claim.sub', coalesce(old_sub, ''), TRUE);
    PERFORM
        set_config('request.jwt.claims', coalesce(old_claims, '{}'), TRUE);
    RETURN result;
END
$$;

