import { issueCopy, petSelectionIssue } from './displayRecovery';

// Keep raw provider/native errors out of user-facing task details and Toasts.
export function displayFailureMessage(error: unknown, uncertain = false): string {
  if (uncertain) return '暂未收到设备回应';
  const value = error as { message?: unknown; code?: unknown } | null;
  const raw = typeof error === 'string' ? error : typeof value?.message === 'string' ? value.message : '';
  const petIssue = petSelectionIssue(String(value?.code || ''), raw);
  if (petIssue) return issueCopy[petIssue].hint;
  if (/宠物照片仍待确认|当前宠物照片的身份或抠图尚无法确认/.test(raw)) return '宠物照片暂不满足模板要求，请换一组照片';
  if (/network|connection.*lost|connect.*lost|offline|internet|无法连接.*网络|网络连接.*中断/i.test(raw) || [-1005, -1009, '-1005', '-1009'].includes(value?.code as never)) return '网络连接中断，请联网后重试';
  if (/timed?\s*out|timeout|超时/i.test(raw) || value?.code === -1001) return '请求超时，请稍后重试';
  if (/cancelled|canceled|abort|已暂停|已取消/i.test(raw)) return '这次等待较久，请重试';
  // Unknown English/native diagnostics are retained by the original thrown error,
  // but never shown directly to the user.
  if (/相册.*权限|照片访问权限/.test(raw)) return '允许访问照片后继续';
  if (/照片不足|候选.*需要至少|没有.*照片/.test(raw)) return '可用照片不足，请补充照片';
  return '这次未完成，请重试';
}

export function shouldNotifyDisplayFailure(mode: string, previous: string, message: string) {
  // Suppress repeated automatic polling errors, not a new explicit user attempt.
  return mode !== 'auto' || previous !== message;
}
