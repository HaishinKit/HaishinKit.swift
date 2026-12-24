#!/usr/bin/env ruby
# Run through scripts/with_xcode.rb after building the SDK. No @testable import.
require 'tmpdir'
root = File.expand_path('../..', __dir__)
products = File.join(root, '.build/out/Products/Debug')
output = ARGV[0] || File.join(root, 'build/scene-provider-example')
Dir.mktmpdir('scene-resource-provider') do |directory|
  executable = File.join(directory, 'custom-timer-fixture')
  command = ['xcrun', 'swiftc', '-parse-as-library', '-I', products,
             File.join(root, 'scripts/generate_custom_timer_scene.swift'),
             File.join(products, 'HaishinKit.o'), File.join(products, 'Logboard.o'), '-o', executable]
  abort 'External module compilation failed.' unless system(*command)
  abort 'Provider capture failed.' unless system(executable, output, File.join(root, 'LICENSE.md'))
end
