import { readFile, writeFile } from 'node:fs/promises';
const names = [
  'schema',
  'reminders',
  'health',
  'messaging',
  'actions',
  'agreements',
  'browse',
  'contact',
  'media',
  'permissions',
];
await writeFile(
  new URL('../supabase/upgrade/history/202611060001_followups_v042.sql', import.meta.url),
  (
    await Promise.all(
      names.map((n) =>
        readFile(new URL('../supabase/revisions/v042/' + n + '.sql', import.meta.url), 'utf8'),
      ),
    )
  ).join('\n\n'),
);
