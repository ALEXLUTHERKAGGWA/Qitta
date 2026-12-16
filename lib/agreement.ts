import { jsPDF } from 'jspdf';
import ar from '../locales/ar.ts';
import en from '../locales/en.ts';
import type { Application, Locale } from './domain';
import { agreementFont } from './generated/agreement-font.ts';
export async function agreementPdf(
  app: Application,
  catName: string,
  locale: Locale,
  arabicFont?: string,
) {
  const t = locale === 'ar' ? ar : en;
  const doc = new jsPDF({ compress: true, putOnlyUsedFonts: true });
  if (!app.agreement?.at || !app.agreement.clauses?.length) throw Error('required');
  doc.setCreationDate(
    'D:' + new Date(app.agreement.at).toISOString().replace(/\D/g, '').slice(0, 14) + "+00'00'",
  );
  const stableId = (app.agreement.id || app.id).replace(/-/g, '').toUpperCase();
  if (!/^[A-F0-9]{32}$/.test(stableId)) throw Error('required');
  doc.setFileId(stableId);
  doc.setProperties({
    title: 'Qitta adoption agreement',
    author: 'Qitta',
    creator: 'Qitta',
    subject: 'v' + app.agreement.version,
  });
  doc.addFileToVFS('DejaVuSans.ttf', agreementFont);
  doc.addFont('DejaVuSans.ttf', 'DejaVu', 'normal');
  doc.setFont('DejaVu');
  doc.setR2L(false);
  const options = {
    align: (locale === 'ar' ? 'right' : 'left') as 'right' | 'left',
    isInputVisual: false,
    isOutputVisual: true,
    isInputRtl: locale === 'ar',
    isOutputRtl: false,
  };
  doc.setFontSize(22);
  doc.text(t.agreementTitle, locale === 'ar' ? 190 : 20, 25, options);
  doc.setFontSize(11);
  doc.setLineHeightFactor(1.3);
  let y = 42;
  const names =
    app.agreement?.cats?.map((c) => (locale === 'ar' ? c.name_ar || c.name : c.name)).join(' + ') ||
    catName;
  const lines = [
    names,
    app.id,
    ...(app.agreement.cats || [])
      .filter((c) => c.microchip)
      .map(
        (c) =>
          (locale === 'ar' ? c.name_ar || c.name : c.name) +
          ' · ' +
          t.chipNumber +
          ': ' +
          c.microchip,
      ),
    ...(app.agreement.rescuer
      ? [
          t.rescuer +
            ': ' +
            (locale === 'ar'
              ? app.agreement.rescuer.name_ar || app.agreement.rescuer.name
              : app.agreement.rescuer.name),
        ]
      : []),
    ...(app.agreement.fee !== undefined
      ? [
          t.fee +
            ': ' +
            new Intl.NumberFormat(locale === 'ar' ? 'ar-AE' : 'en-AE', {
              style: 'currency',
              currency: 'AED',
            }).format(app.agreement.fee) +
            ' · ' +
            t.feeNote,
        ]
      : []),
    ...app.agreement.clauses,
    ...(app.agreement?.cats
      ?.filter((c) => c.spay_by)
      .map((c) => (locale === 'ar' ? c.name_ar : c.name) + ' · ' + t.spayBy + ': ' + c.spay_by) ||
      (app.agreement?.spay_by ? [t.spayBy + ': ' + app.agreement.spay_by] : [])),
    t.signature + ': ' + (app.agreement?.name || ''),
    (app.agreement?.at
      ? new Intl.DateTimeFormat(locale === 'ar' ? 'ar-AE' : 'en-GB', {
          dateStyle: 'short',
          timeStyle: 'long',
          timeZone: 'Asia/Dubai',
        }).format(new Date(app.agreement.at))
      : '') + ' · Asia/Dubai',
    ...(app.agreement.rescuer_typed_name && app.agreement.rescuer_confirmed_at
      ? [
          t.rescuerSignature + ': ' + app.agreement.rescuer_typed_name,
          new Intl.DateTimeFormat(locale === 'ar' ? 'ar-AE' : 'en-GB', {
            dateStyle: 'short',
            timeStyle: 'long',
            timeZone: 'Asia/Dubai',
          }).format(new Date(app.agreement.rescuer_confirmed_at)) + ' · Asia/Dubai',
        ]
      : []),
    'v' + (app.agreement?.version || 1),
  ];
  for (const line of lines) {
    const wrapped: string[] = doc.splitTextToSize(line, 170);
    for (const row of wrapped) {
      if (y + 5.5 > 280) {
        doc.addPage();
        y = 25;
      }
      doc.text(row, locale === 'ar' ? 190 : 20, y, options);
      y += 5.5;
    }
    y += 3.5;
  }
  return doc;
}
