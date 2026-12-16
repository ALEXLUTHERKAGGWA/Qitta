const steps = ['health', 'media', 'reminders', 'retention'] as const;
function assert(r: any) {
  if (r.error) throw Error(r.error.message);
  return r.data;
}
/** Every await below is a separate transaction. Durable cursors resume unfinished
 * overnight pages on later scheduler calls, without holding locks during HTTP work. */
export async function runMaintenance(admin: any, start = false) {
  if (start) assert(await admin.rpc('start_maintenance'));
  const results: Record<string, any> = {};
  for (const step of steps) {
    for (let page = 0; page < (start ? 8 : 1); page++) {
      try {
        const result = assert(await admin.rpc('maintenance_next', { step_name: step }));
        results[step] = result;
        if (result.complete || result.busy) break;
      } catch (error) {
        console.error('qitta_maintenance_step_failed', {
          step,
          error: error instanceof Error ? error.message : 'maintenance_failed',
        });
        results[step] = { error: true, complete: false };
        break;
      }
    }
  }
  return results;
}
