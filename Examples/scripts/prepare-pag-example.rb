#!/usr/bin/env ruby
# Generate an opt-in project without changing the default package graph or sample project.
require 'fileutils'
require 'rbconfig'
require 'digest'
require 'tmpdir'
require 'pathname'
require 'json'
root = File.expand_path('..', __dir__)
package_path = ENV.fetch('PAG_SCREEN_OBJECTS_PACKAGE_DIR') { ENV.fetch('PAG_HAISHINKIT_PACKAGE_DIR', File.expand_path('../../PAGScreenObjects', root)) }
abort 'Clone https://github.com/HaishinKit/PAGScreenObjects.git beside HaishinKit.swift or set PAG_SCREEN_OBJECTS_PACKAGE_DIR.' unless File.file?(File.join(package_path, 'Package.swift'))
module_directory = File.realpath(package_path)
relative_package_path = Pathname.new(module_directory).relative_path_from(Pathname.new(root)).to_s
configuration = File.join(module_directory, '.pag-binary-package-path')
manifest = File.join(module_directory, 'Package.swift')
# SwiftPM caches manifest contents, but does not track the ignored configuration file.
# A path-free stamp invalidates both CLI and Xcode caches when switching binaries.
refresh_manifest = lambda do |value|
  source = File.read(manifest)
  updated = source.sub(/^\/\/ PAG binary configuration: .*$/, "// PAG binary configuration: #{value}")
  abort 'Missing PAG binary configuration marker' unless source.match?(/^\/\/ PAG binary configuration: /)
  File.write(manifest, updated) if updated != source
end
# Keep a previously generated workspace, its notices and dependency selection together
# if resolution or generation fails (including abort/SystemExit).
paths = [manifest, configuration, File.join(root, "PAGNotices.generated.txt"),
         File.join(root, "Examples-PAG.xcodeproj"), File.join(root, "Examples-PAG.xcworkspace")]
# Keep the inode stable: unlinking the lock file could let another process bypass it.
File.open(File.join(root, '.pag-generation.lock'), File::RDWR | File::CREAT, 0o600) do |project_lock|
  project_lock.flock(File::LOCK_EX)
  File.open(File.join(module_directory, ".pag-generation.lock"), File::RDWR | File::CREAT, 0o600) do |lock|
    lock.flock(File::LOCK_EX)
    Dir.mktmpdir("pag-example-backup-") do |directory|
      backups = paths.each_with_index.to_h do |path, index|
        saved = File.join(directory, index.to_s)
        present = File.exist?(path) || File.symlink?(path)
        FileUtils.cp_r(path, saved, preserve: true) if present
        [path, present ? saved : nil]
      end
      completed = false
      begin
        if (binary = ENV['PAG_XCFRAMEWORK_PACKAGE_DIR'])
          abort 'Missing self-built XCFramework package' unless File.file?(File.join(binary, 'Package.swift')) && File.directory?(File.join(binary, 'libpag.xcframework'))
          binary = File.realpath(binary)
          File.write(configuration, binary + "\n")
          refresh_manifest.call(Digest::SHA256.hexdigest(binary))
          framework = File.join(binary, 'libpag.xcframework')
        else
          FileUtils.rm_f(configuration)
          refresh_manifest.call('release')
          # Resolve through SwiftPM so notices come from the exact checksum-verified binary.
          wrapper = File.expand_path('../scripts/with_xcode.rb', root)
          abort 'Could not resolve the released PAG binary' unless system(RbConfig.ruby, wrapper, 'swift', 'package', '--package-path', module_directory, 'resolve')
          frameworks = Dir[File.join(module_directory, '.build/artifacts/libpag-xcframework/**/libpag.xcframework')].select { |path| File.directory?(path) }
          abort 'Expected one resolved libpag XCFramework' unless frameworks.size == 1
          framework = frameworks.first
        end
        project = File.join(root, 'Examples-PAG.xcodeproj')
        FileUtils.mkdir_p(project)
        source = File.read(File.join(root, 'Examples.xcodeproj/project.pbxproj'))
        notices = %w[THIRD-PARTY-LICENSES.txt SOURCE-NOTICE.txt SOURCES.json].map do |name|
          path = File.join(framework, 'Licenses', name)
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
          if id && line.include?('LottieScreenObjects')
            extra = line.gsub('LottieScreenObjects', 'PAGScreenObjects')
            ids.each { |value| extra = extra.gsub(value, value.sub('D0C', 'E0C')) }
            extra = extra.sub(/package = [^;]+; /, '')
            extra = extra.sub('productName = PAGScreenObjects;', 'package = E00000000000000000000001; productName = PAGScreenObjects;')
            [line, extra]
          else
            line
          end
        end.join
        source = source.sub(/projectReferences = \([\s\S]*?\n\t\t\t\);/, 'projectReferences = ();')
        source = source.sub('packageReferences = (', "packageReferences = (\n                E00000000000000000000001 /* PAGScreenObjects */,")
        source = source.sub('/* Begin XCSwiftPackageProductDependency section */', <<~TEXT)
        /* Begin XCLocalSwiftPackageReference section */
                E00000000000000000000001 /* PAGScreenObjects */ = {isa = XCLocalSwiftPackageReference; relativePath = #{JSON.generate(relative_package_path)}; };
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
        completed = true
      ensure
        unless completed
          backups.each do |path, saved|
            FileUtils.rm_rf(path)
            FileUtils.cp_r(saved, path, preserve: true) if saved
          end
        end
      end
    end
  end
end
