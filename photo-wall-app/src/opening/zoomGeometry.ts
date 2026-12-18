export function openingZoomFrame(progress: number, target: number, layout: {
  width: number; height: number; x: number; y: number; pivotX: number; pivotY: number;
}) {
  const p = Math.max(0, Math.min(1, progress));
  const times = [0, .18, .56, .78, 1];
  const sizes = [1, 2.2, 18, target, target];
  const segment = Math.min(3, times.findIndex((_, i) => i < 4 && p <= times[i + 1]));
  const index = Math.max(0, segment);
  const fraction = (p - times[index]) / (times[index + 1] - times[index]);
  const zoom = sizes[index] + (sizes[index + 1] - sizes[index]) * fraction;
  const center = Math.min(1, p / .18);
  const cx = layout.x + layout.pivotX + (layout.width / 2 - layout.x - layout.pivotX) * center;
  const cy = layout.y + layout.pivotY + (layout.height / 2 - layout.y - layout.pivotY) * center;
  return { zoom, cx, cy };
}
