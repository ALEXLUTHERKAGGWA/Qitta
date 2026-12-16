/** Translate stable Supabase Auth codes before presenting a localized message. */
export function errorKey(error: unknown): string {
  const e = error as { code?: string; message?: string };
  const keys: Record<string, string> = {
    invalid_credentials: 'invalidCredentials',
    email_not_confirmed: 'emailUnconfirmed',
    over_email_send_rate_limit: 'authRateLimit',
    over_request_rate_limit: 'authRateLimit',
    weak_password: 'weakPassword',
    same_password: 'samePassword',
    otp_expired: 'otpError',
    otp_disabled: 'otpError',
    captcha_failed: 'captchaNeeded',
    user_banned: 'securityError',
    sms_send_failed: 'smsUnavailable',
    over_sms_send_rate_limit: 'authRateLimit',
    phone_exists: 'phoneInUse',
  };
  return keys[e?.code || ''] || e?.message || 'error';
}
export function apiErrorKey(message: string) {
  const allowed = [
    'securityError',
    'required',
    'gateFailed',
    'documents',
    'photos',
    'phoneError',
    'duplicate',
    'applicationCap',
    'profileIncomplete',
    'saveProfileFirst',
    'setupNeeded',
    'reservationOnly',
    'rateLimit',
    'captchaNeeded',
    'lastAdmin',
    'validationError',
    'listingUnavailable',
    'reservedEditConflict',
    'pairUnavailable',
    'agreementChanged',
    'agreementNotReady',
    'healthGate',
    'updateConflict',
    'unsupportedImage',
    'unsupportedMedia',
    'deletionRetry',
    'selfAdoption',
    'agreementInactive',
    'contactUnavailable',
    'agreementAwaitingRescuer',
    'deletionEmailRequired',
    'deletionCodeInvalid',
    'deletionCodeDelivery',
    'rescuerApplicationMissing',
  ];
  // Only explicit application exceptions map to friendly errors. A database unique
  // violation on reminders or any other table must never masquerade as an application.
  return allowed.includes(message) ? message : 'error';
}
