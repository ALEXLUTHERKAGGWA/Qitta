BEGIN;
CREATE TABLE public.agreement_versions (
    version integer PRIMARY KEY,
    en jsonb NOT NULL,
    ar jsonb NOT NULL,
    created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE public.listing_updates (
    cat_id uuid PRIMARY KEY REFERENCES public.cats (id) ON DELETE CASCADE,
    revision uuid NOT NULL DEFAULT gen_random_uuid (),
    data jsonb NOT NULL,
    health jsonb NOT NULL,
    submitted_at timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE public.listing_updates ENABLE ROW LEVEL SECURITY;
CREATE POLICY proposals_read ON public.listing_updates
    FOR SELECT
    USING (is_admin ()
        OR EXISTS (
            SELECT
                1
            FROM
                public.cats
            WHERE
                id = cat_id
                AND rescuer_id = auth.uid ()));
GRANT SELECT ON public.listing_updates TO authenticated;
CREATE TABLE public.cat_health_cache (
    cat_id uuid PRIMARY KEY REFERENCES public.cats (id) ON DELETE CASCADE,
    errors text[] NOT NULL,
    publish_errors text[] NOT NULL,
    valid_until date,
    checked_on date NOT NULL
);
ALTER TABLE public.cat_health_cache ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.messages
    ADD COLUMN message_no bigint GENERATED ALWAYS AS IDENTITY;
CREATE UNIQUE INDEX messages_sequence ON public.messages (message_no);
CREATE INDEX messages_unread ON public.messages (application_id, message_no);
CREATE TABLE public.application_reads (
    application_id uuid REFERENCES public.applications (id) ON DELETE CASCADE,
    user_id uuid REFERENCES public.profiles (id) ON DELETE CASCADE,
    last_read_no bigint NOT NULL DEFAULT 0,
    notified_no bigint NOT NULL DEFAULT 0,
    last_notice_at timestamptz,
    last_delivered_at timestamptz,
    PRIMARY KEY (application_id, user_id)
);
ALTER TABLE public.application_reads ENABLE ROW LEVEL SECURITY;
CREATE POLICY receipts_read ON public.application_reads
    FOR SELECT
    USING (user_id = auth.uid ());
GRANT SELECT ON public.application_reads TO authenticated;
ALTER TABLE public.email_outbox
    ADD COLUMN dedupe_key text UNIQUE;
CREATE UNIQUE INDEX unread_pending_email ON public.email_outbox (recipient_id, entity_id)
WHERE
    kind = 'unread_chat' AND sent_at IS NULL AND cancelled_at IS NULL;
CREATE TABLE public.account_deletions (
    actor_id uuid PRIMARY KEY,
    requested_at timestamptz NOT NULL DEFAULT now(),
    completed_at timestamptz,
    last_error text
);
ALTER TABLE public.account_deletions ENABLE ROW LEVEL SECURITY;
CREATE TABLE public.storage_cleanup_jobs (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid (),
    bucket text NOT NULL,
    path text NOT NULL,
    created_at timestamptz NOT NULL DEFAULT now(),
    next_attempt_at timestamptz NOT NULL DEFAULT now(),
    attempts integer NOT NULL DEFAULT 0,
    last_error text,
    UNIQUE (bucket, path)
);
ALTER TABLE public.storage_cleanup_jobs ENABLE ROW LEVEL SECURITY;
CREATE INDEX cats_media_references ON public.cats USING gin (data);
CREATE INDEX proposed_media_references ON public.listing_updates USING gin (data);
UPDATE
    public.settings
SET
    data = jsonb_set(data, '{coming_soon}', 'false')
WHERE
    jsonb_typeof(data -> 'coming_soon') IS DISTINCT FROM 'boolean';
ALTER TABLE public.settings
    ADD CONSTRAINT boolean_coming_soon CHECK (jsonb_typeof(data -> 'coming_soon') IS NOT DISTINCT FROM 'boolean');
-- Generated from contracts/adoption-v2.json; regression tests check equality.
INSERT INTO public.agreement_versions (version, en, ar)
    VALUES (2, '["I will keep this cat indoors, with secure window screens and a fully netted balcony if used.", "I will never abandon this cat or release them outdoors.", "If I cannot keep this cat, or relocate without them, I will return them to the rescuer.", "I will keep rabies vaccinations and all boosters current and provide appropriate veterinary care.", "I will transfer the microchip and register the cat in my name with the relevant municipality.", "I will never declaw this cat.", "I agree to follow-up check-ins on day 3, week 2 and month 3.", "I will complete any vet-authorised spay / neuter exception by the date recorded below."]'::jsonb, '["سأبقي القطة داخل البيت مع شبك آمن للنوافذ وشرفة محمية بالكامل عند استخدامها.", "لن أتخلى عن القطة أو أطلقها في الخارج أبداً.", "إذا تعذّر علي الاحتفاظ بالقطة أو انتقلت دونها، سأعيدها إلى المنقذ.", "سأحافظ على لقاح السعار والجرعات المعززة وأوفر الرعاية البيطرية المناسبة.", "سأنقل تسجيل الشريحة وأسجل القطة باسمي لدى البلدية المختصة.", "لن أجري عملية نزع مخالب القطة أبداً.", "أوافق على المتابعة في اليوم الثالث والأسبوع الثاني والشهر الثالث.", "سأنجز التعقيم المسموح بتأجيله بيطرياً قبل الموعد المسجل أدناه."]'::jsonb);


CREATE OR REPLACE FUNCTION public.bond_ids (cid uuid)
    RETURNS uuid[]
    LANGUAGE sql
    STABLE
    SECURITY DEFINER
    SET search_path = public
    AS $$
    SELECT
        array_remove(ARRAY[c.id, nullif (c.data ->> 'bonded_id', '')::uuid], NULL)
    FROM
        cats c
    WHERE
        c.id = cid
$$;

CREATE OR REPLACE FUNCTION public.refresh_cat_health (cid uuid)
    RETURNS void
    LANGUAGE plpgsql
    SECURITY DEFINER
    SET search_path = public
    AS $$
DECLARE
    h jsonb;
    s jsonb;
BEGIN
    SELECT
        data
    INTO
        h
    FROM
        health_records
    WHERE
        cat_id = cid;
    IF h IS NULL THEN
        RETURN;
    END IF;
    SELECT
        data
    INTO
        s
    FROM
        settings;
    INSERT INTO cat_health_cache
    VALUES
        (cid, health_errors (cid, FALSE), health_errors (cid, TRUE), least (nullif (h ->> 'booster_due', '')::date,nullif(h->>'checked_at','')::date + (s ->> 'recheck_days')::integer, CASE WHEN NOT coalesce((h ->> 'neutered')::boolean, FALSE) THEN
                    nullif (h ->> 'spay_by', '')::date
                ELSE
                    'infinity'::date
                END),
            (now() at time zone 'Asia/Dubai')::date)
    ON CONFLICT (cat_id)
        DO UPDATE SET
            errors = excluded.errors,
            publish_errors = excluded.publish_errors,
            valid_until = excluded.valid_until,
            checked_on = excluded.checked_on;
END
$$;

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

CREATE TRIGGER health_cache_cat
    AFTER INSERT OR UPDATE OF data ON public.cats FOR EACH ROW
    EXECUTE FUNCTION public.refresh_health_trigger ();

CREATE TRIGGER health_cache_record
    AFTER INSERT OR UPDATE ON public.health_records FOR EACH ROW
    EXECUTE FUNCTION public.refresh_health_trigger ();

CREATE TRIGGER health_cache_media
    AFTER INSERT OR DELETE OR UPDATE ON public.media_assets FOR EACH ROW
    EXECUTE FUNCTION public.refresh_health_trigger ();

CREATE TRIGGER health_cache_settings
    AFTER UPDATE ON public.settings FOR EACH ROW
    EXECUTE FUNCTION public.refresh_health_trigger ();

CREATE OR REPLACE FUNCTION public.cached_ready (cid uuid)
    RETURNS boolean
    LANGUAGE sql
    STABLE
    SECURITY DEFINER
    SET search_path = public
    AS $$
    SELECT
        coalesce((
            SELECT
                cardinality(k.errors) = 0
            AND k.valid_until >= (now() at time zone 'Asia/Dubai')::date
        AND h.verified_at IS NOT NULL FROM cat_health_cache k
        JOIN health_records h ON h.cat_id = k.cat_id
        WHERE
            k.cat_id = cid), FALSE)
$$;

CREATE OR REPLACE FUNCTION public.publicly_visible (cid uuid)
    RETURNS boolean
    LANGUAGE sql
    STABLE
    SECURITY DEFINER
    SET search_path = public
    AS $$
    SELECT
        coalesce((
            SELECT
                EXISTS (
                    SELECT
                        1
                    FROM rescuers r
                    JOIN profiles p ON p.id = r.id
                    WHERE
                        r.id = c.rescuer_id
                        AND r.status = 'approved'
                        AND p.deleted_at IS NULL)
                AND (c.status = 'adopted'
                    OR (c.status IN ('available', 'reserved')
                    AND cached_ready (c.id))
                OR (c.status = 'coming_soon'
                    AND (
                        SELECT
                            (data ->> 'coming_soon')::boolean FROM settings)))
            AND (nullif (c.data ->> 'bonded_id', '') IS NULL
                OR EXISTS (
                    SELECT
                        1
                    FROM cats b
                WHERE
                    b.id = (c.data ->> 'bonded_id')::uuid
                AND b.data ->> 'bonded_id' = c.id::text
                AND b.rescuer_id = c.rescuer_id
                AND b.status = c.status
                AND (c.status IN ('adopted', 'coming_soon')
                    OR cached_ready (b.id))))
        FROM cats c
    WHERE
        c.id = cid), FALSE)
$$;

CREATE OR REPLACE FUNCTION public.cat_projection (cid uuid, private_health boolean DEFAULT FALSE)
    RETURNS jsonb
    LANGUAGE sql
    STABLE
    SECURITY DEFINER
    SET search_path = public
    AS $$
    SELECT
        c.data || jsonb_build_object('id', c.id, 'rescuer_id', c.rescuer_id, 'status', c.status, 'created_at', c.created_at, 'published_at', c.published_at, 'health', (
                CASE WHEN private_health THEN
                    h.data
                ELSE
                    h.data - 'microchip' - 'passport_path' - 'certificate_path'
                END) || jsonb_build_object('verified_at', h.verified_at)) || CASE WHEN private_health THEN
            jsonb_build_object('pending_update', (
                    SELECT
                        jsonb_build_object('revision', u.revision, 'data', u.data, 'health', u.health, 'submitted_at', u.submitted_at)
                    FROM listing_updates u
                    WHERE
                        u.cat_id = c.id))
        ELSE
            '{}'::jsonb
        END
    FROM
        cats c
        JOIN health_records h ON h.cat_id = c.id
    WHERE
        c.id = cid
$$;

CREATE OR REPLACE FUNCTION public.qitta_public_cat (cid uuid)
    RETURNS jsonb
    LANGUAGE sql
    STABLE
    SECURITY DEFINER
    SET search_path = public
    AS $$
    SELECT
        cat_projection (cid, FALSE)
    WHERE
        publicly_visible (cid)
$$;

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
                    jsonb_agg(jsonb_build_object('id', r.id, 'name', r.name, 'name_ar', r.name_ar, 'kind', r.kind, 'emirates', r.emirates, 'instagram', r.instagram, 'website', r.website, 'status', r.status, 'whatsapp_public', r.whatsapp_public, 'whatsapp', CASE WHEN r.whatsapp_public THEN
                                r.whatsapp
                            ELSE
                                ''
                            END))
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

CREATE OR REPLACE FUNCTION public.qitta_tails (page_size integer DEFAULT 6, before_at timestamptz DEFAULT NULL, before_id uuid DEFAULT NULL, cat_filter uuid DEFAULT NULL)
    RETURNS jsonb
    LANGUAGE sql
    STABLE
    SECURITY DEFINER
    SET search_path = public
    AS $$
    WITH page AS (
        SELECT
            k.id,
            k.body,
            k.photo,
            k.created_at,
            a.cat_id,
            c.data ->> 'name' cat_name,
            c.data ->> 'name_ar' cat_name_ar
        FROM
            checkins k
            JOIN applications a ON a.id = k.application_id
            JOIN cats c ON c.id = a.cat_id
        WHERE
            k.public
            AND k.publication_requested
            AND k.moderation_status = 'approved'
            AND a.status = 'completed'
            AND (cat_filter IS NULL
                OR a.cat_id = cat_filter)
            AND (before_at IS NULL
                OR (k.created_at,
                    k.id) < (before_at,
                    coalesce(before_id, 'ffffffff-ffff-ffff-ffff-ffffffffffff'::uuid)))
        ORDER BY
            k.created_at DESC,
            k.id DESC
        LIMIT least (greatest (page_size, 1), 20) + 1
),
visible AS (
    SELECT
        *
    FROM
        page
    ORDER BY
        created_at DESC,
        id DESC
    LIMIT least (greatest (page_size, 1), 20))
SELECT
    jsonb_build_object('happy_tails', coalesce((
            SELECT
                jsonb_agg(to_jsonb (v)
            ORDER BY created_at DESC, id DESC)
            FROM visible v), '[]'), 'has_more', (
        SELECT
            count(*) > least (greatest (page_size, 1), 20)
        FROM page))
$$;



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



CREATE OR REPLACE FUNCTION public.pause_pair (cid uuid)
    RETURNS void
    LANGUAGE plpgsql
    SECURITY DEFINER
    SET search_path = public
    AS $$
BEGIN
    PERFORM
        1
    FROM
        cats
    WHERE
        id = ANY (bond_ids (cid))
    ORDER BY
        id
    FOR UPDATE;
    UPDATE
        cats
    SET
        status = 'paused'
    WHERE
        id = ANY (bond_ids (cid))
        AND status != 'adopted';
END
$$;

CREATE OR REPLACE FUNCTION public.save_listing_update (p jsonb)
    RETURNS jsonb
    LANGUAGE plpgsql
    SECURITY DEFINER
    SET search_path = public
    AS $$
DECLARE
    uid uuid = auth.uid ();
    cid uuid;
    d jsonb;
    h jsonb;
    s jsonb;
    target cats;
    old_data jsonb;
    keep_live boolean = FALSE;
    pair uuid;
    body text;
    result jsonb;
    checked date = (now() at time zone 'Asia/Dubai')::date;
BEGIN
    SELECT
        data
    INTO
        s
    FROM
        settings;
    PERFORM
        consume_rate ('listings', 15, 60);
    IF NOT EXISTS (
        SELECT
            1
        FROM
            rescuers
        WHERE
            id = uid
            AND status = 'approved') THEN
    RAISE EXCEPTION 'securityError';
END IF;
    d = p -> 'cat';
    cid = (d ->> 'id')::uuid;
    h = (d -> 'health') - 'verified_at' - 'verified_by';
    d = (
        SELECT
            jsonb_object_agg(key, value)
        FROM
            jsonb_each(d)
        WHERE
            key = ANY (ARRAY['name', 'name_ar', 'dob', 'estimated', 'sex', 'colour', 'type', 'emirate', 'area', 'tags', 'story_en', 'story_ar', 'medical_en', 'medical_ar', 'fee', 'photos', 'video_url', 'bonded_id', 'ready_from']));
    IF EXISTS (
        SELECT
            1
        FROM
            cats
        WHERE
            id = cid
            AND rescuer_id != uid) THEN
    RAISE EXCEPTION 'securityError';
END IF;
    PERFORM
        1
    FROM
        media_assets
    WHERE
        owner_id = uid
        AND cat_id = cid
    ORDER BY
        path
    FOR UPDATE;
    PERFORM
        1
    FROM
        cats
    WHERE
        id = ANY (bond_ids (cid))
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
        id = cid
    FOR UPDATE;
    IF target.id IS NOT NULL THEN
        SELECT
            jsonb_object_agg(key, value)
        INTO
            old_data
        FROM
            jsonb_each(target.data)
        WHERE
            key = ANY (ARRAY['name', 'name_ar', 'dob', 'estimated', 'sex', 'colour', 'type', 'emirate', 'area', 'tags', 'story_en', 'story_ar', 'medical_en', 'medical_ar', 'fee', 'photos', 'video_url', 'bonded_id', 'ready_from']);
        keep_live = target.status IN ('available', 'reserved')
            AND EXISTS (
                SELECT
                    1
                FROM
                    health_records hr
                WHERE
                    hr.cat_id = cid
                    AND hr.verified_at IS NOT NULL
                    AND hr.data = h)
            AND (old_data - ARRAY['name', 'name_ar', 'story_en', 'story_ar']) = (d - ARRAY['name', 'name_ar', 'story_en', 'story_ar'])
            AND NOT ((coalesce(d ->> 'name', '') || ' ' || coalesce(d ->> 'name_ar', '') || ' ' || coalesce(d ->> 'story_en', '') || ' ' || coalesce(d ->> 'story_ar', '')) ~* '(for\s+sale|breeder|deposit|للبيع|عربون)');
        IF target.status = 'adopted' THEN
            RAISE EXCEPTION 'listingUnavailable';
        END IF;
        IF target.status IN ('available', 'reserved') AND NOT keep_live AND EXISTS (
            SELECT
                1
            FROM
                health_records
            WHERE
                cat_id = cid AND verified_at IS NOT NULL) AND (old_data - ARRAY['name', 'name_ar', 'story_en', 'story_ar', 'bonded_id']) = (d - ARRAY['name', 'name_ar', 'story_en', 'story_ar', 'bonded_id']) AND NOT ((coalesce(d ->> 'story_en', '') || ' ' || coalesce(d ->> 'story_ar', ''))~*'(for\s+sale|breeder|deposit|للبيع|عربون)') and coalesce(old_data->>'bonded_id','') = coalesce(d ->> 'bonded_id', '') THEN
            INSERT INTO listing_updates (cat_id, data, health)
                VALUES (cid, d, h)
            ON CONFLICT (cat_id)
                DO UPDATE SET
                    data = excluded.data, health = excluded.health, revision = gen_random_uuid (), submitted_at = now();
            INSERT INTO email_outbox (recipient_id, kind, entity_id, payload)
            SELECT
                id,
                'admin_listing',
                cid,
                jsonb_build_object('name', d ->> 'name')
            FROM
                profiles
            WHERE
                ROLE = 'admin'
                AND deleted_at IS NULL;
            RETURN jsonb_build_object('id', cid);
        END IF;
        IF target.status = 'reserved' AND NOT keep_live THEN
            RAISE EXCEPTION 'reservedEditConflict';
        END IF;
    END IF;
    IF length(coalesce(d ->> 'name', ''))<1 or(length(coalesce(d->>'story_en','')) < 1 AND length(coalesce(d ->> 'story_ar', ''))<1) or d->>'emirate' not in ('dubai','abu_dhabi','sharjah','ajman','ras_al_khaimah','fujairah','umm_al_quwain') or length(coalesce(d->>'area','')) > 100 THEN
        RAISE EXCEPTION 'required';
    END IF;
    IF jsonb_array_length(coalesce(d -> 'photos', '[]')) > 8 OR coalesce((d ->> 'fee')::numeric, 0)
        NOT BETWEEN 0 AND (s ->> 'fee_cap')::numeric THEN
        RAISE EXCEPTION 'fee';
    END IF;
    IF EXISTS (
        SELECT
            1
        FROM
            jsonb_array_elements(coalesce(d -> 'photos', '[]')) f
        WHERE
            NOT valid_cat_media_url (f ->> 'url', uid, cid, FALSE)
            OR (coalesce(f ->> 'alt_en', '')=''
                    AND coalesce(f ->> 'alt_ar', '')='')) THEN
                RAISE EXCEPTION 'photos';
END IF;
    IF nullif (d ->> 'video_url', '') IS NOT NULL AND NOT valid_cat_media_url (d ->> 'video_url', uid, cid, TRUE) THEN
        RAISE EXCEPTION 'photos';
    END IF;
    foreach body IN ARRAY ARRAY[h ->> 'passport_path', h ->> 'certificate_path'] LOOP
        IF coalesce(body, '')!='' AND body NOT LIKE uid::text || '/' || cid::text || '/%' THEN
            RAISE EXCEPTION 'documents';
        END IF;
    END LOOP;
    pair = nullif (d ->> 'bonded_id', '')::uuid;
    IF EXISTS (
        SELECT
            1
        FROM
            cats old
            JOIN applications a ON (a.cat_id = OLD.id
                    OR a.cat_id = nullif (OLD.data ->> 'bonded_id', '')::uuid) where old.id=cid and a.status in ('approved','completed') and coalesce(old.data->>'bonded_id','') IS DISTINCT FROM coalesce(d ->> 'bonded_id', '')) THEN
                RAISE EXCEPTION 'securityError';
END IF;
    IF NOT keep_live AND pair IS NOT NULL AND (pair = cid OR NOT EXISTS (
        SELECT
            1
        FROM
            cats
        WHERE
            id = pair AND rescuer_id = uid AND status NOT IN ('reserved', 'adopted') AND (nullif (data ->> 'bonded_id', '') IS NULL OR data ->> 'bonded_id' = cid::text))) THEN
        RAISE EXCEPTION 'securityError';
    END IF;
    IF keep_live THEN
        UPDATE
            cats
        SET
            data = d
        WHERE
            id = cid;
        UPDATE
            listing_updates
        SET
            data = data || jsonb_build_object('name', d -> 'name', 'name_ar', d -> 'name_ar', 'story_en', d -> 'story_en', 'story_ar', d -> 'story_ar'),
            revision = gen_random_uuid ()
        WHERE
            cat_id = cid;
    ELSE
        DELETE FROM listing_updates WHERE cat_id=cid;
        PERFORM
            pause_pair (cid);
        IF pair IS NOT NULL THEN
            PERFORM
                pause_pair (pair);
        END IF;
        -- Remove old reciprocal bond, then atomically establish the new one.
        UPDATE
            cats
        SET
            data = data - 'bonded_id',
            status = CASE WHEN status = 'available' THEN
                'paused'::cat_status
            ELSE
                status
            END
        WHERE
            rescuer_id = uid
            AND data ->> 'bonded_id' = cid::text
            AND id IS DISTINCT FROM pair;
        INSERT INTO cats (id, rescuer_id, status, data)
            VALUES (cid, uid, 'draft', d)
        ON CONFLICT (id)
            DO UPDATE SET
                data = excluded.data,
                status = 'draft';
        INSERT INTO health_records
            VALUES (cid, h, NULL, NULL)
        ON CONFLICT (cat_id)
            DO UPDATE SET
                data = excluded.data,
                verified_at = NULL,
                verified_by = NULL;
        IF pair IS NOT NULL THEN
            UPDATE
                cats
            SET
                data = jsonb_set(data, '{bonded_id}', to_jsonb (cid::text))
            WHERE
                id = pair;
        END IF;
        IF coalesce((p ->> 'review')::boolean, FALSE) THEN
            IF cardinality(health_errors (cid, TRUE)) > 0 AND NOT ((s ->> 'coming_soon')::boolean AND nullif (d ->> 'ready_from', '') IS NOT NULL AND (d ->> 'ready_from')::date >= checked AND jsonb_array_length(d -> 'photos') BETWEEN 3 AND 8) THEN
                RAISE EXCEPTION 'gateFailed';
            END IF;
            UPDATE
                cats
            SET
                status = 'in_review'
            WHERE
                id = cid;
        END IF;
    END IF;
    IF (coalesce(d ->> 'name', '') || ' ' || coalesce(d ->> 'name_ar', '') || ' ' || coalesce(d ->> 'story_en', '') || ' ' || coalesce(d ->> 'story_ar', '')) ~* '(for\s+sale|breeder|deposit|للبيع|عربون)' THEN
        INSERT INTO reports (reporter_id, target_id, target_type, reason)
            VALUES (uid, cid, 'cat', 'Auto flag');
    END IF;
    result = jsonb_build_object('id', cid);
    RETURN result;
END
$$;

CREATE OR REPLACE FUNCTION public.publish_pair (p jsonb, soon boolean DEFAULT FALSE)
    RETURNS jsonb
    LANGUAGE plpgsql
    SECURITY DEFINER
    SET search_path = public
    AS $$
DECLARE
    ids uuid[] = bond_ids ((p ->> 'id')::uuid);
    cid uuid;
    c cats;
    u listing_updates;
    h jsonb;
    errs text[];
    target_status cat_status;
    today date = (now() at time zone 'Asia/Dubai')::date;
BEGIN
    IF NOT is_admin () THEN
        RAISE EXCEPTION 'securityError';
    END IF;
    IF soon AND NOT (
        SELECT
            (data ->> 'coming_soon')::boolean
    FROM
        settings) THEN
        RAISE EXCEPTION 'reservationOnly';
    END IF;
    IF NOT coalesce((p ->> 'reviewed')::boolean, FALSE) THEN
        RAISE EXCEPTION 'required';
    END IF;
    IF ids IS NULL THEN
        RAISE EXCEPTION 'listingUnavailable';
    END IF;
    IF EXISTS (
        SELECT
            1
        FROM
            cats a
        WHERE
            a.id = cid
            AND nullif (a.data ->> 'bonded_id', '') IS NOT NULL
            AND NOT EXISTS (
                SELECT
                    1
                FROM
                    cats b
                WHERE
                    b.id = (a.data ->> 'bonded_id')::uuid
                    AND b.rescuer_id = a.rescuer_id
                    AND b.data ->> 'bonded_id' = a.id::text)) THEN
        RAISE EXCEPTION 'pairUnavailable';
END IF;
    PERFORM
        1
    FROM
        cats
    WHERE
        id = ANY (ids)
    ORDER BY
        id
    FOR UPDATE;
    foreach cid IN ARRAY ids LOOP
        SELECT
            *
        INTO
            c
        FROM
            cats
        WHERE
            id = cid;
        SELECT
            *
        INTO
            u
        FROM
            listing_updates
        WHERE
            cat_id = cid
        FOR UPDATE;
        IF c.status = 'adopted' OR NOT EXISTS (
            SELECT
                1
            FROM
                rescuers
            WHERE
                id = c.rescuer_id AND status = 'approved') THEN
            RAISE EXCEPTION 'listingUnavailable';
        END IF;
        IF nullif (c.data ->> 'bonded_id', '') IS NOT NULL AND NOT EXISTS (
            SELECT
                1
            FROM
                cats b
            WHERE
                b.id = (c.data ->> 'bonded_id')::uuid AND b.rescuer_id = c.rescuer_id AND b.data ->> 'bonded_id' = c.id::text) THEN
            RAISE EXCEPTION 'pairUnavailable';
        END IF;
        IF u.cat_id IS NOT NULL THEN
            IF (p -> 'revisions' ->> cid::text) IS DISTINCT FROM u.revision::text THEN
                RAISE EXCEPTION 'updateConflict';
            END IF;
            UPDATE
                cats
            SET
                data = u.data
            WHERE
                id = cid;
            UPDATE
                health_records
            SET
                data = u.health,
                verified_at = NULL,
                verified_by = NULL
            WHERE
                cat_id = cid;
        END IF;
        SELECT
            data
        INTO
            h
        FROM
            health_records
        WHERE
            cat_id = cid;
        IF soon THEN
            IF nullif (c.data ->> 'ready_from', '') IS NULL OR (c.data ->> 'ready_from')::date < today OR jsonb_array_length(c.data -> 'photos')
            NOT BETWEEN 3 AND 8 THEN
                RAISE EXCEPTION 'required';
            END IF;
        ELSE
            errs = health_errors (cid, NOT (c.status IN ('available', 'reserved')
                    AND u.cat_id IS NULL));
            IF cardinality(errs) > 0 THEN
                RAISE EXCEPTION
                    USING message = 'healthGate', detail = to_jsonb (errs)::text;
                END IF;
                IF NOT EXISTS (
                    SELECT
                        1
                    FROM
                        storage.objects
                    WHERE
                        bucket_id = 'vet-documents'
                        AND name = h ->> 'passport_path')
                    OR NOT EXISTS (
                        SELECT
                            1
                        FROM
                            storage.objects
                        WHERE
                            bucket_id = 'vet-documents'
                            AND name = h ->> 'certificate_path') THEN
                    RAISE EXCEPTION 'documents';
            END IF;
            UPDATE
                health_records
            SET
                verified_at = now(),
                verified_by = auth.uid ()
            WHERE
                cat_id = cid;
        END IF;
    END LOOP;
    target_status = CASE WHEN soon THEN
        'coming_soon'::cat_status
    WHEN EXISTS (
        SELECT
            1
        FROM
            applications
        WHERE
            cat_id = ANY (ids)
            AND status = 'approved') THEN
        'reserved'::cat_status
    ELSE
        'available'::cat_status
    END;
    UPDATE
        cats
    SET
        status = target_status,
        published_at = coalesce(published_at, now())
    WHERE
        id = ANY (ids);
    DELETE FROM listing_updates
    WHERE cat_id = ANY (ids);
INSERT INTO email_outbox (recipient_id, kind, entity_id)
SELECT
    rescuer_id,
    'listing_live',
    id
FROM
    cats
WHERE
    id = ANY (ids);
    RETURN jsonb_build_object('id', p ->> 'id');
END
$$;

CREATE OR REPLACE FUNCTION public.review_rescuer (p jsonb)
    RETURNS jsonb
    LANGUAGE plpgsql
    SECURITY DEFINER
    SET search_path = public
    AS $$
DECLARE
    rid uuid = (p ->> 'id')::uuid;
    ok boolean = (p ->> 'approve')::boolean;
    ROW record;
BEGIN
    IF NOT is_admin () THEN
        RAISE EXCEPTION 'securityError';
    END IF;
    PERFORM
        1
    FROM
        profiles
    WHERE
        id = rid
    FOR UPDATE;
    PERFORM
        1
    FROM
        cats
    WHERE
        rescuer_id = rid
    ORDER BY
        id
    FOR UPDATE;
    UPDATE
        rescuers
    SET
        status = CASE WHEN ok THEN
            'approved'
        ELSE
            'rejected'
        END,
        approved_by = auth.uid (),
        approved_at = now()
    WHERE
        id = rid;
    UPDATE
        profiles
    SET
        ROLE = CASE WHEN ok THEN
            'rescuer'::app_role
        ELSE
            'adopter'::app_role
        END
    WHERE
        id = rid
        AND ROLE != 'admin';
    IF NOT ok THEN
        UPDATE
            cats
        SET
            status = 'paused'
        WHERE
            rescuer_id = rid
            AND status != 'adopted';
        FOR ROW IN
        SELECT
            a.id
        FROM
            applications a
            JOIN cats c ON c.id = a.cat_id
        WHERE
            c.rescuer_id = rid
            AND a.status IN ('pending', 'reviewing', 'approved')
        ORDER BY
            a.id
        FOR UPDATE
            OF a LOOP
                UPDATE
                    agreements
                SET
                    voided_at = now(),
                    void_reason = 'Rescuer approval withdrawn'
                WHERE
                    application_id = row.id
                    AND voided_at IS NULL;
                UPDATE
                    applications
                SET
                    status = 'cancelled',
                    closed_at = now(),
                    updated_at = now(),
                    note = CASE WHEN (
                        SELECT
                            locale
                        FROM
                            profiles
                        WHERE
                            id = adopter_id) = 'ar' THEN
                        'تم إيقاف المنقذ مؤقتاً. أُغلق طلبك ويمكنك التقديم لقط آخر.'
                    ELSE
                        'This rescuer is no longer approved. Your application is closed and you can apply for another cat.'
                    END
                WHERE
                    id = row.id;
                UPDATE
                    reminders
                SET
                    done_at = now()
                WHERE
                    application_id = row.id
                    AND done_at IS NULL;
                UPDATE
                    email_outbox
                SET
                    cancelled_at = now()
                WHERE
                    entity_id = row.id
                    AND kind = 'agreement'
                    AND sent_at IS NULL;
            END LOOP;
    END IF;
    INSERT INTO email_outbox (recipient_id, kind, entity_id)
        VALUES (rid, 'rescuer_review', rid);
    RETURN jsonb_build_object('id', rid);
END
$$;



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



CREATE OR REPLACE FUNCTION public.qitta_application (aid uuid)
    RETURNS jsonb
    LANGUAGE plpgsql
    STABLE
    SECURITY DEFINER
    SET search_path = public
    AS $$
DECLARE
    result jsonb;
BEGIN
    IF NOT can_access_app (aid) THEN
        RAISE EXCEPTION 'securityError';
    END IF;
    SELECT
        to_jsonb (a) || jsonb_build_object('last_message_no', coalesce((
                SELECT
                    max(message_no)
                FROM messages
                WHERE
                    application_id = aid), 0), 'unread_count', unread_count (aid, auth.uid ()), 'last_read_no', coalesce((
            SELECT
                last_read_no
            FROM application_reads
            WHERE
                application_id = aid
                AND user_id = auth.uid ()), 0), 'messages', (qitta_messages (aid) -> 'messages'), 'has_older_messages', (qitta_messages (aid) -> 'has_older_messages'), 'agreement', (
    SELECT
        jsonb_build_object('id', g.id, 'name', g.typed_name, 'at', g.signed_at, 'version', g.version, 'clauses', g.clauses, 'cats', g.cat_snapshot, 'spay_by', g.spay_by, 'voided_at', g.voided_at, 'ended_at', g.ended_at, 'rescuer', g.rescuer_snapshot, 'fee', g.fee_snapshot)
    FROM agreements g
    WHERE
        g.application_id = a.id))
    INTO
        result
    FROM
        applications a
    WHERE
        a.id = aid;
    RETURN jsonb_build_object('application', result, 'cats', (
            SELECT
                jsonb_agg(cat_projection (c.id, c.rescuer_id = auth.uid ()
                OR is_admin ()))
    FROM cats c
    WHERE
        c.id = (result ->> 'cat_id')::uuid
        OR c.id = nullif ((
            SELECT
                data ->> 'bonded_id'
            FROM cats
            WHERE
                id = (result ->> 'cat_id')::uuid), '')::uuid),'cat_statuses',(select jsonb_agg(jsonb_build_object('id',c.id,'status',c.status)) from cats c join applications a on a.id=aid where c.id=a.cat_id or c.id=nullif((select data->>'bonded_id' from cats where id=a.cat_id),'')::uuid));
END
$$;

CREATE OR REPLACE FUNCTION public.qitta_workspace ()
    RETURNS jsonb
    LANGUAGE plpgsql
    STABLE
    SECURITY DEFINER
    SET search_path = public
    AS $$
DECLARE
    uid uuid = auth.uid ();
    result jsonb;
BEGIN
    IF uid IS NULL OR NOT EXISTS (
        SELECT
            1
        FROM
            profiles
        WHERE
            id = uid AND deleted_at IS NULL) THEN
        RAISE EXCEPTION 'securityError';
    END IF;
    result = browse_cats ();
    RETURN result || jsonb_build_object('cats', coalesce((
            SELECT
                jsonb_agg(item)
            FROM (
                SELECT
                    cat_projection (c.id, c.rescuer_id = uid
                        OR is_admin ()) item FROM cats c
            WHERE
                c.rescuer_id = uid
                OR is_admin ()
            OR EXISTS (
                SELECT
                    1
                FROM applications a
            WHERE
                a.adopter_id = uid
                AND (c.id = a.cat_id
                    OR c.id = nullif ((
                        SELECT
                            data ->> 'bonded_id'
                        FROM cats
                    WHERE
                        id = a.cat_id), '')::uuid))
    OR EXISTS (
        SELECT
            1
        FROM saved_cats sc
    WHERE
        sc.user_id = uid
        AND sc.cat_id = c.id
        AND qitta_public_cat (c.id) IS NOT NULL)
UNION ALL
SELECT
    item FROM jsonb_array_elements(result -> 'cats') item
WHERE
    NOT EXISTS (
        SELECT
            1
        FROM cats c
    WHERE
        c.id = (item ->> 'id')::uuid
        AND (c.rescuer_id = uid
            OR is_admin ()
        OR EXISTS (
            SELECT
                1
            FROM applications a
        WHERE
            a.adopter_id = uid
            AND (c.id = a.cat_id
                OR c.id = nullif ((
                    SELECT
                        data ->> 'bonded_id'
                    FROM cats
                WHERE
                    id = a.cat_id), '')::uuid))
    OR EXISTS (
        SELECT
            1
        FROM saved_cats sc
    WHERE
        sc.user_id = uid
        AND sc.cat_id = c.id)))) q), '[]'), 'rescuers', coalesce((
    SELECT
        jsonb_agg(item)
    FROM (
        SELECT
            to_jsonb (r) item FROM rescuers r
    WHERE
        r.id = uid
        OR is_admin ()
UNION ALL
SELECT
    item FROM jsonb_array_elements(result -> 'rescuers') item
WHERE (item ->> 'id')::uuid != uid
AND NOT is_admin ()) q), '[]'), 'profile', (
    SELECT
        data
    FROM adopter_profiles
WHERE
    id = uid), 'apps', coalesce((
    SELECT
        jsonb_agg(to_jsonb (a) || jsonb_build_object('unread_count', unread_count (a.id, uid), 'last_read_no', coalesce((
                SELECT
                    last_read_no
                FROM application_reads
            WHERE
                application_id = a.id
                AND user_id = uid), 0), 'last_message_no', coalesce((
        SELECT
            max(message_no)
        FROM messages
    WHERE
        application_id = a.id), 0), 'messages', '[]'::jsonb, 'agreement', (
    SELECT
        jsonb_build_object('id', g.id, 'voided_at', g.voided_at, 'ended_at', g.ended_at, 'name', g.typed_name, 'at', g.signed_at, 'version', g.version, 'clauses', g.clauses, 'cats', g.cat_snapshot, 'spay_by', g.spay_by, 'rescuer', g.rescuer_snapshot, 'fee', g.fee_snapshot)
    FROM agreements g
WHERE
    g.application_id = a.id)))
FROM applications a
WHERE
    can_access_app (a.id)), '[]'), 'saved', coalesce((
    SELECT
        jsonb_agg(cat_id)
    FROM saved_cats
WHERE
    user_id = uid), '[]'), 'reports', coalesce((
    SELECT
        jsonb_agg(to_jsonb (r))
    FROM reports r
WHERE
    is_admin ()), '[]'), 'audit', coalesce((
    SELECT
        jsonb_agg(jsonb_build_object('at', q.created_at, 'action', q.action, 'actor', q.actor))
    FROM (
        SELECT
            *
        FROM audit_log
    WHERE
        is_admin ()
ORDER BY id DESC LIMIT 100) q), '[]'), 'checkins', coalesce((
    SELECT
        jsonb_agg(to_jsonb (k))
    FROM checkins k
WHERE
    can_access_app (k.application_id)), '[]'), 'reminders', coalesce((
    SELECT
        jsonb_agg(to_jsonb (r))
    FROM reminders r
WHERE
    r.recipient_id = uid
        AND r.done_at IS NULL), '[]'));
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
        IF app.status IN ('declined', 'withdrawn', 'cancelled', 'returned') THEN
            RAISE EXCEPTION 'listingUnavailable';
        END IF;
        body = trim(p ->> 'text');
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
        body = p ->> 'body';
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
    PERFORM
        consume_rate ('reports', 10, 60);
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
    d = p -> 'settings';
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



CREATE OR REPLACE FUNCTION public.action_delta (p jsonb, result jsonb)
    RETURNS jsonb
    LANGUAGE plpgsql
    STABLE
    SECURITY DEFINER
    SET search_path = public
    AS $$
DECLARE
    op text = p ->> 'action';
    uid uuid = auth.uid ();
    aid uuid;
    cid uuid;
    patch jsonb = '{}';
    ids uuid[];
BEGIN
    IF op IN ('apply', 'message', 'change_application', 'withdraw', 'schedule', 'share_contact', 'agreement', 'handover', 'cancel_adoption', 'return_cat', 'mark_read') THEN
        aid = coalesce(nullif (result ->> 'id', '')::uuid,nullif(p->>'id','')::uuid);
        SELECT cat_id INTO cid FROM applications WHERE id=aid;
        ids=bond_ids(cid);
        patch = jsonb_build_object('apps', jsonb_build_array(qitta_application (aid) -> 'application'), 'cats', qitta_application (aid) -> 'cats', 'app_statuses', coalesce((
                SELECT
                    jsonb_agg(jsonb_build_object('id', a.id, 'status', a.status, 'note', a.note))
                FROM applications a
                WHERE
                    can_access_app (a.id)
                    AND a.cat_id = ANY (ids)), '[]'));
    END IF;
    IF op IN ('save_listing', 'publish', 'pause_listing', 'coming_soon') THEN
        cid = coalesce(nullif (result ->> 'id', '')::uuid,nullif(p->>'id','')::uuid);
        ids = bond_ids (cid);
        patch = patch || jsonb_build_object('cats', coalesce((
                SELECT
                    jsonb_agg(cat_projection (c.id, TRUE))
                FROM cats c
                WHERE
                    c.id = ANY (ids)), '[]'));
    END IF;
    IF op = 'save_profile' THEN
        patch = patch || jsonb_build_object('profile', (
                SELECT
                    data
                FROM adopter_profiles
                WHERE
                    id = uid));
    END IF;
    IF op = 'save_cat' THEN
        patch = patch || jsonb_build_object('saved', coalesce((
                SELECT
                    jsonb_agg(cat_id)
                FROM saved_cats
                WHERE
                    user_id = uid), '[]'));
    END IF;
    IF op IN ('save_rescuer', 'approve_rescuer') THEN
        patch = patch || jsonb_build_object('rescuers', coalesce((
                SELECT
                    jsonb_agg(to_jsonb (r))
                FROM rescuers r
                WHERE
                    r.id = uid
                    OR is_admin ()), '[]'), 'cats', coalesce((
            SELECT
                jsonb_agg(cat_projection (c.id, TRUE))
            FROM cats c
            WHERE
                c.rescuer_id = coalesce(nullif (p ->> 'id', '')::uuid, uid)), '[]'));
    END IF;
    IF op = 'set_settings' THEN
        patch = patch || jsonb_build_object('settings', (
                SELECT
                    data
                FROM settings));
    END IF;
    IF op = 'set_content' THEN
        patch = patch || jsonb_build_object('content', (
                SELECT
                    jsonb_object_agg(key, jsonb_build_object('en', en, 'ar', ar))
                FROM content));
    END IF;
    IF op IN ('checkin', 'moderate_tail', 'unpublish_tail') THEN
        patch = patch || jsonb_build_object('checkins', coalesce((
                SELECT
                    jsonb_agg(to_jsonb (k))
                FROM checkins k
                WHERE
                    can_access_app (k.application_id)), '[]'));
    END IF;
    IF op IN ('report', 'resolve') THEN
        patch = patch || jsonb_build_object('reports', coalesce((
                SELECT
                    jsonb_agg(to_jsonb (r))
                FROM reports r
                WHERE
                    is_admin ()), '[]'));
    END IF;
    RETURN patch || jsonb_build_object('actor_profile', (
            SELECT
                jsonb_build_object('role', ROLE, 'name', full_name)
            FROM profiles
            WHERE
                id = uid));
END
$$;

CREATE OR REPLACE FUNCTION public.qitta_action_as (actor_id uuid, p jsonb)
    RETURNS jsonb
    LANGUAGE plpgsql
    SECURITY DEFINER
    SET search_path = public
    AS $$
DECLARE
    result jsonb;
    old_sub text = current_setting('request.jwt.claim.sub', TRUE);
    old_claims text = current_setting('request.jwt.claims', TRUE);
BEGIN
    IF actor_id IS NULL OR NOT EXISTS (
        SELECT
            1
        FROM
            profiles
        WHERE
            id = actor_id AND deleted_at IS NULL) THEN
        RAISE EXCEPTION 'securityError';
    END IF;
    PERFORM
        set_config('request.jwt.claim.sub', actor_id::text, TRUE);
    PERFORM
        set_config('request.jwt.claims', jsonb_build_object('sub', actor_id, 'role', 'authenticated')::text, TRUE);
    PERFORM
        set_config('qitta.email_queued', 'false', TRUE);
    result = qitta_action (p);
    result = result || jsonb_build_object('patch', action_delta (p, result), 'email_queued', coalesce(current_setting('qitta.email_queued', TRUE), 'false') = 'true');
    PERFORM
        set_config('request.jwt.claim.sub', coalesce(old_sub, ''), TRUE);
    PERFORM
        set_config('request.jwt.claims', coalesce(old_claims, '{}'), TRUE);
    RETURN result;
END
$$;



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
    IF NEW.kind IN ('application', 'application_received', 'status', 'meeting', 'agreement', 'reminder', 'unread_chat') THEN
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
    IF NEW.kind = 'health_update' OR NEW.kind = 'health_reminder' THEN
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



CREATE OR REPLACE FUNCTION public.valid_cat_media_url (value text, OWNER uuid, cid uuid, video boolean DEFAULT FALSE)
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
                media_assets m
                JOIN storage.objects o ON o.name = m.path
                    AND o.bucket_id = 'cat-media'
            WHERE
                NOT EXISTS (
                    SELECT
                        1
                    FROM
                        storage_cleanup_jobs j
                    WHERE
                        j.bucket = 'cat-media'
                        AND j.path = m.path)
                    AND m.public_url = value
                    AND m.owner_id = OWNER
                    AND m.cat_id = cid
                    AND m.path LIKE OWNER::text || '/' || cid::text || '/%'
                    AND (
                        CASE WHEN video THEN
                            m.content_type = 'video/mp4'
                        ELSE
                            m.content_type IN ('image/webp', 'image/jpeg')
                        END))
$$;

CREATE OR REPLACE FUNCTION public.media_referenced (asset_url text)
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
                cats
            WHERE
                data @> jsonb_build_object('photos', jsonb_build_array(jsonb_build_object('url', asset_url)))
                OR data @> jsonb_build_object('video_url', asset_url))
        OR EXISTS (
            SELECT
                1
            FROM
                listing_updates
            WHERE
                data @> jsonb_build_object('photos', jsonb_build_array(jsonb_build_object('url', asset_url)))
                OR data @> jsonb_build_object('video_url', asset_url))
