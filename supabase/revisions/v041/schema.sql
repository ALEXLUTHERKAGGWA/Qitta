BEGIN;
-- Do not trust default privileges on a public-schema table, including on upgraded projects.
ALTER TABLE public.agreement_versions ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.agreement_versions FROM PUBLIC, anon, authenticated;
CREATE TABLE public.agreement_configuration (
    singleton boolean PRIMARY KEY DEFAULT TRUE CHECK (singleton),
    current_version integer NOT NULL REFERENCES public.agreement_versions (version)
);
ALTER TABLE public.agreement_configuration ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.agreement_configuration FROM PUBLIC, anon, authenticated;
GRANT SELECT, INSERT, UPDATE ON public.agreement_configuration TO service_role;
-- Version 2 is the reviewed version shipped with 0.4.0. Never select an unreviewed maximum.
INSERT INTO public.agreement_configuration (singleton, current_version)
    VALUES (TRUE, 2);
CREATE TABLE public.maintenance_state (
    step text PRIMARY KEY CHECK (step IN ('health', 'media', 'reminders', 'retention')),
    cycle_day date,
    cursor_value text,
    completed_at timestamptz,
    updated_at timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE public.maintenance_state ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.maintenance_state FROM PUBLIC, anon, authenticated;
GRANT SELECT, INSERT, UPDATE ON public.maintenance_state TO service_role;
INSERT INTO public.maintenance_state (step, completed_at)
SELECT
    unnest(ARRAY['health', 'media', 'reminders', 'retention']),
    now();
CREATE TABLE public.maintenance_failures (
    step text NOT NULL,
    entity_key text NOT NULL,
    last_error text NOT NULL,
    last_attempt_at timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (step, entity_key)
);
ALTER TABLE public.maintenance_failures ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.maintenance_failures FROM PUBLIC, anon, authenticated;
GRANT ALL ON public.maintenance_failures TO service_role;
-- Durable intents cover a crashed request between uploading a private check-in photo and saving it.
CREATE TABLE public.checkin_uploads (
    path text PRIMARY KEY,
    owner_id uuid NOT NULL REFERENCES public.profiles (id),
    application_id uuid NOT NULL REFERENCES public.applications (id) ON DELETE CASCADE,
    created_at timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE public.checkin_uploads ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.checkin_uploads FROM PUBLIC, anon, authenticated;
GRANT ALL ON public.checkin_uploads TO service_role;
CREATE INDEX chat_due_candidates ON public.application_reads (application_id, user_id, last_delivered_at);
CREATE INDEX media_cleanup_age_path ON public.media_assets (created_at, path);
CREATE INDEX applications_open_chat ON public.applications (id)
WHERE
    status IN ('pending', 'reviewing', 'approved');
