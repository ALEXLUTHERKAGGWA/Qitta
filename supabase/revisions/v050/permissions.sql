REVOKE ALL ON FUNCTION
    public.normalize_contact_digits(text), public.review_listing_text(jsonb),
    public.confirm_adoption(jsonb), public.agreement_view(public.agreements),
    public.rescuer_card(public.rescuers), public.application_summary(public.applications, uuid),
    public.issue_deletion_challenge(uuid, uuid, text), public.authorize_account_deletion(uuid, uuid, text),
    public.qitta_catalogue(jsonb), public.qitta_public_listing(uuid), public.qitta_admin_queue(text, timestamptz, uuid)
FROM PUBLIC, anon, authenticated;

GRANT EXECUTE ON FUNCTION public.qitta_catalogue(jsonb), public.qitta_public_listing(uuid) TO anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.qitta_admin_queue(text, timestamptz, uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.issue_deletion_challenge(uuid, uuid, text),
    public.authorize_account_deletion(uuid, uuid, text) TO service_role;

COMMIT;
