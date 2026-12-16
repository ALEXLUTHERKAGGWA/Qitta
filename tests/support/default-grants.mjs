/** Model Supabase public-schema defaults before any application migration runs.
 * Application migrations must revoke grants and enable RLS themselves. */
export async function supabaseDefaultGrants(db) {
  await db.exec(`
  grant usage on schema public to anon,authenticated,service_role;
  grant all on storage.objects to anon,authenticated,service_role;
  alter default privileges in schema public grant all on tables to anon,authenticated,service_role;
  alter default privileges in schema public grant all on sequences to anon,authenticated,service_role;
  alter default privileges in schema public grant execute on functions to anon,authenticated,service_role;
 `);
}
