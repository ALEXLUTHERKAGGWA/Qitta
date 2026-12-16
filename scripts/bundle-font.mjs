import { readFile, writeFile } from 'node:fs/promises';
const font = await readFile(new URL('../public/fonts/AgreementArabic.ttf', import.meta.url));
await writeFile(
  new URL('../lib/generated/agreement-font.ts', import.meta.url),
  '// Generated from the shipped DejaVu Sans font.\nexport const agreementFont = ' +
    JSON.stringify(font.toString('base64')) +
    ';\n',
);
