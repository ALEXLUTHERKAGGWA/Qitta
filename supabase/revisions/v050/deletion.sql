-- A service caller delivers the code to the authenticated account's confirmed email.
CREATE OR REPLACE FUNCTION public.issue_deletion_challenge(actor uuid, session_key uuid, digest text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
    previous_sub text = current_setting('request.jwt.claim.sub', TRUE);
BEGIN
    IF NOT EXISTS (SELECT 1 FROM profiles WHERE id = actor AND deleted_at IS NULL) THEN
        RAISE EXCEPTION 'securityError';
    END IF;
    PERFORM set_config('request.jwt.claim.sub', actor::text, TRUE);
    PERFORM consume_rate('delete_code_minute', 1, 1);
    PERFORM consume_rate('delete_code_hour', 3, 60);
    PERFORM set_config('request.jwt.claim.sub', coalesce(previous_sub, ''), TRUE);

    INSERT INTO account_deletion_challenges(actor_id, session_id, code_digest, expires_at)
    VALUES (actor, session_key, digest, now() + interval '10 minutes')
    ON CONFLICT (actor_id) DO UPDATE
    SET session_id = excluded.session_id, code_digest = excluded.code_digest,
        expires_at = excluded.expires_at, attempts = 0;
END
$$;

CREATE OR REPLACE FUNCTION public.authorize_account_deletion(actor uuid, session_key uuid, digest text)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
    challenge account_deletion_challenges;
BEGIN
    -- Retries can only finish a deletion already authorized and durably prepared.
    IF EXISTS (SELECT 1 FROM account_deletions d JOIN profiles p ON p.id = d.actor_id
        WHERE d.actor_id = actor AND d.completed_at IS NULL AND p.deleted_at IS NOT NULL) THEN
        RETURN TRUE;
    END IF;
    SELECT * INTO challenge FROM account_deletion_challenges
    WHERE actor_id = actor FOR UPDATE;
    IF NOT FOUND OR challenge.session_id IS DISTINCT FROM session_key
        OR challenge.expires_at <= now() OR challenge.attempts >= 5 THEN
        RETURN FALSE;
    END IF;
    IF challenge.code_digest IS DISTINCT FROM digest THEN
        UPDATE account_deletion_challenges SET attempts = attempts + 1 WHERE actor_id = actor;
        RETURN FALSE;
    END IF;

    PERFORM prepare_account_deletion(actor);
    DELETE FROM account_deletion_challenges WHERE actor_id = actor;
    RETURN TRUE;
END
$$;
