/** Final safety net shared by every App Toast; system permission dialogs are untouched. */
export function normalizeToastMessage(input: unknown): string {
  const value = input as { message?: unknown; code?: unknown } | null;
  const raw = (typeof input === 'string' ? input : typeof value?.message === 'string' ? value.message : '').trim();
  const code = String(value?.code ?? '');
  // Preserve contextual Chinese messages (e.g. Wi-Fi connected but cloud unreachable).
  // Never show response bodies, stack traces or credential-bearing URLs.
  if (/<!doctype|<html|\bat\s+\S+\s*\([^)]*:\d+|https?:\/\/|"(?:error|detail|token)"\s*:/i.test(raw)) return '服务暂时不可用，请稍后重试';
  if (/[\u3400-\u9fff]/.test(raw)) return raw;
  if (/network|connection.*lost|connect.*lost|offline|internet|failed to fetch/i.test(raw) || ['-1005', '-1009'].includes(code)) return '网络连接中断，请联网后重试';
  if (/timed?\s*out|timeout/i.test(raw) || code === '-1001') return '请求超时，请稍后重试';
  if (/cancelled|canceled|abort/i.test(raw)) return '操作已取消';
  if (/unauthorized|unauthenticated|token.*expired/i.test(raw)) return '身份验证未通过，请检查登录或设备绑定';
  if (/forbidden|permission denied|not authorized/i.test(raw)) return '暂无操作权限，请检查授权状态';
  if (/not found/i.test(raw)) return '所需数据暂不可用，请刷新后重试';
  if (/too many requests|rate.?limit/i.test(raw)) return '操作过于频繁，请稍后重试';
  return '操作未完成，请重试';
}
export function toastDuration(message: string): number {
  return Math.min(7000, Math.max(3000, message.length * 120));
}
