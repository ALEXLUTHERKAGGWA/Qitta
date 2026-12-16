export function supabaseEnv() {
  return {
    url: process.env.NEXT_PUBLIC_SUPABASE_URL || '',
    key: process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY || '',
    service: process.env.SUPABASE_SERVICE_ROLE_KEY || '',
  };
}

export function liveAdoptionReady(supabase: ReturnType<typeof supabaseEnv>, hasPrivacy: boolean) {
  return Boolean(
    supabase.url &&
    supabase.key &&
    supabase.service &&
    hasPrivacy &&
    process.env.QITTA_LAUNCH_APPROVED === 'true' &&
    process.env.RESEND_API_KEY &&
    process.env.EMAIL_FROM &&
    (process.env.ACCOUNT_DELETION_SECRET || '').length >= 32 &&
    (process.env.CRON_SECRET || '').length >= 32,
  );
}
