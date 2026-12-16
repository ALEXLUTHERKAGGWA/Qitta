import type { Store } from '../components/context';
import { mergeApplication } from './application-state';
import type { Application } from './domain';
export function applyPatch(state: Store, patch: any, viewer?: string): Store {
  const merge = (old: any[], next: any[] | undefined) =>
    next ? [...old.filter((v) => !next.some((n) => n.id === v.id)), ...next] : old;
  return {
    ...state,
    ...(patch.settings ? { settings: patch.settings } : {}),
    ...(patch.content ? { content: patch.content } : {}),
    ...('profile' in patch ? { profile: patch.profile } : {}),
    ...('saved' in patch ? { saved: patch.saved } : {}),
    cats: merge(state.cats, patch.cats),
    rescuers: merge(state.rescuers, patch.rescuers),
    apps: merge(
      state.apps,
      patch.apps?.filter(Boolean).map((a: Application) =>
        mergeApplication(
          state.apps.find((p) => p.id === a.id),
          a,
          viewer,
        ),
      ),
    ).map((a) => ({ ...a, ...patch.app_statuses?.find((n: any) => n.id === a.id) })),
    checkins: merge(state.checkins, patch.checkins),
    reports: merge(state.reports, patch.reports),
    audit: patch.audit || state.audit,
    stats: patch.stats || state.stats,
  };
}

/** The public request can finish after the private workspace has loaded. */
export function mergePublicCatalogue(state: Store, catalogue: Store): Store {
  const catIds = new Set(state.cats.map((cat) => cat.id));
  const rescuerIds = new Set(state.rescuers.map((rescuer) => rescuer.id));
  return {
    ...state,
    settings: catalogue.settings,
    content: catalogue.content,
    catalogue: catalogue.catalogue,
    cats: [...catalogue.cats.filter((cat) => !catIds.has(cat.id)), ...state.cats],
    rescuers: [
      ...catalogue.rescuers.filter((rescuer) => !rescuerIds.has(rescuer.id)),
      ...state.rescuers,
    ],
  };
}
