# Builds the Rust coach (../../../rust/coach_api) as a static library with
# Cargokit and links it into the app.
Pod::Spec.new do |s|
  s.name             = 'coach_bridge'
  s.version          = '0.1.0'
  s.summary          = "Hindsight's on-device coach, written in Rust."
  s.description      = 'Puzzles, skill model, spaced repetition and the daily planner, bound to Dart with flutter_rust_bridge.'
  s.homepage         = 'https://github.com/Shreyvats01/chess'
  s.license          = { :type => 'GPL-3.0', :file => '../LICENSE' }
  s.author           = { 'Hindsight' => 'https://github.com/Shreyvats01/chess' }
  s.module_name      = 'coach_api'

  # Classes/ holds an empty C file so that CocoaPods has a source to build.
  s.source           = { :path => '.' }
  s.source_files     = 'Classes/**/*'
  s.dependency 'Flutter'
  s.platform = :ios, '15.0'
  s.swift_version = '5.0'

  s.script_phase = {
    :name => 'Build Rust library',
    # The path to the crate (relative to this folder), then the library name.
    :script => 'sh "$PODS_TARGET_SRCROOT/../cargokit/build_pod.sh" ../../../rust/coach_api coach_api',
    :execution_position => :before_compile,
    :input_files => ['${BUILT_PRODUCTS_DIR}/cargokit_phony'],
    # The static library the -force_load below links.
    :output_files => ["${PODS_CONFIGURATION_BUILD_DIR}/coach_api/libcoach_api.a"],
  }
  s.pod_target_xcconfig = {
    'DEFINES_MODULE' => 'YES',
    # Flutter.framework does not contain an i386 slice.
    'EXCLUDED_ARCHS[sdk=iphonesimulator*]' => 'i386',
    'OTHER_LDFLAGS' => '-force_load ${PODS_CONFIGURATION_BUILD_DIR}/coach_api/libcoach_api.a',
  }
end
