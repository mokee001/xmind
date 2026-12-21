import { issueCopy, type DisplayIssue, type DisplayAction } from './displayRecovery';
import type { DailyTemplateMode } from './dailyTemplateModes';
export type DisplayPhase = 'idle' | 'syncing' | 'generating' | 'sending' | 'refreshing';
export type DisplaySource = 'automatic' | 'manual';
export type DisplayMode = 'auto' | 'manual' | 'test' | 'first' | 'pet' | 'default' | 'template' | DailyTemplateMode;
export type DisplayTask = {
  id: string; mode: DisplayMode; source: DisplaySource; phase: DisplayPhase;
  state: 'active' | 'paused' | 'uncertain' | 'failed' | 'succeeded';
  startedAt: number; updatedAt: number; deadlineAt: number; detail: string;
  issue?: DisplayIssue; recoveryUntil?: number; recoveryAttempts?: number; retryAt?: number; autoResume?: boolean; previewUri?: string;
  templateId?: string; bindingId?: string; acceptedAt?: number; retryOf?: string; publicationFailed?: boolean; generationFailed?: boolean;
};
export type DisplayStatus = { phase: DisplayPhase; source: DisplaySource; task?: DisplayTask };
const idle: DisplayStatus = { phase: 'idle', source: 'automatic' };
const statuses = new Map<string, DisplayStatus>();
const listeners = new Set<(phone: string, status: DisplayStatus) => void>();
export const getDisplayStatus = (phone: string) => statuses.get(phone) || idle;
export function setDisplayStatus(phone: string, phase: DisplayPhase, source = getDisplayStatus(phone).source, task = getDisplayStatus(phone).task) {
  const status = { phase, source, task }; statuses.set(phone, status);
  listeners.forEach(listener => listener(phone, status));
}
export function restoreTaskStatus(phone: string, task?: DisplayTask) {
  const status: DisplayStatus = { phase: task?.state === 'active' ? task.phase : 'idle', source: task?.source || 'automatic', task };
  statuses.set(phone, status);
  listeners.forEach(listener => listener(phone, status));
}
export function subscribeDisplayStatus(listener: (phone: string, status: DisplayStatus) => void) {
  listeners.add(listener); return () => { listeners.delete(listener); };
}
export function displayButtonLabel(status: DisplayStatus) {
  if (status.task && ['failed', 'paused', 'uncertain'].includes(status.task.state)) return issueCopy[status.task.issue || (status.task.state === 'uncertain' ? 'response_timeout' : 'failed')].label;
  switch (status.phase) {
    case 'syncing': return '正在准备照片';
    case 'generating': return '正在生成画面';
    case 'sending': return '正在发送画面';
    case 'refreshing': return '屏幕刷新中';
    default: return '更新投屏';
  }
}
export function displayAction(status: DisplayStatus): DisplayAction {
  if (status.task && ['failed', 'paused', 'uncertain'].includes(status.task.state)) return issueCopy[status.task.issue || 'failed'].action;
  return 'publish';
}
export function displayWaitInfo(status: DisplayStatus, now = Date.now()) {
  const task = status.task;
  if (!task || task.state === 'succeeded') return null;
  if (task.state !== 'active') {
    const hint = issueCopy[task.issue || (task.state === 'uncertain' ? 'response_timeout' : 'failed')].hint;
    return { detail: hint, time: '', hint };
  }
  const sent = task.phase === 'refreshing';
  const range = sent ? [30, 120] : task.mode === 'default' ? [60, 120] : task.mode === 'first' ? [60, 240] : task.mode === 'pet' ? [240, 480] : [120, 480];
  const spent = Math.max(0, (now - (sent ? task.acceptedAt || task.updatedAt : task.startedAt)) / 1000);
  const left = range.map(seconds => Math.max(1, Math.ceil((seconds - spent) / 60)));
  const estimate = spent >= range[1] ? '还需要一点时间' : left[0] === left[1] ? `预计还需约 ${left[1]} 分钟` : `预计还需约 ${left[0]}–${left[1]} 分钟`;
  return { detail: '', time: estimate, hint: sent ? '可离开 App' : '请保持 App 在前台' };
}
