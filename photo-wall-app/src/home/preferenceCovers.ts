import type { CatalogPhoto, Groups, Member } from '../display/momentGroups';
import type { PreferenceItem } from '../display/photoPreferences';

export type CoverCrop = Pick<Member, 'key' | 'version' | 'box'>;
// Missing: keep the reviewed server cover. Null: do not show that cover while
// the first local results are pending. Never write these overrides into preferences.
export type CoverOverrides = Record<string, CoverCrop | null | undefined>;
const peopleId = 'cloud-reviewed_people', plantsId = 'cloud-reviewed_plants';
const clamp = (v: number, a: number, b: number) => Math.max(a, Math.min(b, v));

function peopleCover(catalog: Map<string, CatalogPhoto>, groups: Groups, pinned?: CoverCrop | null) {
  const byPhoto = new Map<string, Member[]>(), used = new Set<string>();
  for (const person of groups.people) {
    if (person.visible && person.avatar) used.add(person.avatar);
    for (const m of person.members) {
      const photo = catalog.get(m.key);
      if (!photo?.categories.includes('people') || m.avatar !== photo.cover ||
          !(Math.abs(m.version - photo.version) < 1)) continue;
      const [x,y,r,b] = m.box;
      if (m.box.length !== 4 || !m.box.every(v => v >= 0 && v <= 1) ||
          r <= x || b <= y || (r-x)*(b-y) < .0045 || !((m.quality ?? .5) >= .25)) continue;
      const faces = byPhoto.get(m.key) ?? [];
      faces.push(m);
      byPhoto.set(m.key, faces);
    }
  }

  let best: { crop: CoverCrop; score: number; photo: CatalogPhoto } | undefined;
  for (const [key, faces] of byPhoto) {
    const photo = catalog.get(key)!;
    const size = ({ box: [x, y, r, b] }: Member) => Math.sqrt((r-x) * (b-y));
    const largest = Math.max(...faces.map(size));
    // Don't let a distant passer-by pull the crop away from the subjects.
    const subjects = faces.filter(m => size(m) >= largest * .48);
    const quality = subjects.reduce((sum, m) => sum + (m.quality ?? .5), 0) / subjects.length;
    const bounds = subjects.map(m => m.box);
    const x = Math.min(...bounds.map(b => b[0])), y = Math.min(...bounds.map(b => b[1]));
    const r = Math.max(...bounds.map(b => b[2])), b = Math.max(...bounds.map(b => b[3]));
    const w = Math.max(...bounds.map(v => v[2] - v[0])), h = Math.max(...bounds.map(v => v[3] - v[1]));
    // Native portraitRect expands the larger axis by 1.9, then clamps a square
    // to the image. Reserve room above the heads and below for the card caption.
    const width = Math.max(1.28 * (r-x), 2.75 * w);
    const height = Math.max(1.8 * (b-y), 2.75 * h);
    const dx = Math.min(.5, width / 3.8), dy = Math.min(.5, height / 3.8);
    const cx = clamp((x+r)/2, dx, 1-dx), cy = clamp((y+b)/2 + .09 * Math.min(1, height), dy, 1-dy);
    const crop = { key, version: photo.version, box: [cx-dx, cy-dy, cx+dx, cy+dy] };
    const pair = subjects.filter(m => size(m) >= .105 && (m.quality ?? .5) >= .35).length >= 2;
    const crowded = r-x > .8 || b-y > .55 || b > 1 - .25 * Math.min(1, height) || y < .04;
    const score = quality + .4 * Math.min(1, largest / .21) - Math.max(0, largest - .33)
      + (pair ? .32 : 0) - (crowded ? .35 : 0) - (used.has(photo.cover) ? .30 : 0)
      - (photo.categories.includes('pets') ? .12 : 0) - (largest < .10 ? .35 : 0);
    // Hold a good cover while more batches arrive, but only if it is still allowed.
    if (pinned?.key === key && pinned.version === crop.version && score >= .65) return { crop, score, photo };
    if (!best || score > best.score || (score === best.score &&
        (photo.taken > best.photo.taken || (photo.taken === best.photo.taken && key < best.crop.key)))) {
      best = { crop, score, photo };
    }
  }
  return best;
}

function plantRank(p: CatalogPhoto) {
  if (p.categories.some(tag => ['pets', 'people', 'food'].includes(tag))) return 0;
  return p.categories.length === 1 ? 2 : 1;
}

export function preferenceCovers(items: PreferenceItem[], catalog: CatalogPhoto[], groups: Groups,
  pending: boolean, previous: CoverOverrides = {}): CoverOverrides {
  const result: CoverOverrides = {};
  if (!catalog.length) return result;
  const photos = new Map(catalog.map(p => [p.key, p]));
  const people = items.find(item => item.id === peopleId && item.filters.includes('local_people'));
  if (people && catalog.some(p => p.categories.includes('people'))) {
    const winner = peopleCover(photos, groups, pending ? previous[peopleId] : undefined);
    if (winner && (!pending || winner.score >= .65)) result[peopleId] = winner.crop;
    else if (pending) result[peopleId] = null;
  }
  const plants = items.find(item => item.id === plantsId && item.filters.includes('local_plants'));
  const original = plants && catalog.find(p => p.cover === plants.avatar && p.categories.includes('plants'));
  if (original && plantRank(original) < 2) {
    let best = original;
    for (const source of groups.plantSources ?? []) {
      const p = photos.get(source.key);
      if (!p?.categories.includes('plants') || !(Math.abs(p.version - source.version) < 1)) continue;
      if (plantRank(p) > plantRank(best) || (best !== original && plantRank(p) === plantRank(best) &&
          (p.taken > best.taken || (p.taken === best.taken && p.key < best.key)))) best = p;
    }
    if (best !== original) result[plantsId] = { key: best.key, version: best.version, box: [0,0,1,1] };
    else if (pending) result[plantsId] = null;
  }
  return result;
}
