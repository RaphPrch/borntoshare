import { derived, toStore, type Readable } from 'svelte/store';
import { page } from '$app/state';

// page.data is read when a component subscribes (during SSR, from the request being rendered), never at module load
const pageData: Readable<App.PageData> = { subscribe: (run) => toStore(() => page.data).subscribe(run) };

/** The optional modules switched on (Advanced settings › Features), as the layout loaded them */
export const enabledFeatures = derived(pageData, ($data) => new Set<string>(($data as any)?.navigation?.features ?? []));

/** « 5S et hygiène des données »: the 5S, the growth curve, the age of the data, the clutter and the duplicates */
export const fivesEnabled = derived(enabledFeatures, ($features) => $features.has('fives'));

/** « Gouvernance des accès »: access requests, guardians, exposure. Off on an installation for the 5S only */
export const governanceEnabled = derived(enabledFeatures, ($features) => $features.has('governance'));
