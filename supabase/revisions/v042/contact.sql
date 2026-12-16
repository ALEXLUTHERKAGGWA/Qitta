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

