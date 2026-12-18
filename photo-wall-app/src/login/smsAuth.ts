import { provisionApiBase } from '../device/provisioningSession';
import { isValidPhone } from './phoneNumber';
import type { Challenge, LoginSession } from './authTypes';

export class LoginError extends Error {
  constructor(message: string, public status = 0, public code = '', public retryAfter = 0) { super(message); this.name = 'LoginError'; Object.setPrototypeOf(this, new.target.prototype); }
}
export async function authRequest(path: string, body: Record<string, string>, accessToken?: string, timeoutMs = 20000): Promise<any> {
  if (!provisionApiBase.startsWith('https://')) throw new LoginError('登录服务必须使用安全连接');
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), timeoutMs);
  try {
    const result = await fetch(`${provisionApiBase.replace(/\/+$/, '')}${path}`, {
      method: 'POST', headers: { 'Content-Type': 'application/json', ...(accessToken ? { Authorization: `Bearer ${accessToken}` } : {}) },
      body: JSON.stringify(body), signal: controller.signal,
    });
    const data = await result.json().catch(() => ({}));
    if (!result.ok) throw new LoginError(data.error || '登录服务暂时不可用，请稍后再试', result.status, data.code || '', Number(data.retry_after) || 0);
    return data;
  } catch (error) {
    if (controller.signal.aborted) throw new LoginError('请求超时，请检查网络后重试');
    if (error instanceof LoginError) throw error;
    throw new LoginError('无法连接登录服务，请检查网络');
  } finally { clearTimeout(timer); }
}
export function parseLoginSession(data: any, phone: string, now = Date.now()): LoginSession {
  if (data?.phone !== phone || !isValidPhone(phone) || typeof data.user_id !== 'string' || !data.user_id ||
      typeof data.access_token !== 'string' || data.access_token.length < 32 ||
      typeof data.account_token !== 'string' || data.account_token.length < 24 ||
      !Number.isFinite(data.expires_at) || data.expires_at * 1000 <= now) throw new LoginError('登录结果不完整，请重新获取验证码');
  return { version: 2, phone, userId: data.user_id, accessToken: data.access_token,
    expiresAt: data.expires_at * 1000, accountToken: data.account_token, apiBase: provisionApiBase };
}
export function createSmsAuth(request = authRequest, now = Date.now) {
  let challenge: Challenge | null = null;
  let sendRequest: { phone: string; id: string; createdAt: number } | null = null;
  let sending = false;
  let verifying = false;
  const cooldowns = new Map<string, number>();
  const resendAt = (phone: string) => cooldowns.get(phone) || 0;
  return {
    resendAt,
    async send(phone: string): Promise<Challenge> {
      if (!isValidPhone(phone)) throw new LoginError('请输入正确的11位手机号');
      if (sending) throw new LoginError('验证码正在发送，请稍候');
      if (now() < resendAt(phone)) throw new LoginError('请等待倒计时结束后再获取验证码', 429, 'sms_rate_limit', Math.ceil((resendAt(phone) - now()) / 1000));
      // A network retry within 60 s reuses its request ID and cannot send another SMS.
      if (!sendRequest || sendRequest.phone !== phone || now() - sendRequest.createdAt >= 60000) {
        sendRequest = { phone, id: `sms_${now().toString(36)}_${Math.random().toString(36).slice(2)}_${Math.random().toString(36).slice(2)}`, createdAt: now() };
      }
      sending = true;
      try {
        const data = await request('/api/auth/sms/send', { phone, request_id: sendRequest.id });
        if (typeof data.challenge_id !== 'string' || !data.challenge_id || !Number.isFinite(data.resend_after) || !Number.isFinite(data.expires_in) || data.expires_in <= 0) throw new LoginError('验证码发送结果不完整，请稍后重新获取');
        challenge = { id: data.challenge_id, phone, resendAt: now() + Math.max(0, data.resend_after) * 1000, expiresAt: now() + data.expires_in * 1000 };
        cooldowns.set(phone, challenge.resendAt);
        return { ...challenge };
      } catch (error) {
        if (error instanceof LoginError && error.retryAfter > 0) cooldowns.set(phone, now() + error.retryAfter * 1000);
        throw error;
      } finally { sending = false; }
    },
    async verify(phone: string, code: string, legacyAccountToken?: string): Promise<LoginSession> {
      if (!challenge || challenge.phone !== phone) throw new LoginError('请先获取验证码');
      if (now() >= challenge.expiresAt) throw new LoginError('验证码已过期，请重新获取');
      if (!/^[0-9]{6}$/.test(code)) throw new LoginError('请输入6位验证码');
      if (verifying) throw new LoginError('正在核验验证码，请稍候');
      verifying = true;
      try {
        const data = await request('/api/auth/sms/verify', { phone, code, challenge_id: challenge.id,
          ...(legacyAccountToken ? { legacy_account_token: legacyAccountToken } : {}) });
        const session = parseLoginSession(data, phone, now());
        challenge = null; sendRequest = null;
        return session;
      } finally { verifying = false; }
    },
  };
}
