-- Use the existing (application_id,message_no) index. Closed and already-notified
-- threads are filtered without taking receipt locks; only due work reaches enqueue.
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
        a.status IN ('pending', 'reviewing', 'approved')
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

