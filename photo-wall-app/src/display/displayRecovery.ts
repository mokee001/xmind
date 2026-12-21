import type { DisplayTask } from './displayStatus';

export type DisplayIssue = 'phone_offline' | 'photo_permission' | 'device_network' | 'device_unreachable' | 'response_timeout' | 'timeout' | 'service' | 'photos' | 'failed';
export type DisplayAction = 'publish' | 'network' | 'permission' | 'device' | 'device_network' | 'retry';
export const RECOVERY_WINDOW_MS = 45000;
export const RECEIPT_WINDOW_MS = 180000;
export const issueCopy: Record<DisplayIssue, { label: string; hint: string; action: DisplayAction }> = {
  phone_offline: { label: '连接网络', hint: '手机暂未联网', action: 'network' },
  photo_permission: { label: '开启相册权限', hint: '允许访问照片后继续', action: 'permission' },
  device_network: { label: '设置设备网络', hint: '请为设备连接 Wi-Fi', action: 'device_network' },
  device_unreachable: { label: '检查设备', hint: '请确认设备已开机', action: 'device' },
  response_timeout: { label: '重试投屏', hint: '暂未收到设备回应', action: 'retry' },
  timeout: { label: '重试投屏', hint: '这次等待较久，请重试', action: 'retry' },
  service: { label: '重试投屏', hint: '连接暂未恢复，请重试', action: 'retry' },
  photos: { label: '重试投屏', hint: '可用照片不足，请补充照片', action: 'retry' },
  failed: { label: '重试投屏', hint: '这次未完成，请重试', action: 'retry' },
};

export function displayIssue(error: unknown): DisplayIssue {
  const value = error as { code?: string | number; message?: string; status?: number };
  const code = String(value?.code || '');
  const message = typeof error === 'string' ? error : value?.message || '';
  if (code === 'phone_offline' || code === '-1009') return 'phone_offline';
  if (code === 'photo_permission' || /相册.*权限|照片访问权限|允许访问照片/.test(message)) return 'photo_permission';
  if (code === 'device_wifi_disconnected') return 'device_network';
  // Only explicit device evidence can report a device connection problem.
  if (code === 'device_offline') return 'device_unreachable';
  if (/照片不足|候选.*需要至少|没有.*照片|可用照片.*不足/.test(message)) return 'photos';
  if (/timeout|timed.?out|超时|abort|暂停|取消/i.test(message)) return 'timeout';
  if (/network|connection|connect.*lost|offline|internet|failed to fetch|网络|服务暂时|请求失败（5/i.test(message) || (value?.status || 0) >= 500 || code === 'display_task_busy') return 'service';
  return 'failed';
}

export function recoveryPatch(task: DisplayTask, error: unknown, outstanding: boolean, now = Date.now()): Partial<DisplayTask> {
  const issue = displayIssue(error);
  const actionable = ['phone_offline', 'photo_permission', 'device_network', 'device_unreachable'].includes(issue);
  const until = task.recoveryUntil ?? Math.min(task.deadlineAt, now + RECOVERY_WINDOW_MS);
  const attempts = (task.recoveryAttempts || 0) + 1;
  const retry = !actionable && (outstanding || issue === 'service' || issue === 'timeout') && attempts <= 3 && now < until;
  return {
    state: retry ? 'active' : 'failed', issue: outstanding && !actionable ? 'response_timeout' : issue,
    recoveryUntil: until, recoveryAttempts: attempts, retryAt: retry ? now + 15000 : undefined,
    autoResume: actionable, detail: issueCopy[outstanding && !actionable ? 'response_timeout' : issue].hint,
  };
}

export function receiptExpired(task: DisplayTask, acceptedAt?: number, now = Date.now()) {
  return now >= (task.recoveryUntil ?? ((acceptedAt || task.acceptedAt || task.startedAt) + RECEIPT_WINDOW_MS));
}

export function taskNeedsReceipt(task?: DisplayTask) {
  return !!task && task.state !== 'succeeded' && !task.publicationFailed &&
    (!!task.acceptedAt || task.state === 'uncertain' || task.issue === 'response_timeout');
}
