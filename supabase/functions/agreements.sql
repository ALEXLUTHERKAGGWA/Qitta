CREATE OR REPLACE FUNCTION public.immutable_agreement_version ()
    RETURNS TRIGGER
    LANGUAGE plpgsql
    AS $$
BEGIN
    RAISE EXCEPTION 'Immutable agreement version';
END
$$;

CREATE TRIGGER immutable_terms
    BEFORE UPDATE OR DELETE ON public.agreement_versions FOR EACH ROW
    EXECUTE FUNCTION public.immutable_agreement_version ();

CREATE OR REPLACE FUNCTION public.qitta_agreement_terms ()
    RETURNS jsonb
    LANGUAGE sql
    STABLE
    SECURITY DEFINER
    SET search_path = public
    AS $$
    SELECT
        jsonb_build_object('version', version, 'en', en, 'ar', ar)
    FROM
        agreement_versions
    ORDER BY
        version DESC
    LIMIT 1
$$;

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
    INSERT INTO agreements (application_id, typed_name, consent, locale, version, clauses, cat_snapshot, spay_by, rescuer_snapshot, fee_snapshot)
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
                            id = ANY (bond_ids (c.id))));
    INSERT INTO email_outbox (recipient_id, kind, entity_id)
    VALUES
        (a.adopter_id, 'agreement', aid),
        (c.rescuer_id, 'agreement', aid);
    RETURN jsonb_build_object('id', aid);
END
$$;

