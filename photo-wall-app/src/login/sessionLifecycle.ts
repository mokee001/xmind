import { authRequest, LoginError, parseLoginSession } from './smsAuth';
import { clearLogin, loadLoginSession, rememberLogin } from './loginSession';
// Session renewal is separate from local restoration: an offline launch does not log users out.
export async function refreshLoginSession(): Promise<boolean> {
  const session = await loadLoginSession();
  if (!session) return false;
  try {
    const data = await authRequest('/api/auth/session', { phone: session.phone }, session.accessToken);
    // Do not resurrect a session if the user logged out while the request was in flight.
    const current = await loadLoginSession();
    if (current?.accessToken !== session.accessToken) return !!current;
    await rememberLogin(parseLoginSession(data, session.phone));
    return true;
  } catch (error) {
    if (error instanceof LoginError && error.status === 401) {
      const current = await loadLoginSession();
      if (current?.accessToken === session.accessToken) { await clearLogin(); return false; }
      return !!current;
    }
    return true;
  }
}
export async function revokeLoginSession(): Promise<void> {
  const session = await loadLoginSession();
  if (session) await authRequest('/api/auth/logout', {}, session.accessToken, 5000).catch(() => {});
}
