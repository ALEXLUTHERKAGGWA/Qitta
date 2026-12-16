BEGIN;
-- Upload quotas do not affect any of the cached health checks.
CREATE OR REPLACE FUNCTION public.refresh_health_trigger ()
    RETURNS TRIGGER
    LANGUAGE plpgsql
    SECURITY DEFINER
    SET search_path = public
    AS $$
DECLARE
    cid uuid;
BEGIN
    IF TG_TABLE_NAME = 'settings' THEN
        IF (OLD.data - ARRAY['media_hour_limit', 'media_day_limit']) IS NOT DISTINCT FROM (NEW.data - ARRAY['media_hour_limit', 'media_day_limit']) THEN
            RETURN NEW;
        END IF;
        FOR cid IN
        SELECT
            id
        FROM
            cats
        ORDER BY
            id LOOP
                PERFORM
                    refresh_cat_health (cid);
            END LOOP;
    ELSIF TG_TABLE_NAME = 'cats' THEN
        PERFORM
            refresh_cat_health (NEW.id);
    ELSE
        PERFORM
            refresh_cat_health (coalesce(NEW.cat_id, OLD.cat_id));
    END IF;
    RETURN coalesce(new, old);
END
$$;
UPDATE
    public.settings
SET
    data = '{"media_hour_limit":32,"media_day_limit":64}'::jsonb || data;
CREATE OR REPLACE FUNCTION public.media_quotas_valid (value jsonb)
    RETURNS boolean
    LANGUAGE sql
    IMMUTABLE
    AS $$
    SELECT
        CASE WHEN jsonb_typeof(value -> 'media_hour_limit') = 'number'
            AND jsonb_typeof(value -> 'media_day_limit') = 'number' THEN
            (value ->> 'media_hour_limit')::numeric BETWEEN 9 AND 500
            AND (value ->> 'media_day_limit')::numeric BETWEEN 9 AND 5000
            AND (value ->> 'media_hour_limit')::numeric = trunc((value ->> 'media_hour_limit')::numeric)
            AND (value ->> 'media_day_limit')::numeric = trunc((value ->> 'media_day_limit')::numeric)
            AND (value ->> 'media_hour_limit')::numeric <= (value ->> 'media_day_limit')::numeric
        ELSE
            FALSE
        END
$$;
ALTER TABLE public.settings
    ADD CONSTRAINT valid_media_quotas CHECK (public.media_quotas_valid (data));


CREATE OR REPLACE FUNCTION public.maintenance_reminders_page (after_id uuid DEFAULT NULL, page_size integer DEFAULT 50)
    RETURNS jsonb
    LANGUAGE plpgsql
    SECURITY DEFINER
    SET search_path = public
    AS $$
DECLARE
    reminder_row record;
    c record;
    processed integer = 0;
    health_processed integer = 0;
    followup_processed integer = 0;
    last_id uuid;
    failure text;
    today date = (now() at time zone 'Asia/Dubai')::date;
BEGIN
    -- Bounded candidates per call; a single invalid payload cannot roll back the rest.
    FOR c IN
    SELECT
        cats.id,
        cats.rescuer_id,
        h.data
    FROM
        cats
        JOIN health_records h ON h.cat_id = cats.id
    WHERE
        cats.status IN ('available', 'reserved')
        AND (after_id IS NULL
            OR cats.id > after_id)
        AND NOT EXISTS (
            SELECT
                1
            FROM
                maintenance_failures f
            WHERE
                f.step = 'health_reminder'
                AND f.entity_key = cats.id::text
                AND f.last_attempt_at > now() - interval '1 day')
        AND EXISTS (
            SELECT
                1
            FROM
                cat_health_cache k
            WHERE
                k.cat_id = cats.id
                AND k.valid_until BETWEEN today AND today + 14)
    ORDER BY
        cats.id
    LIMIT least (greatest (page_size, 1), 100)
    LOOP
        processed = processed + 1;
        health_processed = health_processed + 1;
        last_id = c.id;
        BEGIN
            INSERT INTO email_outbox (recipient_id, kind, entity_id, payload, dedupe_key)
            SELECT
                c.rescuer_id,
                'health_reminder',
                c.id,
                jsonb_build_object('due_at', v.due, 'failing_items', jsonb_build_array(v.kind)),
                c.id::text || ':' || v.kind || ':' || v.due::text
            FROM (
                VALUES ('vaccines', nullif (c.data ->> 'booster_due', '')::date),('check',nullif(c.data->>'checked_at','')::date + (
                            SELECT
                                (data ->> 'recheck_days')::int
                            FROM
                                settings))) v (kind, due)
        WHERE
            v.due BETWEEN today AND today + 14
            AND NOT EXISTS (
                SELECT
                    1
                FROM
                    email_outbox e
                WHERE
                    e.kind = 'health_reminder'
                    AND e.dedupe_key = c.id::text || ':' || v.kind || ':' || v.due::text)
        ON CONFLICT (dedupe_key)
            DO NOTHING;
        EXCEPTION
            WHEN OTHERS THEN
                INSERT INTO maintenance_failures (step, entity_key, last_error)
                    VALUES ('health_reminder', c.id::text,
                        LEFT (SQLSTATE || ': ' || SQLERRM, 2000))
                ON CONFLICT (step, entity_key)
                    DO UPDATE SET
                        last_error = excluded.last_error,
                        last_attempt_at = now();
        END;
    END LOOP;
    FOR reminder_row IN
    SELECT
        r.*
    FROM
        reminders r
    WHERE
        r.due_at <= now()
        AND r.done_at IS NULL
        AND NOT EXISTS (
            SELECT
                1
            FROM
                maintenance_failures f
            WHERE
                f.step = 'reminder'
                AND f.entity_key = r.id::text
                AND f.last_attempt_at > now() - interval '1 day')
    ORDER BY
        r.due_at,
        r.id
    LIMIT least (greatest (page_size, 1), 100)
    FOR UPDATE
        SKIP LOCKED LOOP
            processed = processed + 1;
            followup_processed = followup_processed + 1;
            BEGIN
                INSERT INTO email_outbox (recipient_id, kind, entity_id, payload)
                    VALUES (reminder_row.recipient_id, 'reminder', reminder_row.application_id, jsonb_build_object('kind', reminder_row.kind, 'cat_id', reminder_row.cat_id));
                    UPDATE
                        reminders
                    SET
                        done_at = now()
                    WHERE
                        id = reminder_row.id;
                        IF reminder_row.kind = 'annual_care' THEN
                            INSERT INTO reminders (recipient_id, application_id, cat_id, kind, due_at)
                                VALUES (reminder_row.recipient_id, reminder_row.application_id, reminder_row.cat_id, 'annual_care', reminder_row.due_at + interval '1 year')
                            ON CONFLICT
                                DO NOTHING;
                            END IF;
            EXCEPTION
                WHEN OTHERS THEN
                    INSERT INTO maintenance_failures (step, entity_key, last_error)
                        VALUES ('reminder', reminder_row.id::text,
                            LEFT (SQLSTATE || ': ' || SQLERRM, 2000))
                    ON CONFLICT (step, entity_key)
                        DO UPDATE SET
                            last_error = excluded.last_error,
                            last_attempt_at = now();
            END;
