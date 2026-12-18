import type { AccessStatus } from '../permissions/accessStatus';
export type BluetoothIssue = 'off' | 'denied' | 'restricted' | 'unsupported' | null;
export function bluetoothIssue(status?: AccessStatus | null, error = ''): BluetoothIssue {
  if (status?.bluetooth === 'restricted') return 'restricted';
  if (status?.bluetooth === 'denied') return 'denied';
  if (status?.power === 'off') return 'off';
  if (status?.power === 'on' && status.bluetooth === 'allowed') return null;
  if (/不支持蓝牙|unsupported/i.test(error)) return 'unsupported';
  if (/允许.*蓝牙|unauthorized|permission|权限/i.test(error)) return 'denied';
  if (/蓝牙开启超时|打开手机蓝牙|powered.?off|bluetooth.*off/i.test(error)) return 'off';
  return null;
}
export function searchPresentation(issue: BluetoothIssue, error: string) {
  if (issue === 'off') return { title: '请开启手机蓝牙', subtitle: '开启后方可进行配对', button: '开启手机蓝牙' };
  if (issue === 'denied') return { title: '请允许访问蓝牙', subtitle: '开启蓝牙权限后方可进行配对', button: '开启手机蓝牙' };
  if (issue === 'restricted') return { title: '蓝牙访问受限', subtitle: '请检查屏幕使用时间或设备管理限制', button: '去设置' };
  if (issue === 'unsupported') return { title: '当前设备不支持蓝牙', subtitle: '请使用支持蓝牙的手机连接设备', button: '' };
  if (error) return { title: /未发现设备/.test(error) ? '未发现可连接设备' : '设备搜索失败', subtitle: /未发现设备/.test(error) ? '请确认设备已开启配对模式' : error, button: '重新查找' };
  return { title: '搜索附近设备', subtitle: '正在扫描附近设备...', button: '' };
}
