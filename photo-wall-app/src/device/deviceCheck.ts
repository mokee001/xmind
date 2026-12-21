import type { AccessStatus } from '../permissions/accessStatus';
import type { DeviceStatus } from '../display/displayFlow';
import type { DeviceLinkCheck } from './bleProvisioning';
export function deviceNetworkEvidence(link?: DeviceLinkCheck, device?: Pick<DeviceStatus, 'last_seen'>, now = Date.now(), after = 0) {
  const seen = typeof device?.last_seen === 'number' ? device.last_seen * 1000 : 0;
  const age = now - seen;
  // A recent authenticated hardware poll is positive evidence only. Missing,
  // stale or future timestamps never prove that the device is switched off.
  // A heartbeat before an observed disconnect cannot resolve that disconnect.
  const recent = Number.isFinite(age) && age >= 0 && age <= 30000 && seen > after &&
    link?.cloudConnected !== false && link?.wifiConnected !== false;
  const online = link?.cloudConnected === true || recent;
  return { recent, online, wifi: online ? true : link?.wifiConnected };
}

export function deviceCheckResult(access: AccessStatus, link?: DeviceLinkCheck, device?: Pick<DeviceStatus, 'last_seen'>, now = Date.now()) {
  const { recent, online, wifi } = deviceNetworkEvidence(link, device, now);
  return {
    phone: access.network === 'available' ? '已连接' : access.network === 'unavailable' ? '尚未联网' : '暂未确认',
    connection: link?.connected || link?.cloudConnected === true ? '设备已响应' : recent ? '设备最近有响应' : '暂未连接',
    power: link?.connected || online ? '设备已开机' : '请确认设备已开机',
    // Wi-Fi association is separate from cloud availability. Never infer a
    // disconnection from missing telemetry or an old cloud heartbeat.
    network: wifi === false ? 'Echo未连接网络，去连接 ›'
      : wifi === true ? 'Echo已连接网络，去更换网络 ›' : '去连接网络 ›',
    ready: online && access.network !== 'unavailable',
  };
}
