const photoReviewPolicy = 'apple-photo-review-v1';
const photoCategories = ['people', 'pets', 'food', 'nature', 'city', 'plants', 'daily'];

// The sole transport boundary: only a reviewed, derived file can reach upload().
async function withReviewedPhoto(uri, { review, active, upload, remove }) {
  const result = await review(uri);
  const prepared = typeof result?.uri === 'string' && result.uri.startsWith('file:') && result.uri !== uri ? result.uri : undefined;
  try {
    if (!active() || result?.policy !== photoReviewPolicy) return false;
    if (result.state === 'rejected') return 'excluded';
    if (result.state !== 'passed' || !prepared || !Array.isArray(result.categories) || !result.categories.length
      || result.categories.some(c => !photoCategories.includes(c))) return false;
    return await upload(prepared, { policy: photoReviewPolicy, state: 'passed', categories: [...new Set(result.categories)] });
  } finally { if (prepared) await remove(prepared); }
}

function applyUploadReviewPolicy(state) {
  if (state.photoReviewPolicy === photoReviewPolicy) return false;
  state.photoReviewPolicy = photoReviewPolicy;
  for (const row of Object.values(state.assets)) {
    // Recheck legacy uploads once. Rejected photos retire from the active source
    // manifest; confirmed photos are content-addressed on the server.
    delete row.uploadedVersion; delete row.retryAfter;
    row.excluded = row.asset.mediaType === 'video' || /\.gif$/i.test(row.asset.filename || '') || row.asset.mediaSubtypes?.includes('screenshot') || false;
  }
  state.revision++; delete state.manifest;
  return true;
}
module.exports = { photoReviewPolicy, photoCategories, withReviewedPhoto, applyUploadReviewPolicy };