END LOOP;
RETURN jsonb_build_object('processed', processed, 'health_processed', health_processed, 'followup_processed', followup_processed, 'cursor', coalesce(last_id, after_id), 'complete', health_processed < least (greatest (page_size, 1), 100)
    AND followup_processed < least (greatest (page_size, 1), 100));
END
$$;

CREATE OR REPLACE FUNCTION public.maintenance_reminders (page_size integer DEFAULT 50)
    RETURNS jsonb
    LANGUAGE sql
    SECURITY DEFINER
    SET search_path = public
    AS $$
    SELECT
        maintenance_reminders_page (NULL, page_size)
$$;

CREATE OR REPLACE FUNCTION public.maintenance_next (step_name text)
    RETURNS jsonb
    LANGUAGE plpgsql
    SECURITY DEFINER
    SET search_path = public
    AS $$
DECLARE
    state_row maintenance_state;
    result jsonb;
BEGIN
    SELECT
        *
    INTO
        state_row
    FROM
        maintenance_state
    WHERE
        step = step_name
    FOR UPDATE
        SKIP LOCKED;
    IF NOT FOUND THEN
        RETURN jsonb_build_object('busy', TRUE, 'complete', FALSE);
    END IF;
    IF state_row.completed_at IS NOT NULL THEN
        RETURN jsonb_build_object('complete', TRUE, 'skipped', TRUE);
    END IF;
    CASE step_name
    WHEN 'health' THEN
        result = maintenance_health (nullif (state_row.cursor_value, '')::uuid, 50);
    WHEN 'media' THEN
        result = maintenance_media (state_row.cursor_value, 50);
    WHEN 'reminders' THEN
        result = maintenance_reminders_page (nullif (state_row.cursor_value, '')::uuid, 50);
    WHEN 'retention' THEN
        result = maintenance_retention (100);
    ELSE
        RAISE EXCEPTION 'required';
    END CASE;
    UPDATE
        maintenance_state
    SET
        cursor_value = result ->> 'cursor',
        completed_at = CASE WHEN (result ->> 'complete')::boolean THEN
            now()
        ELSE
            NULL
        END,
        updated_at = now()
    WHERE
        step = step_name;
    RETURN result;
END
$$;



CREATE OR REPLACE FUNCTION public.maintenance_health (after_id uuid DEFAULT NULL, page_size integer DEFAULT 50)
    RETURNS jsonb
    LANGUAGE plpgsql
    SECURITY DEFINER
    SET search_path = public
    AS $$
DECLARE
    item record;
    processed integer = 0;
    paused integer = 0;
    last_id uuid;
    failure text;
    reasons text[];
BEGIN
    FOR item IN
    SELECT
        c.id,
        c.rescuer_id
    FROM
        cats c
    WHERE
        c.status IN ('available', 'reserved', 'coming_soon')
        AND (after_id IS NULL
            OR c.id > after_id)
    ORDER BY
        c.id
    LIMIT least (greatest (page_size, 1), 100)
    LOOP
        processed = processed + 1;
        last_id = item.id;
        BEGIN
            PERFORM
                1
            FROM
                cats
            WHERE
                id = ANY (bond_ids (item.id))
            ORDER BY
                id
            FOR UPDATE
                NOWAIT;
            PERFORM
                refresh_cat_health (item.id);
            reasons = '{}';
            IF EXISTS (
                SELECT
                    1
                FROM
                    cats
                WHERE
                    id = item.id
                    AND status = 'coming_soon'
                    AND (nullif (data ->> 'ready_from', '') IS NULL
                        OR (data ->> 'ready_from')::date < (now() at time zone 'Asia/Dubai')::date)) THEN
            reasons = ARRAY['comingSoonExpired'];
        ELSIF EXISTS (
                SELECT
                    1
                FROM
                    cats
                WHERE
                    id = item.id
                    AND status IN ('available', 'reserved'))
                AND NOT cached_ready (item.id) THEN
                SELECT
                    errors
                INTO
                    reasons
                FROM
                    cat_health_cache
                WHERE
                    cat_id = item.id;
            IF coalesce(cardinality(reasons), 0) = 0 THEN
                reasons = ARRAY['check'];
            END IF;
        END IF;
        IF cardinality(reasons) > 0 THEN
            PERFORM
                pause_pair (item.id);
            paused = paused + 1;
            INSERT INTO email_outbox (recipient_id, kind, entity_id, payload)
                VALUES (item.rescuer_id, 'health_update', item.id, jsonb_build_object('failing_items', to_jsonb (reasons)));
        END IF;
        DELETE FROM maintenance_failures
        WHERE step = 'health'
            AND entity_key = item.id::text;
        EXCEPTION
            WHEN OTHERS THEN
                failure = SQLSTATE || ': ' || SQLERRM;
    INSERT INTO maintenance_failures (step, entity_key, last_error)
        VALUES ('health', item.id::text,
            LEFT (failure, 2000))
    ON CONFLICT (step, entity_key)
        DO UPDATE SET
            last_error = excluded.last_error,
            last_attempt_at = now();
        -- Dirty records fail closed. A busy listing is left for the next maintenance cycle.
        IF SQLSTATE != '55P03' THEN
            BEGIN
                PERFORM
                    1
                FROM
                    cats
                WHERE
                    id = ANY (bond_ids (item.id))
                ORDER BY
                    id
                FOR UPDATE
                    NOWAIT;
                    PERFORM
                        pause_pair (item.id);
                        paused = paused + 1;
                INSERT INTO email_outbox (recipient_id, kind, entity_id, payload, dedupe_key)
                    VALUES (item.rescuer_id, 'health_update', item.id, jsonb_build_object('failing_items', jsonb_build_array('recordsNeedCorrection')), item.id::text || ':invalid-record:' || CURRENT_DATE::text || ':' || md5(failure))
                ON CONFLICT (dedupe_key)
                    DO NOTHING;
                INSERT INTO reports (reporter_id, target_id, target_type, reason)
                SELECT
                    NULL,
                    item.id,
                    'cat',
                    'Health record check failed'
                WHERE
                    NOT EXISTS (
                        SELECT
                            1
                        FROM
                            reports
                        WHERE
                            target_id = item.id
                            AND reason = 'Health record check failed'
                            AND NOT resolved);
            EXCEPTION
                WHEN lock_not_available THEN
                    NULL;
            END;
    END IF;
        END;
