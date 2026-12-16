CREATE OR REPLACE FUNCTION public.enrich_outbox ()
    RETURNS TRIGGER
    LANGUAGE plpgsql
    SECURITY DEFINER
    SET search_path = public
    AS $$
DECLARE
    a applications;
    c cats;
    r rescuers;
    cid uuid;
BEGIN
    IF NEW.kind IN ('application', 'application_received', 'status', 'meeting', 'agreement', 'agreement_confirmation', 'reminder', 'unread_chat') THEN
        SELECT
            *
        INTO
            a
        FROM
            applications
        WHERE
            id = NEW.entity_id;
    END IF;
    cid = coalesce(a.cat_id, nullif (NEW.payload ->> 'cat_id', '')::uuid);
    IF NEW.kind IN ('listing_live', 'health_update', 'health_reminder') THEN
        cid = NEW.entity_id;
    END IF;
    SELECT
        *
    INTO
        c
    FROM
        cats
    WHERE
        id = cid;
    NEW.payload = coalesce(NEW.payload, '{}') || jsonb_strip_nulls (jsonb_build_object('cat_id', cid, 'cat_name', c.data ->> 'name', 'cat_name_ar', c.data ->> 'name_ar', 'application_id', a.id, 'status', a.status, 'note', a.note, 'at', a.scheduled_at, 'meeting_kind', a.meeting_kind));
    IF NEW.kind IN ('health_update','health_reminder') AND NOT (NEW.payload ? 'failing_items') THEN
        NEW.payload = NEW.payload || jsonb_build_object('failing_items', CASE WHEN NEW.kind = 'health_update' THEN
                to_jsonb (health_errors (cid, FALSE))
            ELSE
                '["vaccines","check"]'::jsonb
            END);
    END IF;
    IF NEW.kind = 'rescuer_review' THEN
        SELECT
            *
        INTO
            r
        FROM
            rescuers
        WHERE
            id = NEW.entity_id;
        NEW.payload = NEW.payload || jsonb_build_object('decision', r.status, 'rescuer_name', r.name, 'rescuer_name_ar', r.name_ar);
    END IF;
    PERFORM
        set_config('qitta.email_queued', 'true', TRUE);
    RETURN new;
END
$$;
