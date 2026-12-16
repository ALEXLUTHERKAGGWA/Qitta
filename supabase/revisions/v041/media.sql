CREATE OR REPLACE FUNCTION public.consume_media_rate (actor_id uuid)
    RETURNS void
    LANGUAGE plpgsql
    SECURITY DEFINER
    SET search_path = public
    AS $$
DECLARE
    previous_sub text = current_setting('request.jwt.claim.sub', TRUE);
BEGIN
    IF NOT EXISTS (
        SELECT
            1
        FROM
            profiles p
            JOIN rescuers r ON r.id = p.id
        WHERE
            p.id = actor_id
            AND p.deleted_at IS NULL
            AND r.status = 'approved') THEN
    RAISE EXCEPTION 'securityError';
END IF;
    PERFORM
        set_config('request.jwt.claim.sub', actor_id::text, TRUE);
    -- Roughly eight complete listings a day, with a short burst allowance.
    PERFORM
        consume_rate ('media_hour', 32, 60);
    PERFORM
        consume_rate ('media_day', 64, 1440);
    PERFORM
        set_config('request.jwt.claim.sub', coalesce(previous_sub, ''), TRUE);
END
$$;

-- Approved identity edits remain live, but are explicitly flagged and emailed to admins.
-- Existing audit records retain before/after values; the flag links to the current identity.
CREATE OR REPLACE FUNCTION public.flag_rescuer_identity_change ()
    RETURNS TRIGGER
    LANGUAGE plpgsql
    SECURITY DEFINER
    SET search_path = public
    AS $$
BEGIN
    IF OLD.status = 'approved' AND NEW.status = 'approved' AND (to_jsonb (OLD) - ARRAY['status', 'approved_by', 'approved_at']) IS DISTINCT FROM (to_jsonb (NEW) - ARRAY['status', 'approved_by', 'approved_at']) THEN
        INSERT INTO reports (reporter_id, target_id, target_type, reason)
            VALUES (NEW.id, NEW.id, 'rescuer', 'Identity changed after approval');
    END IF;
    RETURN NEW;
END
$$;

CREATE TRIGGER rescuer_identity_change
    AFTER UPDATE ON public.rescuers
    FOR EACH ROW
    EXECUTE FUNCTION public.flag_rescuer_identity_change ();