$$;

CREATE OR REPLACE FUNCTION public.run_maintenance ()
    RETURNS jsonb
    LANGUAGE plpgsql
    SECURITY DEFINER
    SET search_path = public
    AS $$
DECLARE
    ROW record;
    today date = (now() at time zone 'Asia/Dubai')::date;
    paused int = 0;
    purged int = 0;
BEGIN
    PERFORM
        1
    FROM
        media_assets
    ORDER BY
        path
    FOR UPDATE;
    INSERT INTO storage_cleanup_jobs (bucket, path)
    SELECT
        'cat-media',
        path
    FROM
        media_assets
    WHERE
        created_at < now() - interval '24 hours'
        AND NOT media_referenced (public_url)
    ON CONFLICT
        DO NOTHING;
    PERFORM
        1
    FROM
        cats
    WHERE
        status IN ('available', 'reserved', 'coming_soon')
    ORDER BY
        id
    FOR UPDATE;
    FOR ROW IN
    SELECT
        id
    FROM
        cats
    WHERE
        status IN ('available', 'reserved', 'coming_soon')
    ORDER BY
        id LOOP
            PERFORM
                refresh_cat_health (row.id);
        END LOOP;
    FOR ROW IN
    SELECT
        c.id,
        c.rescuer_id
    FROM
        cats c
    WHERE
        c.status IN ('available', 'reserved')
        AND NOT cached_ready (c.id)
        LOOP
            PERFORM
                pause_pair (row.id);
            INSERT INTO email_outbox (recipient_id, kind, entity_id)
                VALUES (row.rescuer_id, 'health_update', row.id);
            paused = paused + 1;
        END LOOP;
    INSERT INTO email_outbox (recipient_id, kind, entity_id, payload, dedupe_key)
    SELECT
        c.rescuer_id,
        'health_reminder',
        c.id,
        jsonb_build_object('due_at', v.due, 'failing_items', jsonb_build_array(v.kind)),
        c.id::text || ':' || v.kind || ':' || v.due::text
    FROM
        cats c
        JOIN health_records h ON h.cat_id = c.id
        CROSS JOIN LATERAL (
            VALUES ('vaccines', (h.data ->> 'booster_due')::date),
                ('check', (h.data ->> 'checked_at')::date + (
                        SELECT
                            (data ->> 'recheck_days')::int
                        FROM
                            settings))) v (kind, due)
    WHERE
        c.status IN ('available', 'reserved')
        AND v.due BETWEEN today AND today + 14
    ON CONFLICT (dedupe_key)
        DO NOTHING;
    FOR ROW IN
    SELECT
        *
    FROM
        reminders
    WHERE
        due_at <= now()
        AND done_at IS NULL
    FOR UPDATE
        SKIP LOCKED LOOP
            INSERT INTO email_outbox (recipient_id, kind, entity_id, payload)
                VALUES (row.recipient_id, 'reminder', row.application_id, jsonb_build_object('kind', row.kind, 'cat_id', row.cat_id));
            UPDATE
                reminders
            SET
                done_at = now()
            WHERE
                id = row.id;
            IF row.kind = 'annual_care' THEN
                INSERT INTO reminders (recipient_id, application_id, cat_id, kind, due_at)
                    VALUES (row.recipient_id, row.application_id, row.cat_id, 'annual_care', row.due_at + interval '1 year')
                ON CONFLICT
                    DO NOTHING;
            END IF;
        END LOOP;
    PERFORM
        queue_due_chats ();
    DELETE FROM email_outbox
    WHERE created_at < now() - interval '6 months'
        OR entity_id IN (
            SELECT
                id
            FROM
                applications
            WHERE
                status IN ('declined', 'withdrawn', 'cancelled')
                AND coalesce(closed_at, declined_at, updated_at) < now() - interval '6 months'
                AND NOT EXISTS (
                    SELECT
                        1
                    FROM
                        agreements
                    WHERE
                        application_id = applications.id));
    DELETE FROM applications
    WHERE status IN ('declined', 'withdrawn', 'cancelled')
        AND coalesce(closed_at, declined_at, updated_at) < now() - interval '6 months'
        AND NOT EXISTS (
            SELECT
                1
            FROM
                agreements
            WHERE
                application_id = applications.id);
    get diagnostics purged = row_count;
    DELETE FROM rate_buckets
    WHERE bucket < now() - interval '2 days';
    RETURN jsonb_build_object('paused', paused, 'declined_purged', purged);
