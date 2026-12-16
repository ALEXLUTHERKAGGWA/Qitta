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

