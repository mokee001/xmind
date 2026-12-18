import { stages, TRANSITION } from './timeline';

// Interpolate the colour, never the gradient's alpha. Crossfading two translucent
// gradients changes their combined coverage even when their colours are equal.
export function openingColorAt(ms: number) {
  let previous: string = stages[0].color;
  for (const stage of stages.slice(1)) {
    if (ms < stage.start) break;
    const progress = Math.min(1, Math.max(0, (ms - stage.start) / TRANSITION));
    if (progress < 1) {
      const channel = (offset: number) => Math.round(
        parseInt(previous.slice(offset, offset + 2), 16) * (1 - progress) +
        parseInt(stage.color.slice(offset, offset + 2), 16) * progress,
      ).toString(16).padStart(2, '0');
      return `#${channel(1)}${channel(3)}${channel(5)}`;
    }
    previous = stage.color;
  }
  return previous;
}