END
$$;



CREATE OR REPLACE FUNCTION public.prepare_account_deletion (actor_id uuid)
    RETURNS jsonb
    LANGUAGE plpgsql
    SECURITY DEFINER
    SET search_path = public
    AS $$
DECLARE
    ROW record;
    paths jsonb;
BEGIN
    PERFORM
        pg_advisory_xact_lock(hashtextextended('qitta-admin-membership', 0));
    IF EXISTS (
        SELECT
            1
        FROM
            profiles
        WHERE
            id = actor_id
            AND ROLE = 'admin'
            AND deleted_at IS NULL)
        AND NOT EXISTS (
            SELECT
                1
            FROM
                profiles
            WHERE
                id != actor_id
                AND ROLE = 'admin'
                AND deleted_at IS NULL) THEN
        RAISE EXCEPTION 'lastAdmin';
END IF;
    IF NOT EXISTS (
        SELECT
            1
        FROM
            profiles
        WHERE
            id = actor_id) THEN
    RAISE EXCEPTION 'securityError';
END IF;
    IF EXISTS (
        SELECT
            1
        FROM
            profiles
        WHERE
            id = actor_id
            AND deleted_at IS NOT NULL) THEN
    RETURN '{}'::jsonb;
END IF;
INSERT INTO account_deletions (actor_id)
    VALUES (actor_id)
