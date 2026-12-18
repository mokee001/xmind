import { BrandLoading } from '../components/BrandLoading';
// Development-only browser fixture. Never sends SMS or returns a login session.
import React from 'react';
import { View } from 'react-native';

import { useFonts } from 'expo-font';
import { fonts } from '../opening/assets';
import { PhoneLogin } from './PhoneLogin';
import { LoginError } from './smsAuth';

async function previewRequest(path: string) {
  await new Promise(resolve => setTimeout(resolve, path.endsWith('/send') ? 1500 : 8000));
  if (path.endsWith('/send')) return { challenge_id: 'visual-fixture-only', resend_after: 60, expires_in: 300 };
  throw new LoginError('验证码不正确，请重新输入', 400, 'preview_only');
}
export function PhoneLoginPreview() {
  const [ready] = useFonts(fonts);
  if (!ready) return <View style={{ flex: 1, alignItems: 'center', justifyContent: 'center', backgroundColor: '#000' }}><BrandLoading /></View>;
  return <PhoneLogin request={previewRequest} onBack={() => {}} onContinue={() => {}} />;
}
