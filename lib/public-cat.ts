import { cache } from 'react';
import type { Cat } from './domain';
import { publicDataClient, publicLaunchReady } from './public-catalogue';
import { seedCats, seedRescuers, type Rescuer } from './seed';

export const publicCat = cache(
  async (id: string): Promise<{ cat: Cat | null; rescuers: Rescuer[]; demo: boolean }> => {
    if (!/^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i.test(id))
      return { cat: null, rescuers: [], demo: false };
    if (!publicLaunchReady()) {
      const cat = seedCats.find((c) => c.id === id);
      return {
        cat: cat ?? null,
        rescuers: cat ? seedRescuers.filter((rescuer) => rescuer.id === cat.rescuer_id) : [],
        demo: true,
      };
    }
    const client = publicDataClient();
    const result = await client
      ?.rpc('qitta_public_listing', { cid: id })
      .abortSignal(AbortSignal.timeout(3500));
    if (!result || result.error) throw new Error('liveUnavailable');
    return {
      cat: result.data?.cat ?? null,
      rescuers: result.data?.rescuers ?? [],
      demo: false,
    };
  },
);
