export async function sha256(bytes: Uint8Array) {
  return Array.from(
    new Uint8Array(await crypto.subtle.digest('SHA-256', bytes as BufferSource)),
    (n) => n.toString(16).padStart(2, '0'),
  ).join('');
}
/** Immutable, content-addressed upload + compare-and-set. Concurrent generators converge. */
export async function persistAgreementPdf(admin: any, g: any, bytes: Uint8Array) {
  const sha = await sha256(bytes);
  const path = g.application_id + '/' + g.id + '/' + sha + '.pdf';
  const bucket = admin.storage.from('agreements');
  const uploaded = await bucket.upload(path, bytes, {
    contentType: 'application/pdf',
    upsert: false,
  });
  if (uploaded.error) {
    if (!(
      /already exists|duplicate/i.test(uploaded.error.message) ||
      String(uploaded.error.statusCode) === '409'
    ))
      throw Error(uploaded.error.message);
    const existing = await bucket.download(path);
    if (
      existing.error ||
      !existing.data ||
      (await sha256(new Uint8Array(await existing.data.arrayBuffer()))) !== sha
    )
      throw Error('agreement_file_integrity');
  }
  const written = await admin
    .from('agreements')
    .update({ document_path: path, document_sha256: sha })
    .eq('id', g.id)
    .is('document_path', null)
    .select('document_path,document_sha256')
    .maybeSingle();
  if (written.error) throw Error(written.error.message);
  if (written.data) return written.data.document_path;
  const winner = await admin
    .from('agreements')
    .select('document_path,document_sha256')
    .eq('id', g.id)
    .single();
  if (winner.error || !winner.data?.document_path) throw Error('agreement_file_integrity');
  return winner.data.document_path;
}
