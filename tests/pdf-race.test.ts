import { test } from 'node:test';
import assert from 'node:assert/strict';
import { persistAgreementPdf, sha256 } from '../lib/pdf-store.ts';
test('overlapping PDF generations never overwrite a file or disagree with its stored hash', async () => {
  const files = new Map<string, Uint8Array>();
  let row: any = null;
  let uploads = 0;
  const admin = {
    storage: {
      from: () => ({
        upload: async (path: string, bytes: Uint8Array, options: any) => {
          assert.equal(options.upsert, false);
          uploads++;
          await new Promise((r) => setTimeout(r, 1));
          if (files.has(path)) return { error: { statusCode: 409, message: 'already exists' } };
          files.set(path, bytes.slice());
          return { error: null };
        },
        download: async (path: string) => ({
          data: new Blob([files.get(path)! as BlobPart]),
          error: null,
        }),
      }),
    },
    from: () => {
      let value: any = null;
      let writing = false;
      return {
        update(v: any) {
          value = v;
          writing = true;
          return this;
        },
        eq() {
          return this;
        },
        is() {
          return this;
        },
        select() {
          return this;
        },
        async maybeSingle() {
          if (row) return { data: null, error: null };
          row = value;
          return { data: row, error: null };
        },
        async single() {
          return { data: row, error: null };
        },
      };
    },
  };
  const agreement = { id: 'g', application_id: 'app' };
  const bytes = new Uint8Array([1, 2, 3]);
  const [a, b] = await Promise.all([
    persistAgreementPdf(admin, agreement, bytes),
    persistAgreementPdf(admin, agreement, bytes),
  ]);
  assert.equal(a, b);
  assert.equal(uploads, 2);
  assert.equal(await sha256(files.get(row.document_path)!), row.document_sha256);
  // Even if different generation bytes occur, compare-and-set preserves the winner.
  const next = await persistAgreementPdf(admin, agreement, new Uint8Array([4, 5, 6]));
  assert.equal(next, a);
  assert.equal(await sha256(files.get(row.document_path)!), row.document_sha256);
});
