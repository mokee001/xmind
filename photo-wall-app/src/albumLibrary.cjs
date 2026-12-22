// Durable, account-local inventory. Photos are acknowledged only after server confirmation.
const version = a => a.modificationTime || a.creationTime || 0;
const eligible = a => a.mediaType !== 'video' && !/\.gif$/i.test(a.filename || '') && !a.mediaSubtypes?.includes('screenshot');
function createLibrary() { return { schema: 1, assets: {}, removed: {}, lastFullScan: 0, revision: 0 }; }
function upsert(state, asset) {
  const old = state.assets[asset.id];
  state.assets[asset.id] = { ...old, asset, version: version(asset), retryAfter: old?.version === version(asset) ? old.retryAfter : 0, excluded: eligible(asset) ? (old?.version === version(asset) && old.excluded) : true };
  delete state.removed[asset.id];
}
function applyChanges(state, event) {
  state.revision++;
  for (const a of [...(event.insertedAssets || []), ...(event.updatedAssets || [])]) upsert(state, a);
  for (const a of event.deletedAssets || []) { state.removed[a.id] = true; delete state.assets[a.id]; }
  // A cursor belongs to a specific inventory. Permission/library changes invalidate it.
  state.scan = null; state.lastFullScan = 0;
}
async function inventoryBatch(state, { readPage, save, active, maxPages = 4, now = Date.now() }) {
  state.scan ||= { after: null, seen: {}, revision: state.revision };
  for (let i = 0; i < maxPages && active(); i++) {
    const scan = state.scan;
    const page = await readPage(scan.after);
    if (!active()) return false;
    for (const a of page.assets) { scan.seen[a.id] = true; upsert(state, a); }
    scan.after = page.endCursor;
    if (!page.hasNextPage) {
      // Never interpret an interrupted/partial scan as deletion.
      if (scan.revision === state.revision) {
        for (const id of Object.keys(state.assets)) if (!scan.seen[id]) { delete state.assets[id]; state.removed[id] = true; }
        state.lastFullScan = now;
      }
      state.scan = null;
      await save(state); return true;
    }
    await save(state);
  }
  return false;
}
function pendingAssets(state) {
  return Object.values(state.assets).filter(r => !r.excluded && r.uploadedVersion !== r.version)
    .sort((a,b) => (b.asset.creationTime || b.version) - (a.asset.creationTime || a.version)
      || b.version-a.version || a.asset.id.localeCompare(b.asset.id));
}
function libraryCounts(state) {
  const rows = Object.values(state.assets).filter(r => !r.excluded);
  return { uploaded: rows.filter(r => r.uploadedVersion === r.version).length,
    pendingUpload: rows.filter(r => r.uploadedVersion !== r.version).length,
    inventoryComplete: !!state.lastFullScan && !state.scan, pendingRemoval: Object.keys(state.removed).length };
}
async function uploadBatch(state, { upload, save, active, maxUploads = 8, transfers }) {
  const held = new Set(), waiting = new Map();
  if (transfers && active()) {
    const { entries, capacity } = await transfers.snapshot();
    const consumed = [];
    for (const entry of entries) {
      const row = state.assets[entry.asset];
      if (row && !row.excluded && row.version === entry.version && row.uploadedVersion !== row.version) {
        if (entry.status === 'waiting' && !transfers.staging) { waiting.set(entry.asset, entry.id); continue; }
        if (entry.status === 'queued' || entry.status === 'waiting') { held.add(entry.asset); continue; }
        if (entry.status === 'uploaded') { row.uploadedVersion = row.version; delete row.retryAfter; }
        else if (entry.status === 'excluded') row.excluded = true;
        else row.retryAfter = Date.now() + 60000;
      }
      // Also discard superseded edits, removed sources and duplicate receipts.
      consumed.push(entry.id);
    }
    if (consumed.length) {
      // Replaying a receipt is safe. Losing it before the checkpoint is not.
      await save(state);
      await transfers.finish(consumed);
    }
    if (transfers.staging) maxUploads = Math.min(maxUploads, Math.max(0, capacity - held.size));
  }
  if (!active()) return;
  const eligibleNow = row => !held.has(row.asset.id) && (!row.retryAfter || row.retryAfter <= Date.now());
  let pending = pendingAssets(state).filter(eligibleNow);
  if (transfers?.exchange) {
    // Offer a bounded backlog, even when URLSession has filled all its slots.
    // Share only the source ID and current version. Keep screen-only picks out.
    const items = pending.slice(0, 1200).map(row => ({ asset: row.asset.id, version: row.version }));
    let reports = [];
    try { reports = await transfers.exchange(items, maxUploads); }
    catch { /* Missing entitlements or unavailable PhotoKit: keep the normal transport. */ }
    let changed = false;
    for (const report of reports) {
      const row = state.assets[report.asset];
      if (!row || row.version !== report.version || row.excluded || row.uploadedVersion === row.version) continue;
      if (report.status === 'busy') { held.add(report.asset); continue; }
      if (report.status === 'uploaded') { row.uploadedVersion = row.version; delete row.retryAfter; }
      else if (report.status === 'excluded') row.excluded = true;
      else continue;
      changed = true;
    }
    if (changed) await save(state);
    pending = pending.filter(row => !row.excluded && row.uploadedVersion !== row.version && eligibleNow(row));
  }
  if (!active() || !maxUploads) return;
  // Process capture dates newest first; subsequent batches naturally reach history.
  const picked = pending.slice(0, maxUploads);
  for (const row of picked) {
    if (!active()) break;
    // A manual Drop can take over a stalled unsent file, e.g. Low Data Mode.
    // Reclaim only selected items, not the entire background queue.
    if (waiting.has(row.asset.id)) {
      await transfers.finish([waiting.get(row.asset.id)]);
      if (!active()) break;
    }
    const result = await upload(row.asset);
    if (result === 'full' || (!active() && result === false)) break;
    if (result === 'queued') continue; // system-owned; await a verified server receipt
    if (result === true) { row.uploadedVersion = row.version; delete row.retryAfter; }
    else if (result === 'excluded') row.excluded = true;
    else row.retryAfter = Date.now() + 5 * 60000;
    // false means temporarily unavailable (e.g. iCloud); retain for another batch.
    await save(state);
  }
}
function nextSourceInventory(state) {
  if (!state.lastFullScan || state.scan) return undefined;
  const assets = Object.keys(state.assets).filter(id => !state.assets[id].excluded).sort();
  const signature = JSON.stringify(assets);
  const revision = `${state.lastFullScan}-${state.revision}`;
  // Upload validation can exclude a source between manifest pages, and a head
  // scan can discover a new source without a PhotoKit change notification.
  // Restart the staged manifest whenever membership changes; never append a
  // different inventory to an already acknowledged offset.
  if (state.manifest?.revision !== revision || state.manifest?.signature !== signature) {
    state.manifest = { id: `${revision}-${Date.now()}-${Math.random().toString(36).slice(2)}`,
      revision, signature, offset: 0, complete: false };
  }
  if (state.manifest.complete) return undefined;
  return { id: state.manifest.id, offset: state.manifest.offset, total: assets.length,
    assets: assets.slice(state.manifest.offset, state.manifest.offset + 500) };
}
module.exports = { createLibrary, applyChanges, inventoryBatch, uploadBatch, libraryCounts, upsert, pendingAssets, nextSourceInventory };
