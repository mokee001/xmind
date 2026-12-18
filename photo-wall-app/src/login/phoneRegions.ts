import { isValidPhone } from './phoneNumber';

export type PhoneRegion = { id: string; name: string; code: string; flag: string; maxLength: number; smsEnabled: boolean };
// PNVS currently sends only to mainland China. Enable other regions only after
// an international provider and region-scoped account identity are connected.
export const phoneRegions: PhoneRegion[] = [
  { id: 'CN', name: '中国大陆', code: '86', flag: '🇨🇳', maxLength: 11, smsEnabled: true },
  { id: 'HK', name: '中国香港', code: '852', flag: '🇭🇰', maxLength: 8, smsEnabled: false },
  { id: 'MO', name: '中国澳门', code: '853', flag: '🇲🇴', maxLength: 8, smsEnabled: false },
  { id: 'TW', name: '中国台湾', code: '886', flag: '🇹🇼', maxLength: 10, smsEnabled: false },
  { id: 'US', name: '美国', code: '1', flag: '🇺🇸', maxLength: 10, smsEnabled: false },
  { id: 'CA', name: '加拿大', code: '1', flag: '🇨🇦', maxLength: 10, smsEnabled: false },
  { id: 'GB', name: '英国', code: '44', flag: '🇬🇧', maxLength: 11, smsEnabled: false },
  { id: 'AU', name: '澳大利亚', code: '61', flag: '🇦🇺', maxLength: 10, smsEnabled: false },
  { id: 'JP', name: '日本', code: '81', flag: '🇯🇵', maxLength: 11, smsEnabled: false },
  { id: 'KR', name: '韩国', code: '82', flag: '🇰🇷', maxLength: 11, smsEnabled: false },
  { id: 'SG', name: '新加坡', code: '65', flag: '🇸🇬', maxLength: 8, smsEnabled: false },
];
export const canRequestCode = (phone: string, region: PhoneRegion) => region.smsEnabled && region.code === '86' && isValidPhone(phone);
