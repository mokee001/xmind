export type StateTransition = 'push' | 'pop' | 'replace' | null;
// Help is a real pushed page; process steps replace one another so completed
// pairing/network operations cannot be reached again through navigation history.
export function stateTransition(current: string, target: string, base?: string, overlay?: string): StateTransition {
  if (current === target) return null;
  if (current === overlay || target === base) return 'pop';
  if (target === overlay || current === base) return 'push';
  return 'replace';
}
export function replacementDirection(current: string, target: string, pages: readonly string[]) {
  return pages.indexOf(target) < pages.indexOf(current) ? 'pop' as const : 'push' as const;
}
