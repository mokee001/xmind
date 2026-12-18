// Separate bundle identifier for local onboarding testing.
// Override with IOS_BUNDLE_IDENTIFIER when preparing a shared build.
module.exports = ({ config }) => ({
  ...config,
  ios: {
    ...config.ios,
    bundleIdentifier: process.env.IOS_BUNDLE_IDENTIFIER || 'com.lin2dabeat.echoopening.dev',
  },
  plugins: [...(config.plugins || []), 'expo-font', 'expo-asset', 'expo-secure-store', 'expo-background-task', './plugins/withSceneLifecycle', './plugins/withPhotoUpload',
    ['react-native-ble-plx', { bluetoothAlwaysPermission: '需要通过蓝牙发现照片墙设备并为它配置 Wi-Fi。', neverForLocation: true, modes: ['central'] }]],
});
