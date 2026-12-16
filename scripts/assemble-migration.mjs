import { readFile, writeFile } from 'node:fs/promises';
const files = [
  'schema',
  'health-cache',
  'agreements',
  'listings',
  'messaging',
  'workspace',
  'actions',
  'deltas',
  'notifications',
  'maintenance',
  'deletion',
  'permissions',
];
const sections = await Promise.all(
  files.map((name) =>
    readFile(new URL('../supabase/functions/' + name + '.sql', import.meta.url), 'utf8'),
  ),
);
await writeFile(
  new URL('../supabase/upgrade/history/202611050002_workflow_v040.sql', import.meta.url),
  sections.join('\n\n'),
);
