export type AccessStatus = { bluetooth: string; power: string; cellular: string; network: string };

export function accessInstructions(status: AccessStatus): string[] {
  const messages: string[] = [];
  if (status.bluetooth === 'denied') messages.push('蓝牙访问未开启：请在设置中允许本 App 使用蓝牙，再回到 App 内连接设备，无需在系统蓝牙列表中配对。');
  else if (status.bluetooth === 'restricted') messages.push('蓝牙访问受系统限制：请检查屏幕使用时间或设备管理限制。');
  else if (status.power === 'off') messages.push('蓝牙已关闭：请在系统设置 → 蓝牙中打开蓝牙，再回到 App。');
  if (status.cellular === 'restricted') messages.push('本 App 的移动数据访问受限：请在设置中检查无线数据权限；也可以连接可用的 Wi-Fi。');
  if (status.network === 'unavailable') messages.push('当前网络不可用：请开启 Wi-Fi 或蜂窝数据，并在本 App 的设置中检查无线数据访问。');
  return messages;
}
