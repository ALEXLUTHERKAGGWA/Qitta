CREATE OR REPLACE FUNCTION public.qitta_application (aid uuid)
    RETURNS jsonb
    LANGUAGE plpgsql
    STABLE
    SECURITY DEFINER
    SET search_path = public
    AS $$
DECLARE
    result jsonb;
BEGIN
    IF NOT can_access_app (aid) THEN
        RAISE EXCEPTION 'securityError';
    END IF;
    SELECT
        to_jsonb (a) || jsonb_build_object('last_message_no', coalesce((
                SELECT
                    max(message_no)
                FROM messages
                WHERE
                    application_id = aid), 0), 'unread_count', unread_count (aid, auth.uid ()), 'last_read_no', coalesce((
            SELECT
                last_read_no
            FROM application_reads
            WHERE
                application_id = aid
                AND user_id = auth.uid ()), 0), 'messages', (qitta_messages (aid) -> 'messages'), 'has_older_messages', (qitta_messages (aid) -> 'has_older_messages'), 'agreement', (
    SELECT
        jsonb_build_object('id', g.id, 'name', g.typed_name, 'at', g.signed_at, 'version', g.version, 'clauses', g.clauses, 'cats', g.cat_snapshot, 'spay_by', g.spay_by, 'voided_at', g.voided_at, 'ended_at', g.ended_at, 'rescuer', g.rescuer_snapshot, 'fee', g.fee_snapshot)
    FROM agreements g
    WHERE
        g.application_id = a.id))
    INTO
        result
    FROM
        applications a
    WHERE
        a.id = aid;
    RETURN jsonb_build_object('application', result, 'cats', (
            SELECT
                jsonb_agg(cat_projection (c.id, c.rescuer_id = auth.uid ()
                OR is_admin ()))
    FROM cats c
    WHERE
        c.id = (result ->> 'cat_id')::uuid
        OR c.id = nullif ((
            SELECT
                data ->> 'bonded_id'
            FROM cats
            WHERE
                id = (result ->> 'cat_id')::uuid), '')::uuid),'cat_statuses',(select jsonb_agg(jsonb_build_object('id',c.id,'status',c.status)) from cats c join applications a on a.id=aid where c.id=a.cat_id or c.id=nullif((select data->>'bonded_id' from cats where id=a.cat_id),'')::uuid));
END
$$;

CREATE OR REPLACE FUNCTION public.qitta_workspace ()
    RETURNS jsonb
    LANGUAGE plpgsql
    STABLE
    SECURITY DEFINER
    SET search_path = public
    AS $$
DECLARE
    uid uuid = auth.uid ();
    result jsonb;
BEGIN
    IF uid IS NULL OR NOT EXISTS (
        SELECT
            1
        FROM
            profiles
        WHERE
            id = uid AND deleted_at IS NULL) THEN
        RAISE EXCEPTION 'securityError';
    END IF;
    result = browse_cats ();
    RETURN result || jsonb_build_object('cats', coalesce((
            SELECT
                jsonb_agg(item)
            FROM (
                SELECT
                    cat_projection (c.id, c.rescuer_id = uid
                        OR is_admin ()) item FROM cats c
            WHERE
                c.rescuer_id = uid
                OR is_admin ()
            OR EXISTS (
                SELECT
                    1
                FROM applications a
            WHERE
                a.adopter_id = uid
                AND (c.id = a.cat_id
                    OR c.id = nullif ((
                        SELECT
                            data ->> 'bonded_id'
                        FROM cats
                    WHERE
                        id = a.cat_id), '')::uuid))
    OR EXISTS (
        SELECT
            1
        FROM saved_cats sc
    WHERE
        sc.user_id = uid
        AND sc.cat_id = c.id
        AND qitta_public_cat (c.id) IS NOT NULL)
UNION ALL
SELECT
    item FROM jsonb_array_elements(result -> 'cats') item
WHERE
    NOT EXISTS (
        SELECT
            1
        FROM cats c
    WHERE
        c.id = (item ->> 'id')::uuid
        AND (c.rescuer_id = uid
            OR is_admin ()
        OR EXISTS (
            SELECT
                1
            FROM applications a
        WHERE
            a.adopter_id = uid
            AND (c.id = a.cat_id
                OR c.id = nullif ((
                    SELECT
                        data ->> 'bonded_id'
                    FROM cats
                WHERE
                    id = a.cat_id), '')::uuid))
    OR EXISTS (
        SELECT
            1
        FROM saved_cats sc
    WHERE
        sc.user_id = uid
        AND sc.cat_id = c.id)))) q), '[]'), 'rescuers', coalesce((
    SELECT
        jsonb_agg(item)
    FROM (
        SELECT
            to_jsonb (r) item FROM rescuers r
    WHERE
        r.id = uid
        OR is_admin ()
UNION ALL
SELECT
    item FROM jsonb_array_elements(result -> 'rescuers') item
WHERE (item ->> 'id')::uuid != uid
AND NOT is_admin ()) q), '[]'), 'profile', (
    SELECT
        data
    FROM adopter_profiles
WHERE
    id = uid), 'apps', coalesce((
    SELECT
        jsonb_agg(to_jsonb (a) || jsonb_build_object('unread_count', unread_count (a.id, uid), 'last_read_no', coalesce((
                SELECT
                    last_read_no
                FROM application_reads
            WHERE
                application_id = a.id
                AND user_id = uid), 0), 'last_message_no', coalesce((
        SELECT
            max(message_no)
        FROM messages
    WHERE
        application_id = a.id), 0), 'messages', '[]'::jsonb, 'agreement', (
    SELECT
        jsonb_build_object('id', g.id, 'voided_at', g.voided_at, 'ended_at', g.ended_at, 'name', g.typed_name, 'at', g.signed_at, 'version', g.version, 'clauses', g.clauses, 'cats', g.cat_snapshot, 'spay_by', g.spay_by, 'rescuer', g.rescuer_snapshot, 'fee', g.fee_snapshot)
    FROM agreements g
WHERE
    g.application_id = a.id)))
FROM applications a
WHERE
    can_access_app (a.id)), '[]'), 'saved', coalesce((
    SELECT
        jsonb_agg(cat_id)
    FROM saved_cats
WHERE
    user_id = uid), '[]'), 'reports', coalesce((
    SELECT
        jsonb_agg(to_jsonb (r))
    FROM reports r
WHERE
    is_admin ()), '[]'), 'audit', coalesce((
    SELECT
        jsonb_agg(jsonb_build_object('at', q.created_at, 'action', q.action, 'actor', q.actor))
    FROM (
        SELECT
            *
        FROM audit_log
    WHERE
        is_admin ()
ORDER BY id DESC LIMIT 100) q), '[]'), 'checkins', coalesce((
    SELECT
        jsonb_agg(to_jsonb (k))
    FROM checkins k
WHERE
    can_access_app (k.application_id)), '[]'), 'reminders', coalesce((
    SELECT
        jsonb_agg(to_jsonb (r))
    FROM reminders r
WHERE
    r.recipient_id = uid
        AND r.done_at IS NULL), '[]'));
END
$$;

