import type { PhotoPreferences, PreferenceItem } from './photoPreferences';

export type CatalogPhoto = {
  key: string; sha: string; version: number; taken: number; cover: string; categories: string[]; people: string[];
};
type Face = { model?: string; print: number[]; quality: number; box: number[] };
export type Scan = { key: string; version: number; taken: number; lat?: number; lon?: number; flags: string[]; faces: Face[] };
export type RecordPhoto = CatalogPhoto & Omit<Scan, 'version'>;
export type Relation = 'family' | 'friend' | 'none';
export type Edits = {
  owners: Record<string, string>; relations: Record<string, Relation>; aliases: Record<string, string>;
};
export const emptyEdits = (): Edits => ({ owners: {}, relations: {}, aliases: {} });
export type Member = { version: number; face: string; key: string; avatar: string; box: number[]; quality?: number };
export type Person = PreferenceItem & {
  similar: string[]; members: Member[]; confirmed?: Relation; suggestion?: Relation; visible: boolean;
};
export type Groups = {
  people: Person[]; topics: PreferenceItem[]; aliases: Record<string, string>;
  plantSources?: Pick<CatalogPhoto, 'key' | 'version'>[];
};
export type Edit = { type: 'relation'; who: string; value?: Relation }
  | { type: 'merge'; who: string; other: string; additional?: string[] }
  | { type: 'split' | 'hide'; who: string; face: string };

export function resolveId(id: string, aliases: Record<string, string>) {
  const seen = new Set<string>();
  while (aliases[id] && !seen.has(id)) { seen.add(id); id = aliases[id]; }
  return id;
}

export function editPeople(groups: Groups, saved: Edits, edit: Edit): Edits {
  const a = groups.people.find(p => p.id === edit.who);
  if (!a) throw new Error('人物已更新，请重新选择');
  const owners = { ...saved.owners }, relations = { ...saved.relations }, aliases = { ...saved.aliases };
  for (const m of a.members) owners[m.face] = a.id;
  if (edit.type === 'relation') {
    if (edit.value) relations[a.id] = edit.value;
    else delete relations[a.id];
  } else if (edit.type === 'merge') {
    const keys = new Set(a.members.map(m => m.key));
    const labels = new Set<Relation>();
    if (relations[a.id]) labels.add(relations[a.id]);
    for (const id of new Set([edit.other, ...(edit.additional || [])])) {
      const b = groups.people.find(p => p.id === id);
      if (!b || a.id === id || b.members.some(m => keys.has(m.key))) {
        throw new Error('同一张照片中的不同人物不能合并');
      }
      for (const m of b.members) { owners[m.face] = a.id; keys.add(m.key); }
      if (relations[id]) labels.add(relations[id]);
      delete relations[id]; aliases[id] = a.id;
    }
    // Conflicting corrections need a new confirmation, regardless of selection order.
    if (labels.size === 1) relations[a.id] = [...labels][0];
    else delete relations[a.id];
  } else {
    if (!a.members.some(m => m.face === edit.face)) throw new Error('人物已更新，请重新选择');
    if (edit.type === 'split' && a.members.length < 2) return saved;
    // Never repurpose an existing preference ID for the face being removed.
    owners[edit.face] = edit.type === 'hide' ? 'hidden' : 'moment-person-split-' + edit.face + '-' + (Object.keys(aliases).length + 1);
  }
  return { owners, relations, aliases };
}

const day = 86400000, hour = day / 24;
const unique = <T,>(items: T[]) => [...new Set(items)];
type Observation = { face: string; photo: RecordPhoto; model?: string; vector: number[]; quality: number; box: number[]; hint?: string; score: number };
type Cluster = { id: string; rows: Observation[]; fixed: boolean; shots: Set<string> };

