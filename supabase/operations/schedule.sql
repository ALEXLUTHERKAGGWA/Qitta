-- Enable Supabase Cron and pg_net, then add qitta_app_origin and qitta_cron_secret in Vault.
BEGIN;

DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM vault.decrypted_secrets
        WHERE name = 'qitta_app_origin' AND decrypted_secret ~ '^https://[^/?#]+/?$'
    ) OR NOT EXISTS (
        SELECT 1 FROM vault.decrypted_secrets
        WHERE name = 'qitta_cron_secret' AND length(decrypted_secret) >= 32
    ) THEN
        RAISE EXCEPTION 'Configure qitta_app_origin and qitta_cron_secret in Vault first.';
    END IF;
END
$$;

SELECT cron.schedule('qitta-notifications', '*/5 * * * *', $job$
    SELECT net.http_get(
        url := rtrim((SELECT decrypted_secret FROM vault.decrypted_secrets WHERE name = 'qitta_app_origin'), '/') || '/api/notifications',
        headers := jsonb_build_object('Authorization', 'Bearer ' ||
            (SELECT decrypted_secret FROM vault.decrypted_secrets WHERE name = 'qitta_cron_secret')),
        timeout_milliseconds := 20000
    );
$job$);

SELECT cron.schedule('qitta-nightly', '0 22 * * *', $job$
    SELECT net.http_get(
        url := rtrim((SELECT decrypted_secret FROM vault.decrypted_secrets WHERE name = 'qitta_app_origin'), '/') || '/api/cron',
        headers := jsonb_build_object('Authorization', 'Bearer ' ||
            (SELECT decrypted_secret FROM vault.decrypted_secrets WHERE name = 'qitta_cron_secret')),
        timeout_milliseconds := 20000
    );
$job$);

COMMIT;
