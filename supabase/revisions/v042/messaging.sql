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

