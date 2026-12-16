CREATE OR REPLACE FUNCTION public.prepare_account_deletion (actor_id uuid)
    RETURNS jsonb
    LANGUAGE plpgsql
    SECURITY DEFINER
    SET search_path = public
    AS $$
DECLARE
    ROW record;
    paths jsonb;
BEGIN
    PERFORM
        pg_advisory_xact_lock(hashtextextended('qitta-admin-membership', 0));
    IF EXISTS (
        SELECT
            1
        FROM
            profiles
        WHERE
            id = actor_id
            AND ROLE = 'admin'
            AND deleted_at IS NULL)
        AND NOT EXISTS (
            SELECT
                1
            FROM
                profiles
            WHERE
                id != actor_id
                AND ROLE = 'admin'
                AND deleted_at IS NULL) THEN
        RAISE EXCEPTION 'lastAdmin';
END IF;
    IF NOT EXISTS (
        SELECT
            1
        FROM
            profiles
        WHERE
            id = actor_id) THEN
    RAISE EXCEPTION 'securityError';
END IF;
    IF EXISTS (
        SELECT
            1
        FROM
            profiles
        WHERE
            id = actor_id
            AND deleted_at IS NOT NULL) THEN
    RETURN '{}'::jsonb;
END IF;
INSERT INTO account_deletions (actor_id)
    VALUES (actor_id)
ON CONFLICT
    DO NOTHING;
    PERFORM
        1
    FROM
        profiles
    WHERE
        id = actor_id
    FOR UPDATE;
    PERFORM
        1
    FROM
        cats c
    WHERE
        c.rescuer_id = actor_id
        OR c.id IN (
            SELECT
                unnest(bond_ids (a.cat_id))
            FROM
                applications a
            WHERE
                a.adopter_id = actor_id)
    ORDER BY
        c.id
    FOR UPDATE;
    FOR ROW IN
    SELECT
        a.id,
        a.status,
        a.adopter_id
    FROM
        applications a
        JOIN cats c ON c.id = a.cat_id
    WHERE
        a.status IN ('pending', 'reviewing', 'approved')
        AND (a.adopter_id = actor_id
            OR c.rescuer_id = actor_id)
            LOOP
                IF row.status = 'approved' THEN
                    PERFORM
                        qitta_action_as (actor_id, jsonb_build_object('action', 'cancel_adoption', 'id', row.id, 'reason', 'Account closed before handover'));
                ELSE
                    UPDATE
                        applications
                    SET
                        status = CASE WHEN row.adopter_id = actor_id THEN
                            'withdrawn'
                        ELSE
                            'cancelled'
                        END,
                        closed_at = now(),
                        updated_at = now()
                    WHERE
                        id = row.id;
                END IF;
            END LOOP;
    SELECT
        jsonb_build_object('checkins', coalesce((
                SELECT
                    jsonb_agg(k.photo)
                FROM checkins k
                JOIN applications a ON a.id = k.application_id
                WHERE
                    a.adopter_id = actor_id
                    AND nullif (k.photo, '') IS NOT NULL), '[]'))
    INTO
        paths;
    UPDATE
        checkins
    SET
        public = FALSE,
        publication_requested = FALSE,
        moderation_status = 'private',
        photo = NULL,
        body = '[account deleted]'
    WHERE
        application_id IN (
            SELECT
                id
            FROM
                applications
            WHERE
                adopter_id = actor_id);
    DELETE FROM listing_updates
    WHERE cat_id IN (
            SELECT
                id
            FROM
                cats
            WHERE
                rescuer_id = actor_id);
    DELETE FROM adopter_profiles
    WHERE id = actor_id;
    DELETE FROM saved_cats
    WHERE user_id = actor_id;
    DELETE FROM email_outbox
    WHERE recipient_id = actor_id;
    UPDATE
        reminders
    SET
        done_at = now()
    WHERE
        recipient_id = actor_id
        AND done_at IS NULL;
    UPDATE
        reports
    SET
        reporter_id = NULL
    WHERE
        reporter_id = actor_id;
    UPDATE
        cats
    SET
        status = 'paused'
    WHERE
        rescuer_id = actor_id
        AND status != 'adopted';
    UPDATE
        rescuers
    SET
        status = 'rejected',
        name = '[account deleted]',
        name_ar = '',instagram='',
        website = '',whatsapp='',
        whatsapp_public = FALSE
    WHERE
        id = actor_id;
    UPDATE
        applications
    SET
        contact_shared = FALSE,
        contact_text = NULL
    WHERE
        cat_id IN (
            SELECT
                id
            FROM
                cats
            WHERE
                rescuer_id = actor_id);
    UPDATE
        applications
    SET
        profile = jsonb_build_object('full_name', '[account deleted]', 'emirate', profile ->> 'emirate', 'area', '','housing','', 'floor', 0, 'netted', TRUE, 'pets_allowed', TRUE, 'other_pets', '','kids','', 'hours_alone', 0, 'experience', '','relocation_plan','', 'adult', TRUE, 'consent', FALSE),
        answers = '[]'
    WHERE
        adopter_id = actor_id;
    UPDATE
        messages
    SET
        text = '[account deleted]'
    WHERE
        sender_id = actor_id;
    UPDATE
        profiles
    SET
        deleted_at = now(),
        full_name = '[account deleted]',
        adult = FALSE,
        consent_at = NULL
    WHERE
        id = actor_id;
    RETURN paths;
END
$$;

