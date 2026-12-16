CREATE OR REPLACE FUNCTION public.agreement_view(g public.agreements)
RETURNS jsonb LANGUAGE sql STABLE SET search_path = public AS $$
    SELECT jsonb_build_object('id', g.id, 'name', g.typed_name, 'at', g.signed_at,
        'version', g.version, 'clauses', g.clauses, 'cats', g.cat_snapshot,
        'spay_by', g.spay_by, 'voided_at', g.voided_at, 'ended_at', g.ended_at,
        'rescuer', g.rescuer_snapshot, 'fee', g.fee_snapshot, 'locale', g.locale,
        'requires_rescuer_confirmation', g.requires_rescuer_confirmation,
        'rescuer_typed_name', g.rescuer_typed_name, 'rescuer_confirmed_at', g.rescuer_confirmed_at)
$$;

CREATE OR REPLACE FUNCTION public.application_summary(a public.applications, viewer uuid)
RETURNS jsonb LANGUAGE sql STABLE SET search_path = public AS $$
    SELECT to_jsonb(a) || jsonb_build_object(
        'unread_count', unread_count(a.id, viewer),
        'last_read_no', coalesce((SELECT last_read_no FROM application_reads
            WHERE application_id = a.id AND user_id = viewer), 0),
        'last_message_no', coalesce((SELECT max(message_no) FROM messages WHERE application_id = a.id), 0),
        'messages', '[]'::jsonb,
        'agreement', (SELECT agreement_view(g) FROM agreements g WHERE g.application_id = a.id))
$$;

CREATE OR REPLACE FUNCTION public.qitta_application(aid uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE
    result jsonb;
    cat_ids uuid[];
    thread jsonb;
BEGIN
    IF NOT can_access_app(aid) THEN RAISE EXCEPTION 'securityError'; END IF;
    SELECT application_summary(a, auth.uid()), bond_ids(a.cat_id) INTO result, cat_ids
    FROM applications a WHERE a.id = aid;
    thread = qitta_messages(aid);
    RETURN jsonb_build_object(
        'application', result || jsonb_build_object('messages', thread -> 'messages',
            'has_older_messages', thread -> 'has_older_messages'),
        'cats', (SELECT jsonb_agg(cat_projection(c.id, c.rescuer_id = auth.uid() OR is_admin()))
            FROM cats c WHERE c.id = ANY(cat_ids)),
        'cat_statuses', (SELECT jsonb_agg(jsonb_build_object('id', c.id, 'status', c.status))
            FROM cats c WHERE c.id = ANY(cat_ids)),
        'checkins', coalesce((SELECT jsonb_agg(to_jsonb(k) ORDER BY k.created_at DESC)
            FROM checkins k WHERE k.application_id = aid), '[]')
    );
END
$$;

CREATE OR REPLACE FUNCTION public.qitta_workspace()
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE
    uid uuid = auth.uid();
BEGIN
    IF NOT EXISTS (SELECT 1 FROM profiles WHERE id = uid AND deleted_at IS NULL) THEN
        RAISE EXCEPTION 'securityError';
    END IF;
    RETURN (
        WITH own_apps AS MATERIALIZED (
            SELECT id, cat_id FROM applications WHERE adopter_id = uid
            UNION
            SELECT a.id, a.cat_id FROM cats c JOIN applications a ON a.cat_id = c.id
            WHERE c.rescuer_id = uid
        ), relevant_cats AS MATERIALIZED (
            SELECT id FROM cats WHERE rescuer_id = uid
            UNION SELECT unnest(bond_ids(cat_id)) FROM own_apps
            UNION SELECT sc.cat_id FROM saved_cats sc
                WHERE sc.user_id = uid AND qitta_public_cat(sc.cat_id) IS NOT NULL
        )
        SELECT jsonb_build_object(
            'cats', coalesce((SELECT jsonb_agg(cat_projection(c.id, c.rescuer_id = uid))
                FROM relevant_cats rc JOIN cats c ON c.id = rc.id), '[]'),
            'rescuers', coalesce((SELECT jsonb_agg(CASE WHEN r.id = uid THEN to_jsonb(r) ELSE rescuer_card(r) END)
                FROM rescuers r WHERE r.id = uid OR r.id IN
                    (SELECT c.rescuer_id FROM relevant_cats rc JOIN cats c ON c.id = rc.id)), '[]'),
            'profile', (SELECT data FROM adopter_profiles WHERE id = uid),
            'apps', coalesce((SELECT jsonb_agg(application_summary(a, uid) ORDER BY a.created_at DESC, a.id DESC)
                FROM own_apps o JOIN applications a ON a.id = o.id), '[]'),
            'saved', coalesce((SELECT jsonb_agg(cat_id) FROM saved_cats WHERE user_id = uid), '[]'),
            'checkins', coalesce((SELECT jsonb_agg(to_jsonb(k) ORDER BY k.created_at DESC)
                FROM own_apps o JOIN checkins k ON k.application_id = o.id), '[]'),
            'reminders', coalesce((SELECT jsonb_agg(to_jsonb(r)) FROM reminders r
                WHERE recipient_id = uid AND done_at IS NULL), '[]')
        )
    );
END
$$;
