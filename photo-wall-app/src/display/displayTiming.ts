import * as FileSystem from 'expo-file-system/legacy';

export type TimingDetails = {
  templateId?: string; durationMs?: number; revision?: string; outcome?: 'ok' | 'error';
  preparationId?: string; cacheHit?: boolean; selectionMs?: number; renderMs?: number; totalMs?: number;
  petCandidateCount?: number; selectedCount?: number;
  petReason?: 'no_eligible' | 'pending' | 'analysis_failed' | 'invalid_plan';
};
export const timingNow = () => globalThis.performance?.now?.() ?? Date.now();
export const newTimingId = () => `echo-${Date.now().toString(36)}-${Math.random().toString(36).slice(2, 10)}`;
let writes: Promise<void> = Promise.resolve();

// A bounded local diagnostic journal; no photos, phone numbers, tokens or error text.
export function recordTiming(directory: string, id: string, event: string, details: TimingDetails = {}) {
  const record = { id, event, atMs: Date.now(), ...details };
  const path = `${directory}display-timings.json`;
  writes = writes.then(async () => {
    const saved = (await FileSystem.getInfoAsync(path)).exists ? JSON.parse(await FileSystem.readAsStringAsync(path)) : [];
    const records = Array.isArray(saved) ? saved : [];
    await FileSystem.writeAsStringAsync(path, JSON.stringify([...records.slice(-399), record]));
  }).catch(() => { /* Timing must not interrupt display or retry a publication. */ });
  return writes;
}

export function createDisplayTiming(directory: string, id = newTimingId()) {
  const mark = (event: string, details?: TimingDetails) => recordTiming(directory, id, event, details);
  return {
    id, mark,
    async measure<T>(event: string, work: () => Promise<T>): Promise<T> {
      const start = timingNow();
      try {
        const result = await work();
        await mark(event, { durationMs: Math.round(timingNow() - start), outcome: 'ok' });
        return result;
      } catch (error) {
        await mark(event, { durationMs: Math.round(timingNow() - start), outcome: 'error' });
        throw error;
      }
    },
  };
}
