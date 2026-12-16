REVOKE ALL ON FUNCTION public.maintenance_health (uuid, integer), public.maintenance_media (text, integer), public.maintenance_reminders (integer), public.maintenance_retention (integer), public.start_maintenance (), public.maintenance_next (text), public.consume_media_rate (uuid), public.flag_rescuer_identity_change () FROM PUBLIC, anon, authenticated;

GRANT EXECUTE ON FUNCTION public.maintenance_health (uuid, integer), public.maintenance_media (text, integer), public.maintenance_reminders (integer), public.maintenance_retention (integer), public.start_maintenance (), public.maintenance_next (text), public.consume_media_rate (uuid) TO service_role;

COMMIT;

