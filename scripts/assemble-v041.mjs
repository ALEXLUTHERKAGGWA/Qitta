import { readFile, writeFile } from 'node:fs/promises';
const names = [
  'schema',
  'agreements',
  'listings',
  'actions',
  'visibility',
  'notifications',
  'messaging',
  'media',
  'maintenance',
  'permissions',
];
await writeFile(
  new URL('../supabase/upgrade/history/202611050003_security_v041.sql', import.meta.url),
  (
    await Promise.all(
      names.map((n) =>
        readFile(new URL('../supabase/revisions/v041/' + n + '.sql', import.meta.url), 'utf8'),
      ),
    )
  ).join('\n\n'),
);
