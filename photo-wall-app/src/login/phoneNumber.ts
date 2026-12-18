export const isValidPhone = (phone: string) => /^1[3-9]\d{9}$/.test(phone);
export const digitsOnly = (text: string) => text.replace(/\D/g, '');