function distance(a: Observation, b: Observation) {
  if (a.model !== b.model || !a.vector.length || a.vector.length !== b.vector.length) return Infinity;
  if (a.model === 'sface-v1') {
    // Core ML returns unit vectors. Smaller cosine distance means a closer match.
    if (a.vector.length !== 128) return Infinity;
    let dot = 0;
    for (let i = 0; i < 128; i++) dot += a.vector[i] * b.vector[i];
    return Number.isFinite(dot) ? Math.max(0, 1 - dot) : Infinity;
  }
  let d = 0;
  for (let i = 0; i < a.vector.length; i++) {
    const delta = a.vector[i] - b.vector[i]; d += delta * delta;
    if (d > .81) return Infinity;
  }
  return Math.sqrt(d);
}

function faceId(photo: RecordPhoto, face: Face) {
  return photo.sha.slice(0, 32) + '-' + face.box.map(v => Math.round(v * 500)).join('_');
}
function observations(photos: RecordPhoto[]) {
  const result: Observation[] = [];
  for (const photo of photos) {
    for (const face of photo.faces) {
      const [x, y, r, b] = face.box;
      const area = (r - x) * (b - y);
      // A photo-level hint cannot identify which face belongs to a person in a group shot.
      const hint = photo.faces.length === 1 && photo.people.length === 1 ? photo.people[0] : undefined;
      result.push({ face: faceId(photo, face), photo, model: face.model, vector: face.print, quality: face.quality,
        box: face.box, hint, score: face.quality + Math.min(.35, Math.sqrt(area)) - .09 * (photo.faces.length - 1) });
    }
  }
  return result.sort((a, b) => b.score - a.score || a.face.localeCompare(b.face));
}

// Keep a small gallery of independent views. A close pair cannot pull two unrelated
// groups together through a chain of marginal matches, or override an explicit split.
function affinity(row: Observation, cluster: Cluster) {
  if (cluster.shots.has(row.photo.sha)) return Infinity;
  const gallery = cluster.rows.slice(0, row.model === 'sface-v1' ? 24 : 6).filter(r => row.model === r.model);
  if (!gallery.length) return Infinity;
  const ds = gallery.map(r => distance(row, r)).sort((a,b) => a-b);
  const hinted = row.hint && gallery.some(r => row.hint === r.hint);
  if (row.model === 'sface-v1') {
    // Require more evidence than a single verification pair in a large library.
    // A second view can corroborate a change in pose, but a hint alone never suffices.
    if (ds[0] > .76 || (ds.length > 1 && ds[1] > .77)) return Infinity;
    // Two adjacent poses must not form a chain through a largely unrelated gallery.
    if (ds.length >= 3 && ds[Math.floor(ds.length / 2)] > .85) return Infinity;
    if (ds[0] <= .61 && ds[1] <= .63) return ds[0] - .08;
    if (hinted && ds[0] <= .58) return ds[0] - .05;
    return ds[0];
  }
  if (hinted && ds[0] <= .54) return ds[0] * .60;
  if (ds[0] > .65 || (ds.length > 1 && ds[1] > .55)) return Infinity;
  if (ds.length > 1 && ds[1] <= .46) return ds[0] * .85;
  return ds[0];
}

