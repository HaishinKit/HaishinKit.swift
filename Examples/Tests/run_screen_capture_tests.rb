# Run on macOS: ruby Examples/Tests/run_screen_capture_tests.rb
# Compiles the example's actual converter without its iOS-only capture dependency.
require 'tmpdir'
root = File.expand_path('../..', __dir__)
Dir.mktmpdir('haishinkit-screen-capture-tests-') do |directory|
  executable = File.join(directory, 'ScreenCaptureFrameConverterTests')
  abort 'Frame test compilation failed' unless system('xcrun', 'swiftc',
    File.join(root, 'Examples/iOS/ScreenCaptureFrameConverter.swift'),
    File.join(__dir__, 'ScreenCaptureFrameConverterTests.swift'), '-o', executable)
  abort 'Frame tests failed' unless system(executable)
  publishing = File.join(directory, 'ScreenCapturePublishingTests')
  abort 'Publishing test compilation failed' unless system('xcrun', 'swiftc', '-swift-version', '6',
    File.join(root, 'Examples/iOS/ScreenCapturePublishingAttempt.swift'),
    File.join(root, 'Examples/iOS/ScreenCaptureEndpoint.swift'),
    File.join(__dir__, 'ScreenCapturePublishingTests.swift'), '-o', publishing)
  abort 'Publishing tests failed' unless system(publishing)
end
