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