function clusterFaces(rows: Observation[], edits: Edits, prior: Record<string, string>) {
  const clusters = new Map<string, Cluster>(), aliases = { ...edits.aliases };
  // Keep only the nearest competing views for review, never export their distances.
  const neighbors = new Map<Cluster, Map<Cluster,number>>();
  function remember(a: Cluster, b: Cluster, d: number) {
    if (!Number.isFinite(d)) return;
    const list = neighbors.get(a) || new Map<Cluster,number>();
    list.set(b, Math.min(d, list.get(b) ?? Infinity));
    if (list.size > 6) list.delete([...list].sort((x,y) => y[1]-x[1])[0][0]);
    neighbors.set(a,list);
  }
  function add(id: string, row: Observation, fixed: boolean) {
    const c = clusters.get(id) || { id, rows: [] as Observation[], fixed, shots: new Set<string>() };
    c.rows.push(row); c.shots.add(row.photo.sha); clusters.set(id, c); return c;
  }
  for (const row of rows) {
    const owner = edits.owners[row.face];
    if (owner && owner !== 'hidden') add(resolveId(owner, aliases), row, true);
  }
  for (const row of rows) {
    if (edits.owners[row.face]) continue;
    let nearest = Infinity, second = Infinity, best: Cluster | undefined;
    const identity = row.model === 'sface-v1';
    const views: [Cluster, number][] = [];
    for (const c of clusters.values()) {
      const d = affinity(row, c);
      if (identity && Number.isFinite(d)) views.push([c,d]);
      if (d < nearest) { second = nearest; nearest = d; best = c; }
      else if (d < second) second = d;
    }
    const accepted = identity
      ? nearest <= .53 && (second - nearest >= .06 || nearest <= .34)
      : nearest <= .35 && (second - nearest >= .045 || nearest < .22);
    let id = 'moment-person-' + row.face;
    while (clusters.has(id)) id += '-new';
    const c = add(accepted && best ? best.id : id, row, false);
    if (identity) {
      // Keep competing matches even if this face joined an existing group. A later
      // portrait may be the first one that connects two otherwise distant poses.
      for (const [other, d] of views) if (other !== c) { remember(c, other, d); remember(other, c, d); }
    } else if (best && c !== best) { remember(c, best, nearest); remember(best, c, nearest); }
  }
  // A second pass recovers a change in pose when there are independent corroborating
  // views. Never bridge two singletons on a borderline score or rejoin a manual split.
  for (const [a, near] of neighbors) {
    if (!clusters.has(a.id) || a.fixed || a.rows[0].model === 'sface-v1') continue;
    const sorted = [...near].filter(([c]) => clusters.has(c.id)).sort((x,y) => x[1]-y[1]);
    const b = sorted[0]?.[0];
    if (!b || b.fixed || sorted[0][1] > .40 || (sorted[1]?.[1] ?? Infinity)-sorted[0][1] < .055
        || a.rows.length + b.rows.length < 3 || b.rows.some(r => a.shots.has(r.photo.sha))) continue;
    const cross = a.rows.slice(0,4).flatMap(r => b.rows.slice(0,4).map(s => distance(r,s))).sort((x,y) => x-y);
    if (cross[1] > .415 || cross[Math.floor(cross.length/2)] > .45) continue;
    for (const row of b.rows) { a.rows.push(row); a.shots.add(row.photo.sha); }
    clusters.delete(b.id);
  }
  consolidateIdentities(clusters, neighbors);
  revisitPortraits(clusters);
  // Carry a saved identity across a change of cover. If a prior group splits,
  // only its strongest overlapping successor is eligible for that identity.
  const used = new Set([...clusters.values()].filter(c => c.fixed).map(c => c.id));
  const ordered = [...clusters.values()].sort((a,b) => b.rows.length - a.rows.length);
  const winner = new Map<string, { cluster: Cluster; overlap: number }>();
  for (const c of ordered) {
    const overlap = new Map<string,number>();
    for (const row of c.rows) {
      const old = resolveId(prior[row.face] || '', aliases);
      if (!old) continue;
      const count = (overlap.get(old) || 0) + 1;
      overlap.set(old, count);
      if (count > (winner.get(old)?.overlap || 0)) winner.set(old, { cluster: c, overlap: count });
    }
  }
  for (const c of ordered) {
    const votes = new Map<string, number>();
    for (const row of c.rows) {
      const old = resolveId(prior[row.face] || '', aliases);
      if (old && !used.has(old) && winner.get(old)?.cluster === c) votes.set(old, (votes.get(old) || 0) + 1);
    }
    const previous = [...votes.keys()].sort((a,b) => votes.get(b)! - votes.get(a)!);
    if (!c.fixed && previous.length) c.id = previous[0];
    if (!c.fixed) {
      while (used.has(c.id) || aliases[c.id] || (winner.has(c.id) && winner.get(c.id)?.cluster !== c)) c.id += '-new';
    }
    used.add(c.id);
    for (const id of previous) if (id !== c.id && votes.get(id)! >= 2) { aliases[id] = c.id; used.add(id); }
  }
  const similar = (c: Cluster) => [...(neighbors.get(c) || [])].filter(([other]) => ordered.includes(other))
    .sort((a,b) => a[1]-b[1]).map(([other]) => other.id);
  return { ordered, aliases, similar };
}

