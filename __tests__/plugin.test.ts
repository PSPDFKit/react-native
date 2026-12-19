// Mods run on prebuild, not when a plugin registers them, and the mod registered last runs first,
// the way Expo chains them.
jest.mock(
  'expo/config-plugins',
  () => {
    const withMod =
      (key: string) => (config: any, action: (config: any) => any) => {
        const next = config.mods[key];
        return {
          ...config,
          mods: {
            ...config.mods,
            [key]: (modResults: any) =>
              next(action({ ...config, modResults }).modResults),
          },
        };
      };
    return {
      createRunOncePlugin: (plugin: any) => plugin,
      withAndroidStyles: withMod('styles'),
      withAppBuildGradle: withMod('appBuildGradle'),
      withGradleProperties: withMod('gradleProperties'),
      withPodfile: withMod('podfile'),
    };
  },
  { virtual: true },
);

import * as fs from 'fs';
import * as path from 'path';

const { withGradleProperties } = require('expo/config-plugins');
const withNutrientAndroidToolchain = require('../plugin/withNutrientAndroidToolchain');
const {
  raiseKotlinVersion,
  addCompileSdkMinor,
  MIN_KOTLIN_VERSION,
  COMPILE_SDK,
  COMPILE_SDK_MINOR,
} = withNutrientAndroidToolchain;
const withNutrient = require('../plugin');
const { addNutrientSdkPods } = require('../plugin/withNutrientIosPods');

const EXPO_APP_BUILD_GRADLE = `android {
    buildToolsVersion rootProject.ext.buildToolsVersion
    compileSdk rootProject.ext.compileSdkVersion

    namespace 'com.example'
}
`;

// The target of the Podfile in Expo's SDK 58 template.
const EXPO_PODFILE = `prepare_react_native_project!

target 'HelloWorld' do
  use_expo_modules!

  config = use_native_modules!(config_command)
end
`;

const SDK_PODS_BLOCK = [
  "target 'HelloWorld' do",
  '  # @generated begin nutrient-sdk-pods - expo prebuild (DO NOT MODIFY)',
  `  require Pod::Executable.execute_command('node', ['-p', "require.resolve('@nutrient-sdk/react-native/nutrient_sdk_pods.rb', {paths: [process.argv[1]]})", __dir__]).strip`,
  '  use_nutrient_sdk_pods!',
  '  # @generated end nutrient-sdk-pods',
  '  use_expo_modules!',
].join('\n');

const COMPILE_SDK_MINOR_BLOCK = [
  '    compileSdk rootProject.ext.compileSdkVersion',
  '    // @generated begin nutrient-compile-sdk - expo prebuild (DO NOT MODIFY)',
  "    if (rootProject.ext.compileSdkVersion.toString().tokenize('.')[0].toInteger() <= 37) {",
  '        compileSdk 37',
  '        compileSdkMinor 1',
  '    }',
  '    // @generated end nutrient-compile-sdk',
].join('\n');

// The block an older package version would have added.
const OLDER_COMPILE_SDK_MINOR_BLOCK = COMPILE_SDK_MINOR_BLOCK.replace(
  'compileSdkMinor 1',
  'compileSdkMinor 0',
);

function kotlinProperty(value: string) {
  return { type: 'property', key: 'android.kotlinVersion', value };
}

const identity = (modResults: any) => modResults;

function expoConfig() {
  return {
    name: 'app',
    mods: {
      gradleProperties: identity,
      appBuildGradle: identity,
      styles: identity,
      podfile: identity,
    },
  };
}

// Runs the registered mods against the files a new Expo app starts with.
function prebuild(
  config: any,
  appBuildGradle = { language: 'groovy', contents: EXPO_APP_BUILD_GRADLE },
  podfile = { language: 'rb', contents: EXPO_PODFILE },
) {
  return {
    gradleProperties: config.mods.gradleProperties([
      { type: 'property', key: 'newArchEnabled', value: 'true' },
    ]),
    appBuildGradle: config.mods.appBuildGradle(appBuildGradle),
    podfile: config.mods.podfile(podfile),
    styles: config.mods.styles({
      resources: {
        style: [{ $: { name: 'AppTheme', parent: 'Theme.AppCompat' } }],
      },
    }),
  };
}