ON CONFLICT
    DO NOTHING;
    PERFORM
        1
    FROM
        profiles
    WHERE
        id = actor_id
    FOR UPDATE;
    PERFORM
        1
    FROM
        cats c
    WHERE
        c.rescuer_id = actor_id
        OR c.id IN (
            SELECT
                unnest(bond_ids (a.cat_id))
            FROM
                applications a
            WHERE
                a.adopter_id = actor_id)
    ORDER BY
        c.id
    FOR UPDATE;
    FOR ROW IN
    SELECT
        a.id,
        a.status,
        a.adopter_id
    FROM
        applications a
        JOIN cats c ON c.id = a.cat_id
    WHERE
        a.status IN ('pending', 'reviewing', 'approved')
        AND (a.adopter_id = actor_id
            OR c.rescuer_id = actor_id)
            LOOP
                IF row.status = 'approved' THEN
                    PERFORM
                        qitta_action_as (actor_id, jsonb_build_object('action', 'cancel_adoption', 'id', row.id, 'reason', 'Account closed before handover'));
                ELSE
                    UPDATE
                        applications
                    SET
                        status = CASE WHEN row.adopter_id = actor_id THEN
                            'withdrawn'
                        ELSE
                            'cancelled'
                        END,
                        closed_at = now(),
                        updated_at = now()
                    WHERE
                        id = row.id;
                END IF;
            END LOOP;
    SELECT
        jsonb_build_object('checkins', coalesce((
                SELECT
                    jsonb_agg(k.photo)
                FROM checkins k
                JOIN applications a ON a.id = k.application_id
                WHERE
                    a.adopter_id = actor_id
                    AND nullif (k.photo, '') IS NOT NULL), '[]'))
    INTO
        paths;
    UPDATE
        checkins
    SET
        public = FALSE,
        publication_requested = FALSE,
        moderation_status = 'private',
        photo = NULL,
        body = '[account deleted]'
    WHERE
        application_id IN (
            SELECT
                id
            FROM
                applications
            WHERE
                adopter_id = actor_id);
    DELETE FROM listing_updates
    WHERE cat_id IN (
            SELECT
                id
            FROM
                cats
            WHERE
                rescuer_id = actor_id);
    DELETE FROM adopter_profiles
    WHERE id = actor_id;
    DELETE FROM saved_cats
    WHERE user_id = actor_id;
    DELETE FROM email_outbox
    WHERE recipient_id = actor_id;
    UPDATE
        reminders
    SET
        done_at = now()
    WHERE
        recipient_id = actor_id
        AND done_at IS NULL;
    UPDATE
        reports
    SET
        reporter_id = NULL
    WHERE
        reporter_id = actor_id;
    UPDATE
        cats
    SET
        status = 'paused'
    WHERE
        rescuer_id = actor_id
        AND status != 'adopted';
    UPDATE
        rescuers
    SET
        status = 'rejected',
        name = '[account deleted]',
        name_ar = '',instagram='',
        website = '',whatsapp='',
        whatsapp_public = FALSE
    WHERE
        id = actor_id;
    UPDATE
        applications
    SET
        contact_shared = FALSE,
        contact_text = NULL
    WHERE
        cat_id IN (
            SELECT
                id
            FROM
                cats
            WHERE
                rescuer_id = actor_id);
    UPDATE
        applications
    SET
        profile = jsonb_build_object('full_name', '[account deleted]', 'emirate', profile ->> 'emirate', 'area', '','housing','', 'floor', 0, 'netted', TRUE, 'pets_allowed', TRUE, 'other_pets', '','kids','', 'hours_alone', 0, 'experience', '','relocation_plan','', 'adult', TRUE, 'consent', FALSE),
        answers = '[]'
    WHERE
        adopter_id = actor_id;
    UPDATE
        messages
    SET
        text = '[account deleted]'
    WHERE
        sender_id = actor_id;
    UPDATE
        profiles
    SET
        deleted_at = now(),
        full_name = '[account deleted]',
        adult = FALSE,
        consent_at = NULL
    WHERE
        id = actor_id;
    RETURN paths;
