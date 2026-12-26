const { withPodfile } = require('expo/config-plugins');

const SDK_PODS = ['PSPDFKit', 'Instant'];
const BLOCK_TAG = 'nutrient-sdk-pods';
const GENERATED_BLOCK = new RegExp(
  `^[ \\t]*# @generated begin ${BLOCK_TAG} .*\\r?\\n[\\s\\S]*?^[ \\t]*# @generated end ${BLOCK_TAG}\\r?\\n?`,
  'm',
);
// Inserted before this line rather than after it: the call can span several lines.
const USE_EXPO_MODULES = /^([ \t]*)use_expo_modules!/m;
const TARGET = /^target[ \t]+['"][^'"]+['"][ \t]+do[ \t]*(?=\r?$)/m;
// The app installs the SDK pods itself, with the helper or with its own pod lines.
const APP_SDK_PODS_HELPER = /^[ \t]*use_nutrient_sdk_pods!/m;
const appSdkPod = name => new RegExp(`^[ \\t]*pod[ \\t]+['"]${name}['"]`, 'm');

// CocoaPods trunk is read-only and has no Nutrient iOS SDK releases after 27.2.0, so the app's
// target installs PSPDFKit and Instant from the podspecs Nutrient hosts, in the version this
// package's podspec pins (see nutrient_sdk_pods.rb).
function addNutrientSdkPods(podfile) {
  // Drop the block an earlier prebuild added, so a newer package version can replace it.
  const contents = podfile.replace(GENERATED_BLOCK, '');
  if (APP_SDK_PODS_HELPER.test(contents)) {
    return contents;
  }
  const appPods = SDK_PODS.filter(name => appSdkPod(name).test(contents));
  if (appPods.length > 0) {
    const missing = SDK_PODS.filter(name => !appPods.includes(name));
    if (missing.length > 0) {
      console.warn(
        `[@nutrient-sdk/react-native] ios/Podfile adds ${appPods.join(
          ' and ',
        )} itself, so this plugin doesn't add the Nutrient iOS SDK pods. Add ${missing.join(
          ' and ',
        )} there as well, or replace the line with \`use_nutrient_sdk_pods!\`.`,
      );
    }
    return contents;
  }

  // Keeps a CRLF Podfile's line endings.
  const newline = contents.includes('\r\n') ? '\r\n' : '\n';
  const block = indent =>
    [
      `${indent}# @generated begin ${BLOCK_TAG} - expo prebuild (DO NOT MODIFY)`,
      `${indent}require Pod::Executable.execute_command('node', ['-p', "require.resolve('@nutrient-sdk/react-native/nutrient_sdk_pods.rb', {paths: [process.argv[1]]})", __dir__]).strip`,
      `${indent}use_nutrient_sdk_pods!`,
      `${indent}# @generated end ${BLOCK_TAG}`,
    ].join(newline);

  const useExpoModules = contents.match(USE_EXPO_MODULES);
  if (useExpoModules) {
    const start = useExpoModules.index;
    return `${contents.slice(0, start)}${block(
      useExpoModules[1],
    )}${newline}${contents.slice(start)}`;
  }

  const target = contents.match(TARGET);
  if (target) {
    const end = target.index + target[0].length;
    return `${contents.slice(0, end)}${newline}${block('  ')}${contents.slice(
      end,
    )}`;
  }

  console.warn(
    '[@nutrient-sdk/react-native] Could not find the app target in ios/Podfile; add `use_nutrient_sdk_pods!` to it yourself, as the README shows.',
  );
  return contents;
}

// The SDK pods the app already adds with `ios.extraPods` of expo-build-properties, which
// declares them in `use_expo_modules!`, out of sight of the Podfile text.
function extraSdkPods(config) {
  return (config.plugins || [])
    .filter(
      plugin =>
        Array.isArray(plugin) &&
        plugin[0] === 'expo-build-properties' &&
        plugin[1] &&
        plugin[1].ios &&
        Array.isArray(plugin[1].ios.extraPods),
    )
    .flatMap(plugin => plugin[1].ios.extraPods)
    .map(pod => pod && pod.name)
    .filter(name => SDK_PODS.includes(name));
}

const withNutrientIosPods = (config, props = {}) => {
  if (props.iosSdkPods === false) {
    return config;
  }
  const extraPods = extraSdkPods(config);
  if (extraPods.length > 0) {
    const missing = SDK_PODS.filter(name => !extraPods.includes(name));
    if (missing.length > 0) {
      console.warn(
        `[@nutrient-sdk/react-native] expo-build-properties adds ${extraPods.join(
          ' and ',
        )} with \`ios.extraPods\`, so this plugin doesn't add the Nutrient iOS SDK pods. Add ${missing.join(
          ' and ',
        )} there as well.`,
      );
    }
    return config;
  }
  return withPodfile(config, config => {
    config.modResults.contents = addNutrientSdkPods(config.modResults.contents);
    return config;
  });
};

module.exports = withNutrientIosPods;
module.exports.addNutrientSdkPods = addNutrientSdkPods;
