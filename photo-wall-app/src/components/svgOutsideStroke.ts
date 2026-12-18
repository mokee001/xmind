/** Figma exports outside strokes as a double-width stroke plus a luminance
 * mask. Paint the opaque fill over that stroke instead: identical geometry,
 * without relying on native mask/Use inheritance for the visible outline. */
export function resolveOutsideStroke(xml: string) {
  const mask = xml.match(/<mask\b[\s\S]*?<\/mask>/);
  if (!mask) return xml;
  const maskId = mask[0].match(/\bid="([^"]+)"/)?.[1];
  const withoutMask = xml.replace(mask[0], '');
  const fillUse = withoutMask.match(/<use\b[^>]*\bfill="(#[a-fA-F0-9]{6})"[^>]*\/>/);
  const reference = fillUse?.[0].match(/(?:xlink:)?href="#([^"]+)"/)?.[1];
  if (!maskId || !fillUse || !reference) return xml;
  const definitions = [...xml.matchAll(/<path\b[^>]*\/>/g)];
  const definition = definitions.find(item => item[0].includes(`id="${reference}"`))?.[0];
  const outline = definitions.find(item => item[0].includes(`mask="url(#${maskId})"`))?.[0];
  const path = definition?.match(/\bd="([^"]+)"/)?.[1];
  // The mask punches out exactly the same opaque shape as the foreground fill.
  // Keep both source paths unchanged (their contour start points may differ).
  if (!path || !outline || !mask[0].includes(`href="#${reference}"`)) return xml;
  const stroke = outline.replace(` mask="url(#${maskId})"`, '');
  const fill = `<path d="${path}" fill="${fillUse[1]}"/>`;
  return withoutMask.replace(fillUse[0], '').replace(outline, stroke + fill);
}
