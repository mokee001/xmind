export type FoundDevice = { deviceId: string; deviceName: string; signalStrength: number; transportId?: string; physicalConfirmationMode?: string; supportsLinkReconnect?: boolean; firmwareVersion?: string | null; setupToken?: string | null };
export type WifiNetwork = { ssid: string; signalStrength: number; secure: boolean };
export type ProvisionStatus = { status: string; message: string; deviceId?: string; localUrl?: string; errorCode?: string };
export function startDeviceDiscovery(callback: (device: FoundDevice) => void, options?: { includeCached?: boolean; signal?: AbortSignal }): Promise<() => Promise<void>>;
export function stopDeviceDiscovery(): Promise<void>;
export function connectProvisioningDevice(id: string, expectedDeviceId?: string): Promise<FoundDevice>;
export function scanWifiNetworks(): Promise<WifiNetwork[]>;
export function provisionWifi(options: { ssid: string; password: string; apiBase: string }): Promise<void>;
export function subscribeProvisionStatus(callback: (status: ProvisionStatus) => void): () => void;
export function cancelProvisioning(): Promise<void>;
export function disconnectProvisioning(): Promise<void>;

export function getSystemConnectedDevices(): Promise<FoundDevice[]>;

export function watchBoundDevice(deviceId: string): () => void;

export function hasConfirmedPeripheral(deviceId: string): Promise<boolean>;
export type DeviceLinkCheck = { connected: boolean; confirmedHere: boolean; wifiConnected?: boolean; cloudConnected?: boolean };
export function inspectBoundDevice(deviceId: string): Promise<DeviceLinkCheck>;

export function getConfirmedDevice(deviceId: string): Promise<FoundDevice | undefined>;
