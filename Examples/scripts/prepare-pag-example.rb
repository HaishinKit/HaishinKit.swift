#!/usr/bin/env ruby
# Generate an opt-in project without changing the default package graph or sample project.
require 'fileutils'
root = File.expand_path('..', __dir__)
binary = ENV.fetch('PAG_XCFRAMEWORK_PACKAGE_DIR') { abort 'Set PAG_XCFRAMEWORK_PACKAGE_DIR to the self-built libpag-xcframework package.' }
abort 'Missing self-built XCFramework package' unless File.file?(File.join(binary, 'Package.swift')) && File.directory?(File.join(binary, 'libpag.xcframework'))
binary = File.realpath(binary)
File.write(File.join(root, '../PAGHaishinKit/.pag-binary-package-path'), binary + "\n")
FileUtils.touch(File.join(root, '../PAGHaishinKit/Package.swift'))
project = File.join(root, 'Examples-PAG.xcodeproj')
FileUtils.mkdir_p(project)
source = File.read(File.join(root, 'Examples.xcodeproj/project.pbxproj'))
notices = %w[THIRD-PARTY-LICENSES.txt SOURCE-NOTICE.txt SOURCES.json].map do |name|
  path = File.join(binary, 'libpag.xcframework/Licenses', name)
  abort "Missing license notice: #{path}" unless File.file?(path)
  "#{name}\n\n#{File.read(path)}"
end
File.write(File.join(root, 'PAGNotices.generated.txt'), File.read(File.join(root, '../LICENSE.md')) + "\n\n" + notices.join("\n\n"))
# Clone the existing iOS/macOS product links with independent identifiers.

ids = %w[D0C000012F20000000941209 D0C000022F20000000941209 D0C200012F20000000941209 D0C300012F20000000941209]
notice_ids = %w[D0C700002F20000000941209 D0C900012F20000000941209 D0C900022F20000000941209 D0C900032F20000000941209 D0C900042F20000000941209]
source = source.lines.flat_map do |line|
  if line.include?('LottieSampleLicense.txt') && notice_ids.any? { |id| line.include?(id) }
    extra = line.gsub('LottieSampleLicense.txt', 'PAGNotices.generated.txt').gsub(/D0C([0-9A-F]{21})/) { "E0D#{Regexp.last_match(1)}" }
    next [line, extra]
  end
  id = ids.find { |value| line.include?(value) }
  if id && line.include?('LottieHaishinKit')
    extra = line.gsub('LottieHaishinKit', 'PAGHaishinKit')
    ids.each { |value| extra = extra.gsub(value, value.sub('D0C', 'E0C')) }
    [line, extra]
  else
    line
  end
end.join
source = source.sub(/projectReferences = \([\s\S]*?\n\t\t\t\);/, 'projectReferences = ();')
source = source.sub('packageReferences = (', "packageReferences = (\n                E00000000000000000000001 /* PAGHaishinKit */,")
source = source.sub('/* Begin XCSwiftPackageProductDependency section */', <<~TEXT)
/* Begin XCLocalSwiftPackageReference section */
        E00000000000000000000001 /* PAGHaishinKit */ = {isa = XCLocalSwiftPackageReference; relativePath = ../PAGHaishinKit; };
/* End XCLocalSwiftPackageReference section */
/* Begin XCSwiftPackageProductDependency section */
TEXT
source = source.gsub('buildSettings = {', 'buildSettings = { HAISHINKIT_PAG_ENABLED = YES;')
source = source.sub('inputPaths = (', 'inputPaths = ("$(SRCROOT)/PAGNotices.generated.txt",')
File.write(File.join(project, 'project.pbxproj'), source)

FileUtils.cp_r(File.join(root, 'Examples.xcodeproj/xcshareddata'), project)
Dir[File.join(project, 'xcshareddata/xcschemes/*.xcscheme')].each do |path|
  File.write(path, File.read(path).gsub('container:Examples.xcodeproj', 'container:Examples-PAG.xcodeproj'))
end
workspace = File.join(root, 'Examples-PAG.xcworkspace')
FileUtils.mkdir_p(workspace)
File.write(File.join(workspace, 'contents.xcworkspacedata'), File.read(File.join(root, 'Examples.xcworkspace/contents.xcworkspacedata')).sub('Examples.xcodeproj', 'Examples-PAG.xcodeproj'))
puts workspace
