// Dependency-injected foreground queue. No UI, rendering, tokens, or fake timers.
// iOS suspension stops work; the next active session resumes confirmed progress.
async function runSelectionSync({ readPage, curate, upload, load, save, active, shouldStop = () => false,
  maxPages = 3, maxUploads = 72, recentOnly = false, requireConfirmedScan = false }) {
  const ledger = await load() || { after: null, pending: null, completed: false, seen: {} };
  ledger.seen ||= {};
  // A separate head-page queue cannot overwrite the historical cursor/pending batch.
  // Both lanes share confirmed versions, so a photo uploaded by either is skipped.
  const state = recentOnly ? (ledger.recent ||= { after: null, pending: null, completed: false }) : ledger;
  const persist = () => save(ledger);
  if (state.completed) { state.after = null; state.completed = false; }
  let uploaded = 0;
  for (let pageNumber = 0; pageNumber < maxPages && active(); pageNumber++) {
    if (shouldStop()) return false;
    if (!state.pending) {
      const page = await readPage(state.after);
      if (!active()) return false;
      const unreviewed = page.assets.filter(a => ledger.seen[a.id] !== (a.modificationTime || a.creationTime || 0));
      const { assets: result, reviewedIds } = await curate(unreviewed);
      if (!active()) return false;
      // A scoped album is not empty when a media type or iCloud asset
      // could not be checked. Leave this page resumable for the next scan.
      if (requireConfirmedScan && unreviewed.some(a => !reviewedIds.includes(a.id))) return false;
      // No minimum-count fallback: rejected photos never become upload candidates.
      state.pending = { assets: result, index: 0, after: page.endCursor,
                        hasNext: recentOnly ? false : page.hasNextPage };
      const selected = new Set(result.map(a => a.id));
      const reviewed = new Set(reviewedIds);
      for (const asset of unreviewed) {
        if (reviewed.has(asset.id) && !selected.has(asset.id)) ledger.seen[asset.id] = asset.modificationTime || asset.creationTime || 0;
      }
      await persist();
    }
    while (state.pending.index < state.pending.assets.length && active()) {
      if (shouldStop()) return false;
      const asset = state.pending.assets[state.pending.index];
      if (ledger.seen[asset.id] === (asset.modificationTime || asset.creationTime || 0)) {
        state.pending.index++;
        await persist();
        continue;
      }
      const confirmed = await upload(asset);
      if (requireConfirmedScan && confirmed !== true && confirmed !== 'excluded') return false;
      // Commit only a server-confirmed upload. Interrupted requests may retry;
      // server content-addressing makes that safe and idempotent.
      state.pending.index++;
      if (confirmed !== false) ledger.seen[asset.id] = asset.modificationTime || asset.creationTime || 0;
      await persist();
      if (shouldStop()) return false;
      if (++uploaded >= maxUploads) return false;
    }
    if (!active()) return false;
    state.after = state.pending.after;
    state.completed = !state.pending.hasNext;
    state.pending = null;
    await persist();
    if (state.completed) return true;
  }
  return false;
}
module.exports = { runSelectionSync };
