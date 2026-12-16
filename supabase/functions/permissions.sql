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