END LOOP;
RETURN jsonb_build_object('processed', processed, 'paused', paused, 'cursor', last_id, 'complete', processed < least (greatest (page_size, 1), 100));
END
$$;



CREATE OR REPLACE FUNCTION public.chat_accepts_messages (value text)
    RETURNS boolean
    LANGUAGE sql
    IMMUTABLE
    AS $$
    SELECT
        value NOT IN ('declined', 'withdrawn', 'cancelled', 'returned')
$$;

DROP INDEX public.applications_open_chat;

CREATE INDEX applications_open_chat ON public.applications (id)
WHERE
    public.chat_accepts_messages (status);

CREATE OR REPLACE FUNCTION public.enqueue_unread_email (aid uuid, recipient uuid)
    RETURNS void
    LANGUAGE plpgsql
    SECURITY DEFINER
    SET search_path = public
    AS $$
DECLARE
    seq bigint;
    r application_reads;
BEGIN
    IF NOT EXISTS (
        SELECT
            1
        FROM
            applications a
            JOIN cats c ON c.id = a.cat_id
        WHERE
            a.id = aid
            AND recipient IN (a.adopter_id, c.rescuer_id)
            AND chat_accepts_messages (a.status)) THEN
    RETURN;
END IF;
INSERT INTO application_reads (application_id, user_id)
    VALUES (aid, recipient)
ON CONFLICT
    DO NOTHING;
    SELECT
        *
    INTO
        r
    FROM
        application_reads
    WHERE
        application_id = aid
        AND user_id = recipient
    FOR UPDATE;
    SELECT
        max(message_no)
    INTO
        seq
    FROM
        messages
    WHERE
        application_id = aid
        AND sender_id != recipient;
    IF seq IS NULL OR seq <= r.last_read_no THEN
        RETURN;
    END IF;
    UPDATE
        email_outbox
    SET
        payload = payload || jsonb_build_object('through_no', seq)
    WHERE
        recipient_id = recipient
        AND entity_id = aid
        AND kind = 'unread_chat'
        AND sent_at IS NULL
        AND cancelled_at IS NULL;
    IF found THEN
        RETURN;
    END IF;
    IF seq <= r.notified_no OR r.last_delivered_at > now() - interval '30 minutes' THEN
        RETURN;
    END IF;
INSERT INTO email_outbox (recipient_id, kind, entity_id, payload, next_attempt_at)
    VALUES (recipient, 'unread_chat', aid, jsonb_build_object('through_no', seq), greatest (now() + interval '5 minutes', coalesce(r.last_delivered_at + interval '30 minutes', '-infinity')));
    UPDATE
        application_reads
    SET
        notified_no = seq,
        last_notice_at = now()
    WHERE
        application_id = aid
        AND user_id = recipient;
END
$$;

CREATE OR REPLACE FUNCTION public.chat_email_pending (task_id uuid)
    RETURNS boolean
    LANGUAGE sql
    STABLE
    SECURITY DEFINER
    SET search_path = public
    AS $$
    SELECT
        EXISTS (
            SELECT
                1
            FROM
                email_outbox e
                JOIN applications a ON a.id = e.entity_id
            WHERE
                e.id = task_id
                AND e.cancelled_at IS NULL
                AND e.sent_at IS NULL
                AND chat_accepts_messages (a.status)
                AND unread_count (a.id, e.recipient_id) > 0)
$$;

CREATE OR REPLACE FUNCTION public.queue_due_chats ()
    RETURNS void
    LANGUAGE plpgsql
    SECURITY DEFINER
    SET search_path = public
    AS $$
DECLARE
    recipient_row record;
BEGIN
    FOR recipient_row IN
    SELECT
        r.application_id,
        r.user_id
    FROM
        application_reads r
        JOIN applications a ON a.id = r.application_id
        JOIN cats c ON c.id = a.cat_id
    WHERE
        chat_accepts_messages (a.status)
        AND r.user_id IN (a.adopter_id, c.rescuer_id)
        AND (r.last_delivered_at IS NULL
            OR r.last_delivered_at <= now() - interval '30 minutes')
        AND EXISTS (
            SELECT
                1
            FROM
                messages m
            WHERE
                m.application_id = r.application_id
                AND m.sender_id != r.user_id
                AND m.message_no > greatest (r.last_read_no, r.notified_no))
        AND NOT EXISTS (
            SELECT
                1
            FROM
                email_outbox e
            WHERE
                e.entity_id = r.application_id
                AND e.recipient_id = r.user_id
                AND e.kind = 'unread_chat'
                AND e.sent_at IS NULL
                AND e.cancelled_at IS NULL)
    ORDER BY
        r.last_delivered_at NULLS FIRST,
        r.application_id,
        r.user_id
    LIMIT 100 LOOP
        PERFORM
            enqueue_unread_email (recipient_row.application_id, recipient_row.user_id);
    END LOOP;
END
$$;



CREATE OR REPLACE FUNCTION public.qitta_action (p jsonb)
    RETURNS jsonb
    LANGUAGE plpgsql
    SECURITY DEFINER
    SET search_path = public
    AS $$
DECLARE
    uid uuid = auth.uid ();
    role_name app_role;
    op text = p ->> 'action';
    v_id uuid;
    cid uuid;
    target cats;
    app applications;
    prof jsonb;
    h jsonb;
    d jsonb;
    r jsonb;
    s jsonb;
    result jsonb = '{}';
    pair uuid;
    status_name text;
    body text;
    clauses jsonb;
    gate_reasons text[];
    checked date = (now() at time zone 'Asia/Dubai')::date;
