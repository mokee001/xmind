export type LoginSession = {
  version: 2; phone: string; userId: string; accessToken: string;
  expiresAt: number; accountToken: string; apiBase: string;
};
export type Challenge = { id: string; phone: string; resendAt: number; expiresAt: number };
