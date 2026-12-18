import { DEVICE_LOCAL } from '../login/loginSession';
export type SessionEntry = { phone: string | null; screen: 'Opening' | 'Guide' | 'Home' };
// Saved guide progress never grants login or redirects a restored account.
// Guide is entered explicitly through settings, not by restoring a launch.
export function sessionEntry(identity: string | null): SessionEntry {
  const phone = identity && identity !== DEVICE_LOCAL ? identity : null;
  return { phone, screen: phone ? 'Home' : 'Opening' };
}
