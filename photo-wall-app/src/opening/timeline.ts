// Milliseconds measured against onboarding.mov. Figma supplies geometry/colors;
// the recording supplies the hold durations and sequence.
export const DURATION = 3660;
export const TRANSITION = 180;
export const stages = [
  { label: 'Ech', time: 300, start: 0, color: '#fdff44', node: '860:25043' },
  { label: 'Ech', time: 950, start: 620, color: '#fdff44', node: '860:24880' },
  { label: 'EchO', time: 1550, start: 1220, color: '#5c81e7', node: '860:24917' },
  { label: 'EchO0', time: 2150, start: 1820, color: '#d9f831', node: '860:25004' },
  { label: 'EchO0o', time: 2850, start: 2420, color: '#ffffff', node: '860:24955' },
  { label: '登录落版', time: DURATION, start: 3380, color: '#000000', node: '860:25115' },
] as const;