// Sets `android.kotlinVersion` the way `expo-build-properties` does.
function withKotlinVersion(config: any, version: string) {
  return withGradleProperties(config, (config: any) => {
    config.modResults = config.modResults
      .filter((item: any) => item.key !== 'android.kotlinVersion')
      .concat(kotlinProperty(version));
    return config;
  });
}

describe('Expo plugin Android toolchain', () => {
  let warn: jest.SpyInstance;

  beforeEach(() => {
    warn = jest.spyOn(console, 'warn').mockImplementation(() => {});
  });

  afterEach(() => {
    warn.mockRestore();
  });

  describe('android.kotlinVersion', () => {
    test('is added when the app does not set it, with a warning', () => {
      expect(raiseKotlinVersion([])).toEqual([kotlinProperty('2.4.10')]);
      expect(warn).toHaveBeenCalledTimes(1);
      expect(warn.mock.calls[0][0]).toContain('to 2.4.10 (was not set)');
    });

    test.each(['2.2.10', '2.4.0', '1.9.24', '2.4.0-RC2'])(
      'raises %s to 2.4.10, with a warning',
      version => {
        expect(raiseKotlinVersion([kotlinProperty(version)])).toEqual([
          kotlinProperty('2.4.10'),
        ]);
        expect(warn).toHaveBeenCalledTimes(1);
        expect(warn.mock.calls[0][0]).toContain(`to 2.4.10 (was ${version})`);
      },
    );

    test.each(['2.4.10', '2.4.20', '2.5.0', '3.0.0-RC'])(
      'keeps %s',
      version => {
        expect(raiseKotlinVersion([kotlinProperty(version)])).toEqual([
          kotlinProperty(version),
        ]);
        expect(warn).not.toHaveBeenCalled();
      },
    );

    test('ignores comments that mention the key', () => {
      const comment = { type: 'comment', value: 'android.kotlinVersion=1.9.0' };
      expect(raiseKotlinVersion([comment])).toEqual([
        comment,
        kotlinProperty('2.4.10'),
      ]);
    });
  });

  describe('compileSdkMinor', () => {
    test('raises the app to android-37.1 after the compileSdk line', () => {
      expect(addCompileSdkMinor(EXPO_APP_BUILD_GRADLE)).toContain(
        COMPILE_SDK_MINOR_BLOCK,
      );
    });

    test('matches the older compileSdkVersion spelling', () => {
      const contents = EXPO_APP_BUILD_GRADLE.replace(
        'compileSdk ',
        'compileSdkVersion ',
      );
      expect(addCompileSdkMinor(contents)).toContain(
        '        compileSdkMinor 1',
      );
    });

    test('keeps CRLF line endings in a CRLF build.gradle', () => {
      const contents = EXPO_APP_BUILD_GRADLE.replace(/\n/g, '\r\n');
      const result = addCompileSdkMinor(contents);
      expect(result).toBe(
        addCompileSdkMinor(EXPO_APP_BUILD_GRADLE).replace(/\n/g, '\r\n'),
      );
      expect(addCompileSdkMinor(result)).toBe(result);
      expect(warn).not.toHaveBeenCalled();
    });

    test('changes no other line in a build.gradle with mixed line endings', () => {
      const contents = EXPO_APP_BUILD_GRADLE.replace(
        'compileSdk rootProject.ext.compileSdkVersion\n',
        'compileSdk rootProject.ext.compileSdkVersion\r\n',
      );
      const result = addCompileSdkMinor(contents);
      expect(result).toBe(
        contents.replace(
          '    compileSdk rootProject.ext.compileSdkVersion',
          COMPILE_SDK_MINOR_BLOCK.replace(/\n/g, '\r\n'),
        ),
      );
      expect(addCompileSdkMinor(result)).toBe(result);
    });

    test('is not added twice across repeated prebuilds', () => {
      const once = addCompileSdkMinor(EXPO_APP_BUILD_GRADLE);
      expect(addCompileSdkMinor(once)).toBe(once);
    });

    test('replaces the block an older package version added', () => {
      const contents = addCompileSdkMinor(EXPO_APP_BUILD_GRADLE).replace(
        COMPILE_SDK_MINOR_BLOCK,
        OLDER_COMPILE_SDK_MINOR_BLOCK,
      );
      expect(contents).toContain('compileSdkMinor 0');
      expect(addCompileSdkMinor(contents)).toBe(
        addCompileSdkMinor(EXPO_APP_BUILD_GRADLE),
      );
    });

    test.each([
      ['compileSdk 38\n    compileSdkMinor 0'],
      ['compileSdk 37\n    compileSdkMinor 1'],
      ['compileSdk 37\n    compileSdkMinor 2'],
      ['compileSdk rootProject.ext.compileSdkVersion\n    compileSdkMinor 1'],
    ])(
      'keeps what the app sets when it is android-37.1 or later: %j',
      lines => {
        const contents = EXPO_APP_BUILD_GRADLE.replace(
          'compileSdk rootProject.ext.compileSdkVersion',
          lines,
        );
        expect(addCompileSdkMinor(contents)).toBe(contents);
        expect(warn).not.toHaveBeenCalled();
      },
    );

    test.each([
      ['compileSdk 37\n    compileSdkMinor 0'],
      ['compileSdk 36\n    compileSdkMinor 1'],
      ['compileSdk rootProject.ext.compileSdkVersion\n    compileSdkMinor 0'],
    ])(
      'warns when the app sets a version older than android-37.1: %j',
      lines => {
        const contents = EXPO_APP_BUILD_GRADLE.replace(
          'compileSdk rootProject.ext.compileSdkVersion',
          lines,
        );
        expect(addCompileSdkMinor(contents)).toBe(contents);
        expect(warn).toHaveBeenCalledTimes(1);
        expect(warn.mock.calls[0][0]).toContain('older than android-37.1');
      },
    );

    test('leaves a hard-coded compileSdk unchanged and warns', () => {
      const contents = 'android {\n    compileSdk 36\n}\n';
      expect(addCompileSdkMinor(contents)).toBe(contents);
      expect(warn).toHaveBeenCalledTimes(1);
    });

    test('removes its own block when the compileSdk line is no longer found', () => {
      const contents = addCompileSdkMinor(EXPO_APP_BUILD_GRADLE).replace(
        'compileSdk rootProject.ext.compileSdkVersion',
        'compileSdk 36',
      );
      expect(addCompileSdkMinor(contents)).toBe(
        EXPO_APP_BUILD_GRADLE.replace(
          'compileSdk rootProject.ext.compileSdkVersion',
          'compileSdk 36',
        ),
      );
      expect(warn).toHaveBeenCalledTimes(1);
    });
  });

  describe('android/build.gradle', () => {
    const moduleBuildGradle = fs.readFileSync(
      path.join(__dirname, '..', 'android', 'build.gradle'),
      'utf8',
    );

    test('refuses the Kotlin versions the plugin raises', () => {
      const floor = moduleBuildGradle.match(
        /nutrientVersionAtLeast\(appKotlinVersion, \[(\d+), (\d+), (\d+)\]\)/,
      );
      expect(floor?.slice(1).join('.')).toBe(MIN_KOTLIN_VERSION);
    });

    test('compiles against the platform the plugin raises the app to', () => {
      expect(moduleBuildGradle.match(/^ *compileSdk (\d+)$/m)?.[1]).toBe(
        String(COMPILE_SDK),
      );
      expect(moduleBuildGradle.match(/^ *compileSdkMinor (\d+)$/m)?.[1]).toBe(
        String(COMPILE_SDK_MINOR),
      );
    });
  });

  describe('config plugin', () => {
    test('updates gradle.properties and the app build.gradle', () => {
      const files = prebuild(withNutrientAndroidToolchain(expoConfig()));
      expect(files.gradleProperties).toContainEqual(kotlinProperty('2.4.10'));
      expect(files.appBuildGradle.contents).toContain(COMPILE_SDK_MINOR_BLOCK);
    });

    test('leaves a Kotlin script build.gradle.kts unchanged and warns', () => {
      const appBuildGradle = {
        language: 'kt',
        contents: 'android {\n    compileSdk = 37\n}\n',
      };
      const files = prebuild(
        withNutrientAndroidToolchain(expoConfig()),
        appBuildGradle,
      );
      expect(files.appBuildGradle).toEqual(appBuildGradle);
      expect(files.gradleProperties).toContainEqual(kotlinProperty('2.4.10'));
      expect(warn.mock.calls.map(call => call[0])).toContainEqual(
        expect.stringContaining('is not Groovy'),
      );
    });

    test('is applied by the package plugin together with the theme', () => {
      const files = prebuild(withNutrient(expoConfig()));
      expect(files.styles.resources.style[0].$.parent).toBe(
        '@style/NutrientRN.AppTheme',
      );
      expect(files.gradleProperties).toContainEqual(kotlinProperty('2.4.10'));
      expect(files.appBuildGradle.contents).toContain(COMPILE_SDK_MINOR_BLOCK);
      expect(files.podfile.contents).toContain(SDK_PODS_BLOCK);
    });

    test('raises an older Kotlin version from a plugin listed after it', () => {
      const config = withKotlinVersion(withNutrient(expoConfig()), '2.2.10');
      expect(prebuild(config).gradleProperties).toContainEqual(
        kotlinProperty('2.4.10'),
      );
    });

    test('is overwritten by an older Kotlin version from a plugin listed before it', () => {
      const config = withNutrient(withKotlinVersion(expoConfig(), '2.2.10'));
      expect(prebuild(config).gradleProperties).toContainEqual(
        kotlinProperty('2.2.10'),
      );
    });
  });
});