BEGIN
    IF uid IS NULL THEN
        RAISE EXCEPTION 'securityError';
    END IF;
    SELECT
        ROLE
    INTO
        role_name
    FROM
        profiles
    WHERE
        id = uid
        AND deleted_at IS NULL;
    IF NOT found THEN
        RAISE EXCEPTION 'securityError';
    END IF;
    SELECT
        data
    INTO
        s
    FROM
        settings;
    PERFORM
        consume_rate ('actions', 120, 1);
    IF op IN ('set_settings', 'set_content', 'publish', 'approve_rescuer', 'resolve', 'pause_listing') AND role_name IS DISTINCT FROM 'admin' THEN
        RAISE EXCEPTION 'securityError';
    END IF;
    IF op = 'save_profile' THEN
        prof = p -> 'profile';
        IF coalesce((prof ->> 'adult')::boolean, FALSE) = FALSE OR coalesce((prof ->> 'consent')::boolean, FALSE) = FALSE OR coalesce((prof ->> 'netted')::boolean, FALSE) = FALSE OR coalesce((prof ->> 'pets_allowed')::boolean, FALSE) = FALSE OR length(coalesce(prof ->> 'relocation_plan', ''))<20 or length(coalesce(prof->>'experience','')) < 10 OR prof ->> 'emirate' NOT IN ('dubai', 'abu_dhabi', 'sharjah', 'ajman', 'ras_al_khaimah', 'fujairah', 'umm_al_quwain') OR length(coalesce(prof ->> 'full_name', '')) < 2 OR coalesce((prof ->> 'hours_alone')::int, -1)
            NOT BETWEEN 0 AND 24 THEN
            RAISE EXCEPTION 'profileIncomplete';
        END IF;
        INSERT INTO adopter_profiles
            VALUES (uid, prof, now())
        ON CONFLICT (id)
            DO UPDATE SET
                data = excluded.data,
                updated_at = now();
        UPDATE
            profiles
        SET
            adult = TRUE,
            consent_at = coalesce(consent_at, now()),
            full_name = prof ->> 'full_name'
        WHERE
            id = uid;
    ELSIF op = 'consent' THEN
        IF NOT coalesce((p ->> 'adult')::boolean, FALSE) OR NOT coalesce((p ->> 'consent')::boolean, FALSE) THEN
            RAISE EXCEPTION 'required';
        END IF;
        UPDATE
            profiles
        SET
            adult = TRUE,
            consent_at = now()
        WHERE
            id = uid;
    ELSIF op = 'save_cat' THEN
        cid = (p ->> 'id')::uuid;
        IF NOT is_public_cat (cid) THEN
            RAISE EXCEPTION 'securityError';
        END IF;
        IF EXISTS (
            SELECT
                1
            FROM
                saved_cats
            WHERE
                user_id = uid
                AND cat_id = cid) THEN
        DELETE FROM saved_cats
        WHERE user_id = uid
            AND cat_id = cid;
    ELSE
        INSERT INTO saved_cats
            VALUES (uid, cid);
    END IF;
ELSIF op = 'save_rescuer' THEN
    PERFORM
        consume_rate ('rescuers', 5, 60);
    r = p -> 'rescuer';
    IF length(coalesce(r ->> 'name', ''))<2 or length(coalesce(r->>'clinic','')) < 3 OR jsonb_array_length(coalesce(r -> 'emirates', '[]')) < 1 THEN
        RAISE EXCEPTION 'required';
    END IF;
    IF coalesce(r ->> 'whatsapp', '')!='' AND r ->> 'whatsapp' !~ '^\+9715\d{8}$' THEN
        RAISE EXCEPTION 'phoneError';
    END IF;
    IF (coalesce(r ->> 'instagram', '')!='' AND r ->> 'instagram' !~ '^https://') OR (coalesce(r ->> 'website', '')!='' AND r ->> 'website' !~ '^https://') THEN
        RAISE EXCEPTION 'required';
    END IF;
    INSERT INTO rescuers (id, name, name_ar, kind, emirates, instagram, website, clinic, whatsapp, whatsapp_public)
        VALUES (uid, r ->> 'name', r ->> 'name_ar', r ->> 'kind', ARRAY (
                SELECT
                    jsonb_array_elements_text(r -> 'emirates')),
                r ->> 'instagram',
                r ->> 'website',
                r ->> 'clinic',
                r ->> 'whatsapp',
                coalesce((r ->> 'whatsapp_public')::boolean, FALSE))
    ON CONFLICT (id)
        DO UPDATE SET
            name = excluded.name,
            name_ar = excluded.name_ar,
            kind = excluded.kind,
            emirates = excluded.emirates,
            instagram = excluded.instagram,
            website = excluded.website,
            clinic = excluded.clinic,
            whatsapp = excluded.whatsapp,
            whatsapp_public = excluded.whatsapp_public,
            status = CASE WHEN rescuers.status = 'approved' THEN
                'approved'
            ELSE
                'pending'
            END;
ELSIF op = 'save_listing' THEN
    RETURN save_listing_update (p);
ELSIF op = 'publish' THEN
    RETURN publish_pair (p, FALSE);
ELSIF op = 'coming_soon' THEN
    RETURN publish_pair (p, TRUE);
ELSIF op = 'pause_listing' THEN
    cid = (p ->> 'id')::uuid;
    PERFORM
        pause_pair (cid);
    result = jsonb_build_object('changed_cat_ids', to_jsonb (bond_ids (cid)));
ELSIF op = 'approve_rescuer' THEN
    RETURN review_rescuer (p);
ELSIF op = 'set_locale' THEN
    IF p ->> 'locale' NOT IN ('en', 'ar') THEN
        RAISE EXCEPTION 'required';
    END IF;
    UPDATE
        profiles
    SET
        locale = p ->> 'locale'
    WHERE
        id = uid;
ELSIF op = 'mark_read' THEN
    RETURN mark_application_read (p);
ELSIF op = 'apply' THEN
    PERFORM
        consume_rate ('applications', 6, 60);
    PERFORM
        pg_advisory_xact_lock(hashtextextended(uid::text, 0));
    IF NOT EXISTS (
        SELECT
            1
        FROM
            auth.users
        WHERE
            id = uid
            AND phone ~ '^(\+|00)?9715\d{8}$'
            AND phone_confirmed_at IS NOT NULL
            AND email_confirmed_at IS NOT NULL)
        OR NOT EXISTS (
            SELECT
                1
            FROM
                profiles
            WHERE
                id = uid
                AND adult
                AND consent_at IS NOT NULL) THEN
        RAISE EXCEPTION 'securityError';
