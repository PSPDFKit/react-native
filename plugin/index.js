const { createRunOncePlugin } = require('expo/config-plugins');
const withNutrientAndroidTheme = require('./withNutrientAndroidTheme');
const withNutrientAndroidToolchain = require('./withNutrientAndroidToolchain');
const withNutrientIosPods = require('./withNutrientIosPods');
const pkg = require('../package.json');

const withNutrient = (config, props = {}) => {
  config = withNutrientAndroidTheme(config, props);
  config = withNutrientAndroidToolchain(config);
  config = withNutrientIosPods(config, props);
  return config;
};

module.exports = createRunOncePlugin(withNutrient, pkg.name, pkg.version);