describe('Expo plugin iOS SDK pods', () => {
  let warn: jest.SpyInstance;

  beforeEach(() => {
    warn = jest.spyOn(console, 'warn').mockImplementation(() => {});
  });

  afterEach(() => {
    warn.mockRestore();
  });

  test('adds use_nutrient_sdk_pods! before use_expo_modules!', () => {
    expect(addNutrientSdkPods(EXPO_PODFILE)).toContain(SDK_PODS_BLOCK);
    expect(warn).not.toHaveBeenCalled();
  });

  test('is idempotent and replaces the block an earlier prebuild added', () => {
    const once = addNutrientSdkPods(EXPO_PODFILE);
    expect(addNutrientSdkPods(once)).toBe(once);
    const older = once.replace(
      'use_nutrient_sdk_pods!',
      'use_nutrient_sdk_pods! # older',
    );
    expect(addNutrientSdkPods(older)).toBe(once);
  });

  test('keeps a use_expo_modules! call that spans several lines whole', () => {
    const podfile = EXPO_PODFILE.replace(
      '  use_expo_modules!\n',
      "  use_expo_modules!({\n    exclude: ['expo-font'],\n  })\n",
    );
    expect(addNutrientSdkPods(podfile)).toContain(
      "  # @generated end nutrient-sdk-pods\n  use_expo_modules!({\n    exclude: ['expo-font'],\n  })\n",
    );
  });

  test('keeps the line endings of a CRLF Podfile', () => {
    for (const podfile of [
      EXPO_PODFILE,
      "target 'App' do\n  use_react_native!\nend\n",
    ]) {
      const crlf = podfile.replace(/\n/g, '\r\n');
      const result = addNutrientSdkPods(crlf);
      expect(result).toContain('use_nutrient_sdk_pods!');
      expect(result.replace(/\r\n/g, '')).not.toContain('\n');
      expect(addNutrientSdkPods(result)).toBe(result);
    }
  });

  test('opens the target when there is no use_expo_modules!', () => {
    const podfile = "target 'App' do\n  use_react_native!\nend\n";
    expect(addNutrientSdkPods(podfile)).toMatch(
      /^target 'App' do\n  # @generated begin nutrient-sdk-pods .*\n.*\n  use_nutrient_sdk_pods!\n  # @generated end nutrient-sdk-pods\n  use_react_native!\nend\n$/,
    );
  });

  test.each([
    '  use_nutrient_sdk_pods!',
    "  pod 'PSPDFKit', podspec: 'https://my.nutrient.io/pspdfkit-ios/27.2.0.podspec'",
    '  pod "Instant", podspec: "https://my.nutrient.io/instant/nightly.podspec"',
  ])('leaves a Podfile that already has %s unchanged', line => {
    const podfile = EXPO_PODFILE.replace(
      '  use_expo_modules!\n',
      `  use_expo_modules!\n${line}\n`,
    );
    expect(addNutrientSdkPods(podfile)).toBe(podfile);
  });

  test('warns when the Podfile adds only one of the SDK pods', () => {
    const withLines = (...lines: string[]) =>
      EXPO_PODFILE.replace(
        '  use_expo_modules!\n',
        `  use_expo_modules!\n${lines.map(line => `${line}\n`).join('')}`,
      );
    const instant =
      "  pod 'Instant', podspec: 'https://my.nutrient.io/instant/27.2.0.podspec'";
    const pspdfkit =
      "  pod 'PSPDFKit', podspec: 'https://my.nutrient.io/pspdfkit-ios/27.2.0.podspec'";

    expect(addNutrientSdkPods(withLines(instant))).toBe(withLines(instant));
    expect(warn).toHaveBeenCalledTimes(1);
    expect(warn.mock.calls[0][0]).toContain('adds Instant itself');
    expect(warn.mock.calls[0][0]).toContain('Add PSPDFKit there as well');

    warn.mockClear();
    expect(addNutrientSdkPods(withLines(pspdfkit, instant))).toBe(
      withLines(pspdfkit, instant),
    );
    // A commented-out line doesn't count.
    expect(
      addNutrientSdkPods(withLines(`  # ${pspdfkit.trim()}`, instant)),
    ).toBe(withLines(`  # ${pspdfkit.trim()}`, instant));
    expect(warn).toHaveBeenCalledTimes(1);
    expect(warn.mock.calls[0][0]).toContain('Add PSPDFKit there as well');
  });

  test('warns when there is no target', () => {
    expect(addNutrientSdkPods('platform :ios\n')).toBe('platform :ios\n');
    expect(warn.mock.calls[0][0]).toContain('use_nutrient_sdk_pods!');
  });

  test('is applied by the package plugin', () => {
    expect(prebuild(withNutrient(expoConfig())).podfile.contents).toContain(
      SDK_PODS_BLOCK,
    );
  });

  test('is turned off with iosSdkPods: false', () => {
    const files = prebuild(withNutrient(expoConfig(), { iosSdkPods: false }));
    expect(files.podfile.contents).toBe(EXPO_PODFILE);
  });

  test('leaves the pods to ios.extraPods of expo-build-properties', () => {
    const extraPods = (names: string[]) => ({
      ...expoConfig(),
      plugins: [
        [
          'expo-build-properties',
          {
            ios: {
              extraPods: names.map(name => ({
                name,
                podspec: `https://my.nutrient.io/${name}/nightly.podspec`,
              })),
            },
          },
        ],
      ],
    });
    expect(
      prebuild(withNutrient(extraPods(['PSPDFKit', 'Instant']))).podfile
        .contents,
    ).toBe(EXPO_PODFILE);
    const extraPodsWarnings = () =>
      warn.mock.calls
        .map(call => call[0])
        .filter(message => message.includes('extraPods'));
    expect(extraPodsWarnings()).toEqual([]);

    expect(
      prebuild(withNutrient(extraPods(['PSPDFKit']))).podfile.contents,
    ).toBe(EXPO_PODFILE);
    expect(extraPodsWarnings()).toEqual([
      expect.stringContaining('Add Instant there as well'),
    ]);
  });
});