END IF;
    SELECT
        data
    INTO
        prof
    FROM
        adopter_profiles
    WHERE
        id = uid;
    IF prof IS NULL THEN
        RAISE EXCEPTION 'saveProfileFirst';
    END IF;
    IF (
        SELECT
            count(*)
        FROM
            applications
        WHERE
            adopter_id = uid AND status IN ('pending', 'reviewing', 'approved')) >= (s ->> 'application_cap')::int THEN
        RAISE EXCEPTION 'applicationCap';
    END IF;
    cid = (p ->> 'cat_id')::uuid;
    SELECT
        *
    INTO
        target
    FROM
        cats
    WHERE
        id = cid
    FOR UPDATE;
    IF EXISTS (
        SELECT
            1
        FROM
            applications
        WHERE
            cat_id = ANY (array_remove(ARRAY[cid, nullif (target.data ->> 'bonded_id', '')::uuid], NULL))
            AND status IN ('approved', 'completed')) THEN
    RAISE EXCEPTION 'listingUnavailable';
END IF;
    IF target.rescuer_id = uid THEN
        RAISE EXCEPTION 'selfAdoption';
    END IF;
    IF target.id IS NULL OR NOT EXISTS (
        SELECT
            1
        FROM
            rescuers r
            JOIN profiles pr ON pr.id = r.id
        WHERE
            r.id = target.rescuer_id AND r.status = 'approved' AND pr.deleted_at IS NULL) OR (target.status = 'available' AND NOT cached_ready (target.id)) OR target.status NOT IN ('available', 'coming_soon') OR (target.status = 'coming_soon' AND NOT (s ->> 'coming_soon')::boolean) THEN
        RAISE EXCEPTION 'listingUnavailable';
    END IF;
    pair = nullif (target.data ->> 'bonded_id', '')::uuid;
    IF NOT publicly_visible (cid) THEN
        RAISE EXCEPTION 'listingUnavailable';
    END IF;
    IF pair IS NOT NULL AND NOT EXISTS (
        SELECT
            1
        FROM
            cats
        WHERE
            id = pair AND status IN ('available', 'coming_soon') AND data ->> 'bonded_id' = cid::text AND rescuer_id = target.rescuer_id) THEN
        RAISE EXCEPTION 'listingUnavailable';
    END IF;
    IF EXISTS (
        SELECT
            1
        FROM
            applications
        WHERE
            adopter_id = uid
            AND cat_id = ANY (array_remove(ARRAY[cid, pair], NULL))
            AND status NOT IN ('declined', 'withdrawn', 'cancelled', 'returned')) THEN
    RAISE EXCEPTION 'duplicate';
END IF;
    IF jsonb_array_length(p -> 'answers')
        NOT BETWEEN 2 AND 3 OR EXISTS (
        SELECT
            1
        FROM
            jsonb_array_elements_text(p -> 'answers') x
        WHERE
            length(x) < 10 OR length(x) > 2000) THEN
        RAISE EXCEPTION 'required';
    END IF;
INSERT INTO applications (cat_id, adopter_id, profile, answers)
    VALUES (cid, uid, prof, p -> 'answers')
RETURNING
    id
INTO
    v_id;
    result = jsonb_build_object('id', v_id);
