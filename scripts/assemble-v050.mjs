import { readFile, writeFile } from 'node:fs/promises';

const modules = [
  'schema',
  'moderation',
  'media-contact',
  'deletion',
  'agreements',
  'catalogue',
  'workspace',
  'admin',
  'actions',
  'deltas',
  'notifications',
  'retention',
  'permissions',
];
const readModule = (name) =>
  readFile(new URL('../supabase/revisions/v050/' + name + '.sql', import.meta.url), 'utf8');
await writeFile(
  new URL('../supabase/upgrade/202611080002_upgrade_from_v042.sql', import.meta.url),
  (await Promise.all(modules.map(readModule))).join('\n\n'),
);
