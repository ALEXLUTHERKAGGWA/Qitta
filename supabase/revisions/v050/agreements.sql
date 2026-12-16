CREATE OR REPLACE FUNCTION public.sign_adoption (p jsonb)
    RETURNS jsonb
    LANGUAGE plpgsql
    SECURITY DEFINER
    SET search_path = public
    AS $$
DECLARE
    aid uuid = (p ->> 'id')::uuid;
    a applications;
    c cats;
    terms jsonb;
    lang text = p ->> 'locale';
    cid uuid;
BEGIN
    SELECT
        *
    INTO
        a
    FROM
        applications
    WHERE
        id = aid;
    SELECT
        *
    INTO
        c
    FROM
        cats
    WHERE
        id = a.cat_id;
    IF a.adopter_id IS DISTINCT FROM auth.uid () THEN
        RAISE EXCEPTION 'securityError';
    END IF;
    PERFORM
        1
    FROM
        cats
    WHERE
        id = ANY (bond_ids (c.id))
    ORDER BY
        id
    FOR UPDATE;
    PERFORM
        1
    FROM
        applications
    WHERE
        id = aid
    FOR UPDATE;
    IF a.status != 'approved' OR length(trim(coalesce(p ->> 'name', ''))) < 2 OR NOT coalesce((p ->> 'consent')::boolean, FALSE) OR lang NOT IN ('en', 'ar') THEN
        RAISE EXCEPTION 'required';
    END IF;
    foreach cid IN ARRAY bond_ids (c.id)
    LOOP
        IF NOT cached_ready (cid) OR NOT EXISTS (
            SELECT
                1
            FROM
                cats
            WHERE
                id = cid AND status = 'reserved') THEN
            RAISE EXCEPTION 'agreementNotReady';
        END IF;
    END LOOP;
    terms = qitta_agreement_terms ();
    IF (p ->> 'version')::int IS DISTINCT FROM (terms ->> 'version')::int THEN
        RAISE EXCEPTION 'agreementChanged';
    END IF;
    INSERT INTO agreements (application_id, typed_name, consent, locale, version, clauses, cat_snapshot, spay_by, rescuer_snapshot, fee_snapshot, requires_rescuer_confirmation)
    VALUES
        (aid,
        LEFT (p ->> 'name', 150), TRUE, lang, (terms ->> 'version')::int, terms -> lang, (
            SELECT
                jsonb_agg(jsonb_build_object('id', x.id, 'name', x.data ->> 'name', 'name_ar', x.data ->> 'name_ar', 'dob', x.data ->> 'dob', 'microchip', h.data ->> 'microchip', 'fee', coalesce((x.data ->> 'fee')::numeric, 0), 'spay_by', h.data ->> 'spay_by')
            ORDER BY x.id)
            FROM
                cats x
                JOIN health_records h ON h.cat_id = x.id
            WHERE
                x.id = ANY (bond_ids (c.id))),
            (
                SELECT
                    min(nullif (h.data ->> 'spay_by', '')::date)
                FROM
                    health_records h
                WHERE
                    cat_id = ANY (bond_ids (c.id))
                    AND NOT (h.data ->> 'neutered')::boolean),
                (
                    SELECT
                        jsonb_build_object('id', r.id, 'name', r.name, 'name_ar', r.name_ar)
                    FROM
                        rescuers r
                    WHERE
                        r.id = c.rescuer_id), (
                        SELECT
                            sum(coalesce((data ->> 'fee')::numeric, 0))
                        FROM
                            cats
                        WHERE
                            id = ANY (bond_ids (c.id))), TRUE);
    INSERT INTO email_outbox (recipient_id, kind, entity_id)
    VALUES (c.rescuer_id, 'agreement_confirmation', aid);
    RETURN jsonb_build_object('id', aid);
END
$$;

CREATE OR REPLACE FUNCTION public.confirm_adoption(p jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
    aid uuid = (p ->> 'id')::uuid;
    actor uuid = auth.uid();
    signer text = trim(coalesce(p ->> 'name', ''));
    a applications;
    owner_id uuid;
BEGIN
    SELECT * INTO a FROM applications WHERE id = aid;
    SELECT rescuer_id INTO owner_id FROM cats WHERE id = a.cat_id;
    IF owner_id IS DISTINCT FROM actor OR a.adopter_id = actor
        OR NOT EXISTS (SELECT 1 FROM rescuers WHERE id = actor AND status = 'approved') THEN
        RAISE EXCEPTION 'securityError';
    END IF;
    IF a.status <> 'approved' OR char_length(signer) NOT BETWEEN 2 AND 150
        OR p -> 'consent' IS DISTINCT FROM 'true'::jsonb THEN
        RAISE EXCEPTION 'agreementNotReady';
    END IF;
    UPDATE agreements
    SET rescuer_typed_name = signer, rescuer_confirmed_at = now(), rescuer_confirmed_by = actor
    WHERE application_id = aid AND requires_rescuer_confirmation
        AND rescuer_confirmed_at IS NULL AND voided_at IS NULL AND ended_at IS NULL
        AND document_path IS NULL;
    IF NOT FOUND THEN RAISE EXCEPTION 'agreementNotReady'; END IF;
    INSERT INTO email_outbox(recipient_id, kind, entity_id)
    VALUES (a.adopter_id, 'agreement', aid), (actor, 'agreement', aid);
    RETURN jsonb_build_object('id', aid);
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
    IF EXISTS (SELECT 1 FROM agreements WHERE application_id = aid
        AND requires_rescuer_confirmation AND rescuer_confirmed_at IS NULL) THEN
        RAISE EXCEPTION 'agreementAwaitingRescuer';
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
                AND (NOT g.requires_rescuer_confirmation OR g.rescuer_confirmed_at IS NOT NULL)
                AND public.can_access_app (g.application_id)));