function suggest(rows: Observation[], trips: Set<string>): Relation | undefined {
  const times = rows.map(r => r.photo.taken).filter(t => t > 0);
  const span = Math.max(...times) - Math.min(...times);
  const days = (subset: Observation[]) => unique(subset.filter(r => r.photo.taken > 0).map(r => Math.floor(r.photo.taken / day))).length;
  const together = rows.filter(r => r.photo.faces.length > 1);
  if (days(together) < 2 || span < 14 * day) return;
  const ordinary = rows.filter(r => !trips.has(r.photo.key) && (r.photo.flags.includes('home') || (!r.photo.flags.length && r.photo.categories.includes('daily'))));
  if (days(rows) >= 8 && span >= 90 * day && days(ordinary) >= 4 && days(together) >= 3) return 'family';
  if (days(rows) >= 3 && days(together.filter(r => trips.has(r.photo.key) || r.photo.flags.some(flag => ['travel', 'celebrations', 'shows'].includes(flag))
    || r.photo.categories.some(c => ['food', 'nature', 'city'].includes(c)))) >= 2) return 'friend';
}

const located = (p: RecordPhoto) => Number.isFinite(p.lat) && Number.isFinite(p.lon);
function km(a: RecordPhoto, b: RecordPhoto) {
  const rad = Math.PI / 180;
  const d = Math.sin((a.lat! - b.lat!) * rad / 2) ** 2 + Math.cos(a.lat! * rad) * Math.cos(b.lat! * rad)
    * Math.sin((a.lon! - b.lon!) * rad / 2) ** 2;
  return 12742 * Math.asin(Math.sqrt(Math.min(1, d)));
}

function moments(photos: RecordPhoto[]) {
  const sorted = photos.filter(p => p.taken > 0).sort((a,b) => a.taken-b.taken);
  const regions = new Map<string, { center: RecordPhoto; days: Set<number>; first: number; last: number }>();
  for (const p of sorted.filter(located)) {
    const k = [p.lat, p.lon].join(',');
    const region = regions.get(k) || { center: p, days: new Set<number>(), first: p.taken, last: p.taken };
    region.days.add(Math.floor(p.taken/day)); region.last = p.taken; regions.set(k, region);
  }
  // A burst of holiday photos must not be mistaken for the user's usual location.
  const base = [...regions.values()].filter(r => r.days.size >= 3 && r.last-r.first >= 14*day)
    .sort((a,b) => b.days.size - a.days.size || (b.last-b.first)-(a.last-a.first))[0]?.center;
  const trips = new Set<string>(), events = new Set<string>();
  function windows(rows: RecordPhoto[], gap: number, max: number, visit: (rows: RecordPhoto[]) => void) {
    let batch: RecordPhoto[] = [];
    for (const p of rows) {
      const last = batch[batch.length-1];
      if (last && (p.taken-last.taken > gap || p.taken-batch[0].taken > max ||
          (located(last) && located(p) && km(last,p) > (gap < day ? 30 : 500)))) { visit(batch); batch = []; }
      batch.push(p);
    }
    if (batch.length) visit(batch);
  }
  const away = (p: RecordPhoto) => !!base && located(p) && km(p,base) >= 80;
  windows(sorted.filter(p => away(p) || p.flags.includes('travel')), 36*hour, 21*day, rows => {
    if (rows.length >= 2 && rows[rows.length-1].taken - rows[0].taken >= 30*60000 &&
        (rows.filter(away).length >= 2 || rows.filter(r => r.flags.includes('travel')).length >= 2))
      rows.forEach(r => trips.add(r.key));
  });
  windows(sorted, 2*hour, 6*hour, rows => {
    const marked = rows.filter(p => p.flags.includes('celebrations') || p.flags.includes('shows'));
    const gathering = rows.filter(p => p.faces.length >= 2);
    if (marked.length >= 2 || (marked.length && rows.length >= 2 && gathering.length)
      || (gathering.length >= 2 && rows.some(p => p.categories.includes('food')) &&
        rows[rows.length-1].taken-rows[0].taken >= 10*60000)) rows.forEach(p => events.add(p.key));
    else marked.forEach(p => events.add(p.key));
    if (rows.some(p => trips.has(p.key))) rows.filter(p => !located(p) || !base || away(p)).forEach(p => trips.add(p.key));
  });
  return { trips, events };
}