END
$$;



-- Initialise caches and repair pre-existing split pairs without publishing anything.
SELECT
    public.refresh_cat_health (id)
FROM
    public.cats;

UPDATE
    public.cats c
SET
    status = 'paused'
WHERE
    c.status IN ('available', 'reserved', 'coming_soon')
    AND nullif (c.data ->> 'bonded_id', '') IS NOT NULL
    AND NOT EXISTS (
        SELECT
            1
        FROM
            public.cats b
        WHERE
            b.id = (c.data ->> 'bonded_id')::uuid
            AND b.status = c.status
            AND b.data ->> 'bonded_id' = c.id::text);

REVOKE ALL ON FUNCTION public.refresh_cat_health (uuid) FROM public, anon, authenticated;

REVOKE ALL ON FUNCTION public.refresh_health_trigger () FROM public, anon, authenticated;

REVOKE ALL ON FUNCTION public.bond_ids (uuid) FROM public, anon, authenticated;

REVOKE ALL ON FUNCTION public.cached_ready (uuid) FROM public, anon, authenticated;

REVOKE ALL ON FUNCTION public.publicly_visible (uuid) FROM public, anon, authenticated;

REVOKE ALL ON FUNCTION public.immutable_agreement_version () FROM public, anon, authenticated;

REVOKE ALL ON FUNCTION public.qitta_agreement_terms () FROM public, anon, authenticated;