ELSIF op IN ('message', 'change_application', 'withdraw', 'schedule', 'share_contact', 'agreement', 'handover', 'checkin', 'cancel_adoption', 'return_cat') THEN
    v_id = (p ->> 'id')::uuid;
    SELECT
        *
    INTO
        app
    FROM
        applications
    WHERE
        id = v_id;
    IF app.id IS NULL OR NOT can_access_app (v_id) THEN
        RAISE EXCEPTION 'securityError';
    END IF;
    -- Lock both cats in UUID order so bonded reservations cannot race or deadlock.
    SELECT
        *
    INTO
        target
    FROM
        cats
    WHERE
        id = app.cat_id;
    pair = nullif (target.data ->> 'bonded_id', '')::uuid;
    PERFORM
        1
    FROM
        cats
    WHERE
        id = ANY (array_remove(ARRAY[app.cat_id, pair], NULL))
    ORDER BY
        id
    FOR UPDATE;
    SELECT
        *
    INTO
        target
    FROM
        cats
    WHERE
        id = app.cat_id;
    SELECT
        *
    INTO
        app
    FROM
        applications
    WHERE
        id = v_id
    FOR UPDATE;
    IF op IN ('change_application', 'schedule', 'share_contact', 'handover', 'return_cat') AND target.rescuer_id != uid AND role_name IS DISTINCT FROM 'admin' THEN
        RAISE EXCEPTION 'securityError';
    END IF;
    IF op = 'cancel_adoption' THEN
        IF app.status != 'approved' THEN
            RAISE EXCEPTION 'securityError';
        END IF;
        UPDATE
            agreements
        SET
            voided_at = now(),
            void_reason =
            LEFT (coalesce(p ->> 'reason', 'Cancelled before handover'),
                2000)
        WHERE
            application_id = v_id
            AND voided_at IS NULL;
        UPDATE
            applications
        SET
            status = 'cancelled',
            closed_at = now(),
            updated_at = now(),
            note =
            LEFT (p ->> 'reason',
                2000)
        WHERE
            id = v_id;
        UPDATE
            cats c
        SET
            status = CASE WHEN EXISTS (
                SELECT
                    1
                FROM
                    rescuers
                WHERE
                    id = c.rescuer_id
                    AND status = 'approved')
                AND cardinality(health_errors (c.id, FALSE)) = 0
                AND EXISTS (
                    SELECT
                        1
                    FROM
                        health_records
                    WHERE
                        cat_id = c.id
                        AND verified_at IS NOT NULL) THEN
                'available'::cat_status
            WHEN c.status = 'coming_soon' THEN
                'coming_soon'::cat_status
            ELSE
                'paused'::cat_status
            END
        WHERE
            c.id = ANY (array_remove(ARRAY[target.id, pair], NULL));
        UPDATE
            reminders
        SET
            done_at = now()
        WHERE
            application_id = v_id
            AND done_at IS NULL;
        UPDATE
            email_outbox
        SET
            cancelled_at = now()
        WHERE
            entity_id = v_id
            AND kind = 'agreement'
            AND sent_at IS NULL;
    ELSIF op = 'return_cat' THEN
        IF app.status != 'completed' OR length(trim(coalesce(p ->> 'reason', ''))) < 5 THEN
            RAISE EXCEPTION 'required';
        END IF;
        UPDATE
            applications
        SET
            status = 'returned',
            returned_at = now(),
            closed_at = now(),
            updated_at = now(),
            note =
            LEFT (p ->> 'reason',
                2000)
        WHERE
            id = v_id;
        UPDATE
            agreements
        SET
            ended_at = now()
        WHERE
            application_id = v_id;
        UPDATE
            cats
        SET
            status = 'paused',
            adopted_at = NULL
        WHERE
            id = ANY (array_remove(ARRAY[target.id, pair], NULL));
        UPDATE
            health_records
        SET
            verified_at = NULL,
            verified_by = NULL
        WHERE
            cat_id = ANY (array_remove(ARRAY[target.id, pair], NULL));
        UPDATE
            reminders
        SET
            done_at = now()
        WHERE
            application_id = v_id
            AND done_at IS NULL;
    ELSIF op = 'message' THEN
        PERFORM
            consume_rate ('messages', 30, 1);
        IF NOT chat_accepts_messages (app.status) THEN
            RAISE EXCEPTION 'listingUnavailable';
        END IF;
        body = trim(coalesce(p ->> 'text', ''));
        IF body !~ '\S' OR char_length(body)
            NOT BETWEEN 1 AND 2000 THEN
            RAISE EXCEPTION 'validationError';
        END IF;
        IF NOT app.contact_shared THEN
            body = mask_contact (body);
        END IF;
        INSERT INTO messages (application_id, sender_id, text)
            VALUES (v_id, uid, body);
        IF body ~* '(for\s+sale|breeder|deposit|للبيع|عربون)' THEN
            INSERT INTO reports (reporter_id, target_id, target_type, reason)
                VALUES (uid, v_id, 'application', 'Auto flag');
        END IF;
    ELSIF op = 'change_application' THEN
        IF app.status NOT IN ('pending', 'reviewing') THEN
            RAISE EXCEPTION 'listingUnavailable';
        END IF;
        status_name = p ->> 'status';
        IF status_name NOT IN ('reviewing', 'approved', 'declined') THEN
            RAISE EXCEPTION 'listingUnavailable';
        END IF;
        IF status_name = 'approved' THEN
            IF NOT EXISTS (
                SELECT
                    1
                FROM
                    rescuers r
                    JOIN profiles pr ON pr.id = r.id
                WHERE
                    r.id = target.rescuer_id
                    AND r.status = 'approved'
                    AND pr.deleted_at IS NULL) THEN
            RAISE EXCEPTION 'listingUnavailable';
        END IF;
        IF target.status NOT IN ('available', 'coming_soon') OR EXISTS (
            SELECT
                1
            FROM
                applications
            WHERE
                cat_id = ANY (array_remove(ARRAY[target.id, pair], NULL)) AND id != v_id AND status IN ('approved', 'completed')) THEN
            RAISE EXCEPTION 'listingUnavailable';
        END IF;
        IF target.status = 'coming_soon' AND NOT (s ->> 'coming_soon')::boolean THEN
            RAISE EXCEPTION 'listingUnavailable';
        END IF;
        IF pair IS NOT NULL AND NOT EXISTS (
            SELECT
                1
            FROM
                cats
            WHERE
                id = pair AND status IN ('available', 'coming_soon') AND data ->> 'bonded_id' = target.id::text) THEN
            RAISE EXCEPTION 'listingUnavailable';
        END IF;
        UPDATE
            cats
        SET
            status = 'reserved'
        WHERE
            id = ANY (array_remove(ARRAY[target.id, pair], NULL))
            AND status = 'available';
        UPDATE
            applications
        SET
            status = 'declined',
            declined_at = now(),
            updated_at = now(),
            note = CASE WHEN (
                SELECT
                    locale
                FROM
                    profiles
                WHERE
                    id = applications.adopter_id) = 'ar' THEN
                'شكراً لاهتمامك. تم حجز القطة لبيت آخر. نأمل أن تجد رفيقك قريباً.'
            ELSE
                'Thank you for caring. This cat is now reserved for another home. Your companion is still out there.'
            END
        WHERE
            cat_id = ANY (array_remove(ARRAY[target.id, pair], NULL))
            AND id != v_id
            AND status IN ('pending', 'reviewing');
    END IF;
    UPDATE
        applications
    SET
        status = status_name,
        note =
    LEFT (p ->> 'note',
        2000),
    declined_at = CASE WHEN status_name = 'declined' THEN
        now()
    ELSE
        NULL
    END,
    updated_at = now()
WHERE
    id = v_id;
ELSIF op = 'withdraw' THEN
    IF app.adopter_id != uid OR app.status NOT IN ('pending', 'reviewing') THEN
        RAISE EXCEPTION 'securityError';
    END IF;
    UPDATE
        applications
    SET
        status = 'withdrawn',
        closed_at = now(),
        updated_at = now()
    WHERE
        id = v_id;
ELSIF op = 'schedule' THEN
    IF (p ->> 'time')::timestamptz < now() OR p ->> 'kind' NOT IN ('meet', 'home') OR app.status NOT IN ('pending', 'reviewing', 'approved') THEN
        RAISE EXCEPTION 'required';
    END IF;
    UPDATE
        applications
    SET
        scheduled_at = (p ->> 'time')::timestamptz,
        meeting_kind = p ->> 'kind',
        updated_at = now()
    WHERE
        id = v_id;
    INSERT INTO email_outbox (recipient_id, kind, entity_id, payload)
        VALUES (app.adopter_id, 'meeting', v_id, jsonb_build_object('at', p ->> 'time'));
ELSIF op = 'share_contact' THEN
    IF length(coalesce(p ->> 'contact', '')) < 3 OR length(p ->> 'contact') > 500 THEN
        RAISE EXCEPTION 'required';
    END IF;
    UPDATE
        applications
    SET
        contact_shared = TRUE,
        contact_text = p ->> 'contact'
    WHERE
        id = v_id;
ELSIF op = 'agreement' THEN
    RETURN sign_adoption (p);
