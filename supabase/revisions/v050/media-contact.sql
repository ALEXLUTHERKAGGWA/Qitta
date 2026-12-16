CREATE OR REPLACE FUNCTION public.qitta_rescuer_contact (rid uuid)
    RETURNS jsonb
    LANGUAGE plpgsql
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
    PERFORM consume_rate('rescuer_contact_hour', 20, 60);
    PERFORM consume_rate('rescuer_contact_day', 60, 1440);
    RETURN jsonb_build_object('whatsapp', phone);
END
$$;