export function groupMoments(records: RecordPhoto[], edits: Edits = emptyEdits(), prior: Record<string, string> = {}): Groups {
  const photos = [...new Map(records.map(p => [p.sha, p])).values()].map(p => ({
    ...p, people: p.faces.length === 1 ? p.people : [], faces: p.categories.includes('pets') && !p.categories.includes('people') ? [] : p.faces.filter(f => {
      const [x,y,r,b] = f.box;
      return (r-x)*(b-y) > .00075 && f.quality >= .12 && f.print.length && edits.owners[faceId(p,f)] !== 'hidden';
    }),
  }));
  const { trips, events } = moments(photos);
  const { ordered, aliases, similar } = clusterFaces(observations(photos), edits, prior);
  const people: Person[] = ordered.map((c, i) => {
    const members = c.rows.sort((a,b) => b.score-a.score).map(r => ({ version: r.photo.version, face: r.face, key: r.photo.key, avatar: r.photo.cover, box: r.box, quality: r.quality }));
    const confirmed = edits.relations[c.id], suggestion = suggest(c.rows, trips);
    const visible = members.length >= 2 || confirmed === 'family' || confirmed === 'friend';
    return { id: c.id, similar: similar(c), kind: 'person', label: '人物 ' + (i+1), count: members.length, avatar: members[0].avatar,
      filters: ['local_people'], members, confirmed, suggestion, visible };
  });
  const topics: PreferenceItem[] = [];
  function topic(id: string, label: string, keys: Set<string>) {
    const rows = photos.filter(p => keys.has(p.key)).sort((a,b) => b.taken-a.taken);
    if (rows.length) topics.push({ id: 'moment-' + id, kind: 'topic', label, count: rows.length,
      avatar: rows[0].cover, filters: id === 'trips' ? ['travel'] : id === 'events' ? ['group'] : ['local_people'] });
  }
  topic('trips', '旅行足迹', trips);
  topic('events', '聚会与活动', events);
  for (const relation of ['family', 'friend'] as const) {
    const keys = new Set(people.filter(p => p.confirmed === relation).flatMap(p => p.members.map(m => m.key)));
    topic(relation, relation === 'family' ? '家人' : '朋友', keys);
  }
  // Only approved, currently accessible records may replace a category's default cover.
  const plantSources = photos.filter(p => p.categories.includes('plants')).map(({ key, version }) => ({ key, version }));
  return { people, topics, aliases, plantSources };
}

export const isMoment = (item: PreferenceItem) => item.id.startsWith('moment-');
export function resolveMoments(preferences: PhotoPreferences, groups: Groups): PhotoPreferences {
  const available = [...groups.people.filter(p => p.visible), ...groups.topics];
  const selected = preferences.selected.map(item => {
    if (!isMoment(item)) return item;
    const next = available.find(p => p.id === resolveId(item.id, groups.aliases));
    return next || item;
  });
  return { version: 2, selected: [...new Map(selected.map(p => [p.id, p])).values()] };
}