ELSIF op = 'handover' THEN
    IF app.status != 'approved' OR NOT EXISTS (
        SELECT
            1
        FROM
            agreements
        WHERE
            application_id = v_id AND voided_at IS NULL AND ended_at IS NULL) THEN
        RAISE EXCEPTION
            USING message = 'healthGate', detail = '["agreementRequired"]';
        END IF;
        IF NOT EXISTS (
            SELECT
                1
            FROM
                rescuers
            WHERE
                id = target.rescuer_id
                AND status = 'approved') THEN
        RAISE EXCEPTION 'listingUnavailable';
    END IF;
    foreach cid IN ARRAY bond_ids (target.id)
    LOOP
        SELECT
            array_agg(DISTINCT item)
        INTO
            gate_reasons
        FROM
            unnest(health_errors (cid, FALSE) || CASE WHEN NOT cached_ready (cid) THEN
        ARRAY['recordsVerification']
    ELSE
        '{}'::text[]
    END || CASE WHEN EXISTS (
        SELECT
            1
        FROM cats
        WHERE
            id = cid
            AND status != 'reserved') THEN
        ARRAY['reservationRequired']
    ELSE
        '{}'::text[]
    END) item;
        IF cardinality(gate_reasons) > 0 THEN
            RAISE EXCEPTION
                USING message = 'healthGate', detail = to_jsonb (gate_reasons)::text;
            END IF;
        END LOOP;
        UPDATE
            cats
        SET
            status = 'adopted',
            adopted_at = now()
        WHERE
            id = ANY (array_remove(ARRAY[target.id, pair], NULL));
        UPDATE
            applications
        SET
            status = 'completed',
            completed_at = now(),
            updated_at = now()
        WHERE
            id = v_id;
        INSERT INTO reminders (recipient_id, application_id, cat_id, kind, due_at)
            VALUES (app.adopter_id, v_id, target.id, 'annual_care', now() + interval '1 year');
        INSERT INTO reminders (recipient_id, application_id, cat_id, kind, due_at)
        SELECT
            app.adopter_id,
            v_id,
            target.id,
            v.kind,
            now() + v.days * interval '1 day'
        FROM (
            VALUES ('day3', 3),
                ('week2', 14),
                ('month3', 90)) v (kind, days);
        INSERT INTO reminders (recipient_id, application_id, cat_id, kind, due_at)
        SELECT
            app.adopter_id,
            v_id,
            c.id,
            'booster',
            (h.data ->> 'booster_due')::date - interval '14 days'
        FROM
            cats c
            JOIN health_records h ON h.cat_id = c.id
        WHERE
            c.id = ANY (array_remove(ARRAY[target.id, pair], NULL));
    ELSIF op = 'checkin' THEN
        IF app.adopter_id != uid OR app.status != 'completed' THEN
            RAISE EXCEPTION 'securityError';
        END IF;
        body = trim(p ->> 'body');
        IF char_length(body)
            NOT BETWEEN 10 AND 5000 THEN
            RAISE EXCEPTION 'validationError';
        END IF;
        IF nullif (p ->> 'photo', '') IS NOT NULL AND p ->> 'photo' NOT LIKE uid::text || '/' || v_id::text || '/%' THEN
            RAISE EXCEPTION 'photos';
        END IF;
        INSERT INTO checkins (application_id, body, photo, public, publication_requested, moderation_status)
            VALUES (v_id, body, p ->> 'photo', FALSE, coalesce((p ->> 'public')::boolean, FALSE), CASE WHEN coalesce((p ->> 'public')::boolean, FALSE) THEN
                    'pending'
                ELSE
                    'private'
                END);
        UPDATE
            reminders
        SET
            done_at = now()
        WHERE
            application_id = v_id
            AND due_at <= now()
            AND kind IN ('day3', 'week2', 'month3');
    END IF;
ELSIF op = 'report' THEN
    IF p ->> 'target_type' = 'application' AND NOT can_access_app ((p ->> 'target_id')::uuid) THEN
        RAISE EXCEPTION 'securityError';
    END IF;
    PERFORM
        consume_rate ('reports', 10, 60);
    IF p ->> 'target_type' NOT IN ('cat', 'rescuer', 'application', 'user') OR char_length(trim(p ->> 'reason'))
        NOT BETWEEN 3 AND 5000 THEN
        RAISE EXCEPTION 'validationError';
    END IF;
INSERT INTO reports (reporter_id, target_id, target_type, reason)
    VALUES (uid, nullif (p ->> 'target_id', '')::uuid, p ->> 'target_type', p ->> 'reason')
RETURNING
    id
INTO
    v_id;
    result = jsonb_build_object('id', v_id);
ELSIF op = 'moderate_tail' THEN
    IF role_name IS DISTINCT FROM 'admin' THEN
        RAISE EXCEPTION 'securityError';
    END IF;
    UPDATE
        checkins
    SET
        public = coalesce((p ->> 'approve')::boolean, FALSE)
        AND publication_requested,
        moderation_status = CASE WHEN coalesce((p ->> 'approve')::boolean, FALSE) THEN
            'approved'
        ELSE
            'rejected'
        END
    WHERE
        id = (p ->> 'id')::uuid;
ELSIF op = 'unpublish_tail' THEN
    IF NOT EXISTS (
        SELECT
            1
        FROM
            checkins k
            JOIN applications a ON a.id = k.application_id
        WHERE
            k.id = (p ->> 'id')::uuid
            AND (a.adopter_id = uid
                OR role_name = 'admin')) THEN
    RAISE EXCEPTION 'securityError';
END IF;
    UPDATE
        checkins
    SET
        public = FALSE,
        publication_requested = FALSE,
        moderation_status = 'private'
    WHERE
        id = (p ->> 'id')::uuid;
ELSIF op = 'resolve' THEN
    UPDATE
        reports
    SET
        resolved = TRUE
    WHERE
        id = (p ->> 'id')::uuid;
ELSIF op = 'set_settings' THEN
    d = s || (p -> 'settings');
    IF NOT media_quotas_valid (d) THEN
        RAISE EXCEPTION 'validationError';
    END IF;
    IF jsonb_typeof(d -> 'coming_soon') IS DISTINCT FROM 'boolean' THEN
        RAISE EXCEPTION 'required';
    END IF;
    IF (d ->> 'min_age_weeks')::int NOT BETWEEN 16 AND 52 OR (d ->> 'health_valid_days')::int NOT BETWEEN 1 AND 30 OR (d ->> 'recheck_days')::int NOT BETWEEN 1 AND 183 OR (d ->> 'application_cap')::int NOT BETWEEN 1 AND 10 OR (d ->> 'fee_cap')::numeric NOT BETWEEN 0 AND 5000 OR (d ->> 'waiting_days')::int NOT BETWEEN 1 AND 365 OR NOT (d ?& ARRAY['min_age_weeks', 'health_valid_days', 'recheck_days', 'application_cap', 'fee_cap', 'waiting_days', 'coming_soon']) THEN
        RAISE EXCEPTION 'required';
    END IF;
    UPDATE
        settings
    SET
        data = d;