REVOKE ALL ON FUNCTION public.sign_adoption (jsonb) FROM public, anon, authenticated;

REVOKE ALL ON FUNCTION public.pause_pair (uuid) FROM public, anon, authenticated;

REVOKE ALL ON FUNCTION public.save_listing_update (jsonb) FROM public, anon, authenticated;

REVOKE ALL ON FUNCTION public.publish_pair (jsonb, boolean) FROM public, anon, authenticated;

REVOKE ALL ON FUNCTION public.review_rescuer (jsonb) FROM public, anon, authenticated;

REVOKE ALL ON FUNCTION public.unread_count (uuid, uuid) FROM public, anon, authenticated;

REVOKE ALL ON FUNCTION public.enqueue_unread_email (uuid, uuid) FROM public, anon, authenticated;

REVOKE ALL ON FUNCTION public.message_event () FROM public, anon, authenticated;

REVOKE ALL ON FUNCTION public.mark_application_read (jsonb) FROM public, anon, authenticated;

REVOKE ALL ON FUNCTION public.chat_email_pending (uuid) FROM public, anon, authenticated;

REVOKE ALL ON FUNCTION public.qitta_tails (integer, timestamptz, uuid, uuid) FROM public, anon, authenticated;

REVOKE ALL ON FUNCTION public.action_delta (jsonb, jsonb) FROM public, anon, authenticated;

REVOKE ALL ON FUNCTION public.media_referenced (text) FROM public, anon, authenticated;

GRANT EXECUTE ON FUNCTION public.qitta_agreement_terms (), public.qitta_tails (integer, timestamptz, uuid, uuid) TO anon, authenticated, service_role;

GRANT EXECUTE ON FUNCTION public.chat_email_pending (uuid), public.media_referenced (text) TO service_role;

REVOKE ALL ON FUNCTION public.mark_email_delivered (uuid), public.queue_due_chats () FROM public, anon, authenticated;

GRANT EXECUTE ON FUNCTION public.mark_email_delivered (uuid), public.queue_due_chats () TO service_role;

GRANT ALL ON public.storage_cleanup_jobs, public.account_deletions TO service_role;

ALTER publication supabase_realtime
    ADD TABLE public.profiles, public.application_reads;

GRANT ALL ON public.account_deletions TO service_role;

GRANT EXECUTE ON FUNCTION public.bond_ids (uuid) TO service_role;

GRANT ALL ON public.listing_updates, public.cat_health_cache, public.application_reads, public.agreement_versions TO service_role;

COMMIT;

