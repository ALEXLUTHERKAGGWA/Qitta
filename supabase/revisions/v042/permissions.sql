REVOKE ALL ON FUNCTION public.media_quotas_valid (jsonb), public.chat_accepts_messages (text), public.maintenance_reminders_page (uuid, integer), public.qitta_rescuer_contact (uuid) FROM PUBLIC, anon, authenticated;

GRANT EXECUTE ON FUNCTION public.media_quotas_valid (jsonb), public.maintenance_reminders_page (uuid, integer) TO service_role;

GRANT EXECUTE ON FUNCTION public.qitta_rescuer_contact (uuid) TO authenticated;

COMMIT;