ELSIF op = 'set_content' THEN
    IF p ->> 'key' NOT IN ('proof', 'uae', 'dubai', 'abu_dhabi', 'sharjah', 'ajman', 'ras_al_khaimah', 'fujairah', 'umm_al_quwain') OR length(coalesce(p ->> 'en', ''))<1 or length(coalesce(p->>'ar','')) < 1 THEN
        RAISE EXCEPTION 'required';
    END IF;
INSERT INTO content
    VALUES (p ->> 'key',
        LEFT (p ->> 'en', 20000),
        LEFT (p ->> 'ar', 20000), now())
ON CONFLICT (key)
    DO UPDATE SET
        en = excluded.en,
        ar = excluded.ar,
        updated_at = now();
ELSE
    RAISE EXCEPTION 'securityError';
END IF;
    RETURN result;
END
$$;



CREATE OR REPLACE FUNCTION public.agreement_downloadable (aid uuid)
    RETURNS boolean
    LANGUAGE plpgsql
    STABLE
    SECURITY DEFINER
    SET search_path = public
    AS $$
BEGIN
    IF NOT can_access_app (aid) THEN
        RAISE EXCEPTION 'securityError';
    END IF;
    IF NOT EXISTS (
        SELECT
            1
        FROM
            agreements
        WHERE
            application_id = aid
            AND voided_at IS NULL) THEN
    RAISE EXCEPTION 'agreementInactive';
END IF;
    RETURN TRUE;
END
$$;

DROP POLICY agreement_participants ON storage.objects;

CREATE POLICY agreement_participants ON storage.objects
    FOR SELECT TO authenticated
    USING (bucket_id = 'agreements'
        AND EXISTS (
            SELECT
                1
            FROM
                public.agreements g
            WHERE
                g.document_path = name
                AND g.voided_at IS NULL
                AND public.can_access_app (g.application_id)));

REVOKE ALL ON FUNCTION public.agreement_downloadable (uuid) FROM PUBLIC, anon, authenticated;

GRANT EXECUTE ON FUNCTION public.agreement_downloadable (uuid) TO authenticated, service_role;



CREATE OR REPLACE FUNCTION public.browse_cats ()
    RETURNS jsonb
    LANGUAGE sql
    STABLE
    SECURITY DEFINER
    SET search_path = public
    AS $$
    SELECT
        jsonb_build_object('cats', coalesce((
                SELECT
                    jsonb_agg(cat_projection (c.id, FALSE)
                ORDER BY c.published_at DESC)
                FROM cats c
                WHERE
                    c.status IN ('available', 'reserved', 'coming_soon')
                    AND publicly_visible (c.id)), '[]'), 'rescuers', coalesce((
                SELECT
                    jsonb_agg(jsonb_build_object('id', r.id, 'name', r.name, 'name_ar', r.name_ar, 'kind', r.kind, 'emirates', r.emirates, 'instagram', r.instagram, 'website', r.website, 'status', r.status, 'whatsapp_public', r.whatsapp_public, 'whatsapp', ''))
                FROM rescuers r
                WHERE
                    r.status = 'approved'
                    AND EXISTS (
                        SELECT
                            1
                        FROM profiles
                        WHERE
                            id = r.id
                            AND deleted_at IS NULL)), '[]'), 'settings', (
                    SELECT
                        data
                    FROM settings), 'content', coalesce((
                    SELECT
                        jsonb_object_agg(key, jsonb_build_object('en', en, 'ar', ar))
                FROM content), '{}'))
$$;



-- Public listings expose the contact opt-in only. Even a direct REST table read
-- requires this authenticated, opt-in lookup to receive the phone number.
REVOKE SELECT ON public.rescuers FROM PUBLIC, anon, authenticated;

REVOKE SELECT (whatsapp) ON public.rescuers FROM PUBLIC, anon, authenticated;

GRANT SELECT (id, name, name_ar, kind, emirates, instagram, website, clinic, whatsapp_public, status, approved_by, approved_at, created_at) ON public.rescuers TO authenticated;

CREATE OR REPLACE FUNCTION public.qitta_rescuer_contact (rid uuid)
    RETURNS jsonb
    LANGUAGE plpgsql
    STABLE
    SECURITY DEFINER
    SET search_path = public
    AS $$
DECLARE
    phone text;
BEGIN
    IF NOT EXISTS (
        SELECT
            1
        FROM
            profiles
        WHERE
            id = auth.uid ()
            AND deleted_at IS NULL) THEN
    RAISE EXCEPTION 'securityError';
END IF;
    SELECT
        whatsapp
    INTO
        phone
    FROM
        rescuers r
        JOIN profiles p ON p.id = r.id
    WHERE
        r.id = rid
        AND r.status = 'approved'
        AND r.whatsapp_public
        AND p.deleted_at IS NULL
        AND r.whatsapp ~ '^\+9715\d{8}$';
    IF phone IS NULL THEN
        RAISE EXCEPTION 'contactUnavailable';
    END IF;
    RETURN jsonb_build_object('whatsapp', phone);
END
$$;



CREATE OR REPLACE FUNCTION public.consume_media_rate (actor_id uuid)
    RETURNS void
    LANGUAGE plpgsql
    SECURITY DEFINER
    SET search_path = public
    AS $$
DECLARE
    previous_sub text = current_setting('request.jwt.claim.sub', TRUE);
    quotas jsonb;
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
    SELECT
        data
    INTO
        quotas
    FROM
        settings;
    PERFORM
        consume_rate ('media_hour', (quotas ->> 'media_hour_limit')::integer, 60);
    PERFORM
        consume_rate ('media_day', (quotas ->> 'media_day_limit')::integer, 1440);
    PERFORM
        set_config('request.jwt.claim.sub', coalesce(previous_sub, ''), TRUE);
END
$$;



REVOKE ALL ON FUNCTION public.media_quotas_valid (jsonb), public.chat_accepts_messages (text), public.maintenance_reminders_page (uuid, integer), public.qitta_rescuer_contact (uuid) FROM PUBLIC, anon, authenticated;

GRANT EXECUTE ON FUNCTION public.media_quotas_valid (jsonb), public.maintenance_reminders_page (uuid, integer) TO service_role;

GRANT EXECUTE ON FUNCTION public.qitta_rescuer_contact (uuid) TO authenticated;

COMMIT;

