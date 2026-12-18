export type FirstCandidate = { id: string; category?: string; score?: number; visualHash?: string; burstId?: string; creationTime?: number };

function similar(a: FirstCandidate, b: FirstCandidate) {
  if (a.id === b.id || (a.burstId && a.burstId === b.burstId)) return true;
  if (!a.visualHash || !b.visualHash || !/^[01]{64}$/.test(a.visualHash) || !/^[01]{64}$/.test(b.visualHash)) return false;
  let distance = 0;
  for (let i = 0; i < 64; i++) if (a.visualHash[i] !== b.visualHash[i]) distance++;
  return distance <= 5;
}
export function selectFirstPhotos(candidates: FirstCandidate[], maximum = 8): FirstCandidate[] {
  const groups = new Map<string, FirstCandidate[]>();
  for (const candidate of [...candidates].sort((a,b) => (b.score || 0) - (a.score || 0))) {
    const category = candidate.category || 'other';
    if (!groups.has(category)) groups.set(category, []);
    groups.get(category)!.push(candidate);
  }
  const selected: FirstCandidate[] = [];
  // Round-robin categories, skipping burst/visual duplicates across all pages.
  while (selected.length < maximum && [...groups.values()].some(group => group.length)) {
    for (const group of groups.values()) {
      let candidate: FirstCandidate | undefined;
      while ((candidate = group.shift())) {
        if (!selected.some(previous => similar(previous, candidate!))) { selected.push(candidate); break; }
      }
      if (selected.length === maximum) break;
    }
  }
  return selected;
}
export function hasFirstPhotoDiversity(candidates: FirstCandidate[]) {
  const selected = selectFirstPhotos(candidates);
  const counts = new Map<string, number>();
  for (const item of selected) counts.set(item.category || 'other', (counts.get(item.category || 'other') || 0) + 1);
  return selected.length === 8 && [...counts.keys()].filter(category => category !== 'other').length >= 4 && Math.max(...counts.values()) <= 3;
}
