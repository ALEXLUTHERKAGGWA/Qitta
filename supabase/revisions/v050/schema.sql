BEGIN;

ALTER TABLE public.agreements
    ADD COLUMN requires_rescuer_confirmation boolean NOT NULL DEFAULT FALSE,
    ADD COLUMN rescuer_typed_name text,
    ADD COLUMN rescuer_confirmed_at timestamptz,
    ADD COLUMN rescuer_confirmed_by uuid REFERENCES public.profiles(id),
    ADD CONSTRAINT agreement_rescuer_confirmation_complete CHECK (
        (rescuer_confirmed_at IS NULL AND rescuer_typed_name IS NULL AND rescuer_confirmed_by IS NULL)
        OR (requires_rescuer_confirmation AND rescuer_confirmed_at IS NOT NULL
            AND rescuer_typed_name IS NOT NULL AND char_length(rescuer_typed_name) BETWEEN 2 AND 150
            AND rescuer_confirmed_by IS NOT NULL)
    );

CREATE TABLE public.account_deletion_challenges (
    actor_id uuid PRIMARY KEY REFERENCES public.profiles(id) ON DELETE CASCADE,
    session_id uuid NOT NULL,
    code_digest text NOT NULL CHECK (code_digest ~ '^[0-9a-f]{64}$'),
    expires_at timestamptz NOT NULL,
    attempts integer NOT NULL DEFAULT 0 CHECK (attempts BETWEEN 0 AND 5)
);
ALTER TABLE public.account_deletion_challenges ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.account_deletion_challenges FROM PUBLIC, anon, authenticated;

CREATE INDEX checkins_application ON public.checkins (application_id, created_at DESC);
CREATE INDEX checkins_moderation_queue ON public.checkins (created_at DESC, id DESC)
    WHERE publication_requested AND moderation_status IN ('pending', 'approved');
CREATE INDEX rescuers_pending_queue ON public.rescuers (created_at DESC, id DESC)
    WHERE status = 'pending';
CREATE INDEX reports_open_queue ON public.reports (created_at DESC, id DESC) WHERE NOT resolved;
CREATE INDEX cats_catalogue_order ON public.cats ((coalesce(published_at, created_at)), id)
    WHERE status IN ('available', 'reserved', 'coming_soon');
CREATE INDEX listing_updates_queue ON public.listing_updates (submitted_at DESC, cat_id);
CREATE INDEX cats_listing_review ON public.cats (created_at DESC, id DESC)
    WHERE status IN ('in_review','paused','coming_soon');
CREATE INDEX apps_review_order ON public.applications (created_at DESC, id DESC);

UPDATE storage.buckets SET file_size_limit = 16777216 WHERE id = 'cat-media';