// Resolve ambiguous pairs only when independent photos support the match on
// both sides. Re-evaluate the enlarged gallery before considering another join.
function consolidateIdentities(clusters: Map<string, Cluster>, neighbors: Map<Cluster, Map<Cluster,number>>) {
  const possible = (a: Cluster, b: Cluster) =>
    clusters.get(b.id) === b && a !== b && !(a.fixed && b.fixed)
    && !b.rows.some(r => a.shots.has(r.photo.sha));
  const candidates: { a: Cluster; b: Cluster; score: number }[] = [];
  for (const [a, near] of neighbors) {
    if (!a.rows.some(r => r.model === 'sface-v1')) continue;
    for (const [b, score] of near) if (score <= .63 && possible(a,b)) candidates.push({ a, b, score });
  }
  for (let { a, b } of candidates.sort((x,y) => x.score - y.score)) {
    if (clusters.get(a.id) !== a || !possible(a,b)) continue;
    if (b.fixed || (!a.fixed && b.rows.length > a.rows.length)) [a,b] = [b,a];
    const gallery = (c: Cluster) => c.rows.filter(r => r.model === 'sface-v1').slice(0,6);
    const left = gallery(a), right = gallery(b);
    if (!left.length || !right.length || left.length + right.length < 3) continue;
    const matrix = left.map(r => right.map(s => distance(r,s)));
    const cross = matrix.flat().sort((x,y) => x-y);
    if (cross[0] > .59 || cross[1] > .63 || cross[Math.floor(cross.length/2)] > .66) continue;
    if (matrix.filter(row => Math.min(...row) <= .63).length < Math.min(2,left.length)
      || right.filter((_,j) => matrix.some(row => row[j] <= .63)).length < Math.min(2,right.length)) continue;
    // Avoid picking a side if a third plausible identity is just as close.
    const contested = (x: Cluster, y: Cluster) => [...(neighbors.get(x) || [])]
      .some(([other, d]) => other !== y && possible(x,other) && d <= cross[0] + .035);
    if (cross[0] > .46 && (contested(a,b) || contested(b,a))) continue;
    for (const row of b.rows) { a.rows.push(row); a.shots.add(row.photo.sha); }
    clusters.delete(b.id);
  }
}

// The first portrait of a person can arrive before any matching pose. Recheck
// singletons against mature galleries, including views beyond the first six.
// Freeze the reference photos for this pass so a rescue cannot cause a cascade.
function revisitPortraits(clusters: Map<string, Cluster>) {
  const galleries = [...clusters.values()].filter(c => c.rows.length >= 2)
    .map(c => ({ c, views: c.rows.slice(0,32).filter(r => r.model === 'sface-v1') }));
  for (const single of clusters.values()) {
    const row = single.rows[0];
    if (single.fixed || single.rows.length !== 1 || row.model !== 'sface-v1') continue;
    let best: Cluster | undefined, top = -Infinity, runnerUp = -Infinity;
    for (const { c, views } of galleries) {
      if (c.shots.has(row.photo.sha) || views.length < 2) continue;
      const sim = views.map(view => 1 - distance(row,view)).sort((a,b) => b-a);
      const median = sim[Math.floor(sim.length/2)];
      if (median < .18 || sim[1] < .26) continue;
      const supported = (sim[0] >= .53 && sim[1] >= .32)
        || (sim[0] >= .44 && sim[2] >= .37 && median >= .26);
      const score = .55 * sim[0] + .3 * sim[1] + .15 * median;
      if (score > top) {
        runnerUp = top; top = score; best = supported ? c : undefined;
      } else runnerUp = Math.max(runnerUp,score);
    }
    if (!best || top - runnerUp < .06) continue;
    best.rows.push(row); best.shots.add(row.photo.sha);
    clusters.delete(single.id);
  }
}
