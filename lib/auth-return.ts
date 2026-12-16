const key = 'qitta-oauth-cat';
const lifetime = 30 * 60 * 1000;
const uuid = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

export function rememberOAuthCat(
  storage: Pick<Storage, 'setItem' | 'removeItem'>,
  id?: string,
  now = Date.now(),
) {
  storage.removeItem(key);
  if (id && uuid.test(id)) storage.setItem(key, JSON.stringify({ id, expiresAt: now + lifetime }));
}

export function takeOAuthCat(storage: Pick<Storage, 'getItem' | 'removeItem'>, now = Date.now()) {
  const value = storage.getItem(key);
  storage.removeItem(key);
  if (!value) return undefined;
  try {
    const intent = JSON.parse(value);
    if (
      typeof intent?.id === 'string' &&
      uuid.test(intent.id) &&
      typeof intent.expiresAt === 'number' &&
      intent.expiresAt > now
    )
      return intent.id as string;
  } catch {
    return undefined;
  }
}
