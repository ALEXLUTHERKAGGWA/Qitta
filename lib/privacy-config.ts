import { z } from 'zod';

const privacy = z.object({
  name: z.string().trim().min(2).max(200),
  email: z.string().trim().email(),
  addressEn: z.string().trim().min(3).max(500),
  addressAr: z.string().trim().min(3).max(500),
  processingEn: z.string().trim().min(20).max(3000),
  processingAr: z.string().trim().min(20).max(3000),
});

export type PrivacyController = z.infer<typeof privacy>;

export function privacyController(): PrivacyController | null {
  const result = privacy.safeParse({
    name: process.env.QITTA_CONTROLLER_NAME,
    email: process.env.QITTA_PRIVACY_EMAIL,
    addressEn: process.env.QITTA_CONTROLLER_ADDRESS_EN,
    addressAr: process.env.QITTA_CONTROLLER_ADDRESS_AR,
    processingEn: process.env.QITTA_PROCESSING_NOTICE_EN,
    processingAr: process.env.QITTA_PROCESSING_NOTICE_AR,
  });
  return result.success ? result.data : null;
}
