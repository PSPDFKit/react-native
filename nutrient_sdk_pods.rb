# frozen_string_literal: true

require "json"

# Adds the Nutrient iOS SDK pods (PSPDFKit and Instant) to a Podfile from the
# podspecs Nutrient hosts. The CocoaPods trunk spec repository became read-only
# on December 2, 2026, so Nutrient iOS SDK releases after that aren't on it.
#
# In your Podfile, next to the require of React Native's react_native_pods.rb:
#
#   require Pod::Executable.execute_command("node", ["-p", "require.resolve('@nutrient-sdk/react-native/nutrient_sdk_pods.rb', {paths: [process.argv[1]]})", __dir__]).strip
#
# and in your app target:
#
#   use_nutrient_sdk_pods!
#
# The pods get the iOS SDK version that nutrient-sdk-react-native.podspec pins,
# so upgrading @nutrient-sdk/react-native needs no Podfile change.

module NutrientSDKReactNative
  PODSPEC_BASE_URLS = {
    "PSPDFKit" => "https://my.nutrient.io/pspdfkit-ios",
    "Instant" => "https://my.nutrient.io/instant"
  }.freeze

  PODSPEC_PATH = File.join(__dir__, "nutrient-sdk-react-native.podspec")

  # Returns the hosted podspec URL for each pod, for the version that the
  # plugin's podspec pins. An unversioned dependency means the nightly.
  def self.podspec_urls(podspec_path = PODSPEC_PATH)
    contents = File.read(podspec_path)
    PODSPEC_BASE_URLS.to_h do |name, base_url|
      match = contents.match(/^\s*s\.dependency\(\s*"#{name}"\s*(?:,\s*"([^"]*)"\s*)?\)/)
      raise "[@nutrient-sdk/react-native] No #{name} dependency in #{podspec_path}." if match.nil?

      version = match[1] || "nightly"
      # An exact version, pre-releases included: the podspec URLs name one.
      unless version == "nightly" || version.match?(/\A\d+\.\d+\.\d+(?:-[0-9A-Za-z.]+)?\z/)
        raise "[@nutrient-sdk/react-native] #{podspec_path} pins #{name} to \"#{version}\", not an exact version."
      end

      [name, "#{base_url}/#{version}.podspec"]
    end
  end

  SDK_PODS = PODSPEC_BASE_URLS.keys.freeze

  # Warns, once per pod install, when the app's Podfile doesn't install PSPDFKit and Instant from the
  # podspecs Nutrient hosts. Trunk has no releases after 27.2.0, so such a Podfile can't resolve a
  # newer pin, and pod install's error doesn't say why. CocoaPods prints warnings even when the
  # install fails. Reads the Podfile's text rather than evaluating it: React Native's autolinking
  # evaluates the plugin's podspec while the Podfile is still being evaluated.
  # rubocop:disable ThreadSafety/InstanceVariableInClassMethod
  def self.check_podfile
    return if @podfile_checked || !defined?(Pod::Config) || !defined?(Pod::UI)

    @podfile_checked = true
    podfile_path = Pod::Config.instance.podfile_path
    return unless podfile_path && File.basename(podfile_path) == "Podfile" && File.file?(podfile_path)

    # Without comments, or what follows a `#` mid-line, and with calls continued after a trailing comma
    # joined into one line.
    podfile = File.read(podfile_path, encoding: "UTF-8").gsub(/#.*$/, "").gsub(/,[ \t]*\r?\n\s*/, ", ")
    return if podfile.match?(/^\s*use_nutrient_sdk_pods!/)
    return if (SDK_PODS - podfile_sdk_pods(podfile) - extra_sdk_pods(podfile_path)).empty?

    Pod::UI.warn("[@nutrient-sdk/react-native] #{podfile_path} doesn't call `use_nutrient_sdk_pods!`. CocoaPods " \
                 "trunk has no Nutrient iOS SDK releases after 27.2.0, so `pod install` can't install a newer " \
                 "PSPDFKit or Instant from it. Add `use_nutrient_sdk_pods!` to your app target, as " \
                 "https://github.com/PSPDFKit/react-native#getting-started shows.")
  end
  # rubocop:enable ThreadSafety/InstanceVariableInClassMethod

  # The pod options that install a pod from somewhere other than a spec repository such as trunk.
  NON_TRUNK_SOURCES = %w[podspec path git].freeze

  # The SDK pods the Podfile adds itself from a podspec, a path or git, not from trunk.
  def self.podfile_sdk_pods(podfile)
    SDK_PODS.select do |name|
      podfile.match?(/^\s*pod\s+["']#{name}["']\s*,[^\n]*\b(?:#{NON_TRUNK_SOURCES.join('|')})\b/)
    end
  end

  # The SDK pods expo-build-properties adds with ios.extraPods, which it stores in Podfile.properties.json,
  # from a podspec, a path or git.
  def self.extra_sdk_pods(podfile_path)
    properties_path = File.join(File.dirname(podfile_path), "Podfile.properties.json")
    return [] unless File.file?(properties_path)

    extra_pods = JSON.parse(File.read(properties_path))["apple.extraPods"] || []
    extra_pods = JSON.parse(extra_pods) if extra_pods.is_a?(String)
    extra_pods.filter_map do |pod|
      pod["name"] if pod.is_a?(Hash) && NON_TRUNK_SOURCES.any? { |source| pod.key?(source) }
    end & SDK_PODS
  rescue JSON::ParserError, TypeError, NoMethodError
    []
  end
end

def use_nutrient_sdk_pods!
  NutrientSDKReactNative.podspec_urls.each do |name, url|
    pod name, podspec: url
  end
end
