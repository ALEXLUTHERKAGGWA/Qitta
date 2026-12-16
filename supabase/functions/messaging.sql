CREATE OR REPLACE FUNCTION public.unread_count (aid uuid, viewer uuid)
    RETURNS bigint
    LANGUAGE sql
    STABLE
    SECURITY DEFINER
    SET search_path = public
    AS $$
    SELECT
        count(*)
    FROM
        messages m
        JOIN applications a ON a.id = m.application_id
        JOIN cats c ON c.id = a.cat_id
    WHERE
        m.application_id = aid
        AND viewer IN (a.adopter_id, c.rescuer_id)
        AND m.sender_id != viewer
        AND m.message_no > coalesce((
            SELECT
                last_read_no
            FROM application_reads
            WHERE
                application_id = aid
                AND user_id = viewer), 0)
$$;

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
            AND a.status NOT IN ('declined', 'withdrawn', 'cancelled', 'returned')) THEN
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

CREATE OR REPLACE FUNCTION public.message_event ()
    RETURNS TRIGGER
    LANGUAGE plpgsql
    SECURITY DEFINER
    SET search_path = public
    AS $$
DECLARE
    recipient uuid;
BEGIN
    FOR recipient IN SELECT DISTINCT
        v
    FROM
        applications a
        JOIN cats c ON c.id = a.cat_id
        CROSS JOIN LATERAL unnest(ARRAY[a.adopter_id, c.rescuer_id]) v
WHERE
    a.id = NEW.application_id
        AND v != NEW.sender_id
    ORDER BY
        v LOOP
            PERFORM
                enqueue_unread_email (NEW.application_id, recipient);
        END LOOP;
    RETURN new;
END
$$;

CREATE TRIGGER unread_message
    AFTER INSERT ON public.messages FOR EACH ROW
    EXECUTE FUNCTION public.message_event ();

CREATE OR REPLACE FUNCTION public.mark_application_read (p jsonb)
    RETURNS jsonb
    LANGUAGE plpgsql
    SECURITY DEFINER
    SET search_path = public
    AS $$
DECLARE
    aid uuid = (p ->> 'id')::uuid;
    seq bigint = greatest (0, coalesce((p ->> 'through_no')::bigint, 0));
BEGIN
    IF NOT can_access_app (aid) THEN
        RAISE EXCEPTION 'securityError';
    END IF;
    SELECT
        least (seq, coalesce(max(message_no), 0))
    INTO
        seq
    FROM
        messages
    WHERE
        application_id = aid;
    INSERT INTO application_reads (application_id, user_id, last_read_no)
        VALUES (aid, auth.uid (), seq)
    ON CONFLICT (application_id, user_id)
        DO UPDATE SET
            last_read_no = greatest (application_reads.last_read_no, excluded.last_read_no);
    UPDATE
        email_outbox
    SET
        cancelled_at = now(),
        lease_until = NULL
    WHERE
        entity_id = aid
        AND recipient_id = auth.uid ()
        AND kind = 'unread_chat'
        AND sent_at IS NULL
        AND cancelled_at IS NULL
        AND coalesce((payload ->> 'through_no')::bigint, 0) <= seq;
    RETURN jsonb_build_object('id', aid);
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
                AND a.status NOT IN ('declined', 'withdrawn', 'cancelled', 'returned')
                AND unread_count (a.id, e.recipient_id) > 0)
$$;

CREATE OR REPLACE FUNCTION public.mark_email_delivered (task_id uuid)
    RETURNS void
    LANGUAGE plpgsql
    SECURITY DEFINER
    SET search_path = public
    AS $$
DECLARE
    task email_outbox;
BEGIN
    SELECT
        *
    INTO
        task
    FROM
        email_outbox
    WHERE
        id = task_id;
    IF NOT found THEN
        RETURN;
    END IF;
    IF task.kind = 'unread_chat' THEN
        PERFORM
            1
        FROM
            application_reads
        WHERE
            application_id = task.entity_id
            AND user_id = task.recipient_id
        FOR UPDATE;
    END IF;
    UPDATE
        email_outbox
    SET
        sent_at = now(),
        lease_until = NULL,
        last_error = NULL
    WHERE
        id = task_id;
    IF task.kind = 'unread_chat' THEN
        UPDATE
            application_reads
        SET
            last_delivered_at = now()
        WHERE
            application_id = task.entity_id
            AND user_id = task.recipient_id;
    END IF;
END
$$;

CREATE OR REPLACE FUNCTION public.queue_due_chats ()
    RETURNS void
    LANGUAGE plpgsql
    SECURITY DEFINER
    SET search_path = public
    AS $$
DECLARE
    r record;
BEGIN
    FOR r IN
    SELECT
        application_id,
        user_id
    FROM
        application_reads
    WHERE
        last_notice_at IS NULL
        OR last_notice_at < now() - interval '30 minutes'
    ORDER BY
        application_id,
        user_id LOOP
            PERFORM
                enqueue_unread_email (r.application_id, r.user_id);
        END LOOP;
END
$$;

