require 'fileutils'
require 'json'
require 'minitest/autorun'
require 'open3'
require 'rbconfig'
require 'tmpdir'
require 'timeout'

class PagProjectGenerationTest < Minitest::Test
  def test_generated_workspace_keeps_notice_inputs_and_dependency_consistency
    repository = File.expand_path('../..', __dir__)
    Dir.mktmpdir('pag-project-test-') do |directory|
      root = File.join(directory, 'HaishinKit.swift')
      examples = File.join(root, 'Examples')
      FileUtils.mkdir_p(File.join(examples, 'scripts'))
      FileUtils.mkdir_p(File.join(examples, 'Examples.xcodeproj'))
      FileUtils.mkdir_p(File.join(examples, 'Examples.xcworkspace'))
      pag_package = File.join(directory, 'PAGScreenObjects')
      FileUtils.mkdir_p(pag_package)
      FileUtils.cp(File.join(repository, 'LICENSE.md'), root)
      manifest = File.join(pag_package, 'Package.swift')
      # Exercise the generator's configuration contract with a standalone package,
      # keeping the regular review lane independent of the external PAG repository.
      release_manifest = <<~SWIFT
        // swift-tools-version:6.0
        import Foundation
        import PackageDescription
        // PAG binary configuration: release
        let configuration = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent(".pag-binary-package-path")
        let path = try? String(contentsOf: configuration, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        let binary: Package.Dependency = path.map { .package(name: "libpag-xcframework", path: $0) } ?? .package(url: "https://github.com/HaishinKit/libpag-xcframework.git", exact: "4.5.106")
        let package = Package(name: "PAGScreenObjects", dependencies: [binary])
      SWIFT
      File.write(manifest, release_manifest)
      %w[Examples.xcodeproj/project.pbxproj Examples.xcworkspace/contents.xcworkspacedata scripts/prepare-pag-example.rb].each do |name|
        FileUtils.cp(File.join(repository, 'Examples', name), File.join(examples, name))
      end
      FileUtils.cp_r(File.join(repository, 'Examples/Examples.xcodeproj/xcshareddata'), File.join(examples, 'Examples.xcodeproj'))
      binary = File.join(directory, 'renamed-binary-package')
      FileUtils.mkdir_p(File.join(binary, 'libpag.xcframework/Licenses'))
      File.write(File.join(binary, 'Package.swift'), '// test binary placeholder')
      %w[THIRD-PARTY-LICENSES.txt SOURCE-NOTICE.txt SOURCES.json].each do |name|
        File.write(File.join(binary, 'libpag.xcframework/Licenses', name), "test notice #{name}\n")
      end
      original = File.read(File.join(examples, 'Examples.xcodeproj/project.pbxproj'))
      generated = File.join(examples, 'Examples-PAG.xcodeproj/project.pbxproj')
      2.times do |iteration|
        environment = { 'PAG_SCREEN_OBJECTS_PACKAGE_DIR' => nil, 'PAG_HAISHINKIT_PACKAGE_DIR' => nil, 'PAG_XCFRAMEWORK_PACKAGE_DIR' => binary }
        if iteration == 1
          environment['PAG_SCREEN_OBJECTS_PACKAGE_DIR'] = pag_package
          environment['PAG_HAISHINKIT_PACKAGE_DIR'] = File.join(directory, 'missing-legacy-checkout')
        end
        output, error, status = Open3.capture3(environment, RbConfig.ruby, File.join(examples, 'scripts/prepare-pag-example.rb'))
        assert status.success?, output + error
        json, error, status = Open3.capture3('plutil', '-convert', 'json', '-o', '-', generated)
        assert status.success?, error
        objects = JSON.parse(json).fetch('objects')
        package_reference = objects.fetch('E00000000000000000000001')
        assert_equal '../../PAGScreenObjects', package_reference.fetch('relativePath')
        products = objects.values.select { |object| object['productName'] == 'PAGScreenObjects' }
        assert_equal 2, products.size
        assert products.all? { |object| object['package'] == 'E00000000000000000000001' }
        phase = objects.values.find { |object| object['isa'] == 'PBXShellScriptBuildPhase' && object['name'] == 'Bundle License Notices' }
        refute_nil phase
        inputs = phase.fetch('inputPaths')
        assert_includes inputs, '$(SRCROOT)/LottieSampleLicense.txt'
        assert_includes inputs, '$(SRCROOT)/PAGNotices.generated.txt'
        assert_equal inputs.uniq, inputs
      end
      first_configuration = File.read(manifest)
      refute_equal release_manifest, first_configuration,
                   'Selecting a local binary must invalidate the cached release manifest'
      other_binary = File.join(directory, 'another-binary-package')
      FileUtils.cp_r(binary, other_binary)
      output, error, status = Open3.capture3({ 'PAG_SCREEN_OBJECTS_PACKAGE_DIR' => nil, 'PAG_HAISHINKIT_PACKAGE_DIR' => nil, 'PAG_XCFRAMEWORK_PACKAGE_DIR' => other_binary }, RbConfig.ruby, File.join(examples, 'scripts/prepare-pag-example.rb'))
      assert status.success?, output + error
      refute_equal first_configuration, File.read(manifest),
                   'Changing the local path must invalidate the cached manifest'
      configuration = File.join(pag_package, '.pag-binary-package-path')
      paths = [manifest, configuration, File.join(examples, 'PAGNotices.generated.txt'),
               File.join(examples, 'Examples-PAG.xcodeproj'), File.join(examples, 'Examples-PAG.xcworkspace')]
      previous = snapshot(paths)
      broken_binary = File.join(directory, 'incomplete-binary-package')
      FileUtils.cp_r(binary, broken_binary)
      FileUtils.rm(File.join(broken_binary, 'libpag.xcframework/Licenses/SOURCE-NOTICE.txt'))
      FileUtils.mkdir_p(File.join(root, 'scripts'))
      File.write(File.join(root, 'scripts/with_xcode.rb'), "exit 1\n")
      [{ 'PAG_SCREEN_OBJECTS_PACKAGE_DIR' => nil, 'PAG_HAISHINKIT_PACKAGE_DIR' => nil, 'PAG_XCFRAMEWORK_PACKAGE_DIR' => broken_binary }, { 'PAG_SCREEN_OBJECTS_PACKAGE_DIR' => nil, 'PAG_HAISHINKIT_PACKAGE_DIR' => nil, 'PAG_XCFRAMEWORK_PACKAGE_DIR' => nil }].each do |environment|
        output, error, status = Open3.capture3(environment, RbConfig.ruby, File.join(examples, 'scripts/prepare-pag-example.rb'))
        refute status.success?, output + error
        assert_equal previous, snapshot(paths), 'Failure must retain the previous binary, notices and generated workspace together'
        dependency = manifest_dependency(repository, pag_package, environment)
        assert_equal File.realpath(other_binary), dependency.dig('fileSystem', 0, 'path'),
                     'A lingering environment variable must not override the restored binary selection'
      end
      paths.drop(1).each { |path| FileUtils.rm_rf(path) }
      File.write(manifest, release_manifest)
      initial = snapshot(paths)
      _, _, status = Open3.capture3({ 'PAG_SCREEN_OBJECTS_PACKAGE_DIR' => nil, 'PAG_HAISHINKIT_PACKAGE_DIR' => nil, 'PAG_XCFRAMEWORK_PACKAGE_DIR' => broken_binary }, RbConfig.ruby, File.join(examples, 'scripts/prepare-pag-example.rb'))
      refute status.success?
      assert_equal initial, snapshot(paths), 'A failed first generation must not leave partial configuration or outputs'
      dependency = manifest_dependency(repository, pag_package, { 'PAG_SCREEN_OBJECTS_PACKAGE_DIR' => nil, 'PAG_HAISHINKIT_PACKAGE_DIR' => nil, 'PAG_XCFRAMEWORK_PACKAGE_DIR' => broken_binary })
      assert_equal ['4.5.106'], dependency.dig('sourceControl', 0, 'requirement', 'exact'),
                   'An unsuccessful first override must leave the published binary selected'
      release_notices = File.join(pag_package, '.build/artifacts/libpag-xcframework/libpag/libpag.xcframework/Licenses')
      FileUtils.mkdir_p(release_notices)
      %w[THIRD-PARTY-LICENSES.txt SOURCE-NOTICE.txt SOURCES.json].each do |name|
        File.write(File.join(release_notices, name), "public release notice #{name}\n")
      end
      File.write(File.join(other_binary, 'libpag.xcframework/Licenses/THIRD-PARTY-LICENSES.txt'), "local B license\n")
      File.write(File.join(root, 'scripts/with_xcode.rb'), <<~RUBY)
        gate = ENV.fetch('PAG_TEST_GATE')
        File.write(File.join(gate, 'entered'), 'ready')
        sleep 0.01 until File.exist?(File.join(gate, 'resume'))
        exit(ENV['PAG_TEST_RESOLVE_FAIL'] == '1' ? 1 : 0)
      RUBY
      [false, true].each do |fail_public|
        gate = File.join(directory, "overlap-#{fail_public}")
        FileUtils.mkdir_p(gate)
        local_binary = fail_public ? binary : other_binary
        processes = []
        begin
          public_run = Open3.popen3({ 'PAG_SCREEN_OBJECTS_PACKAGE_DIR' => nil, 'PAG_HAISHINKIT_PACKAGE_DIR' => nil, 'PAG_XCFRAMEWORK_PACKAGE_DIR' => nil, 'PAG_TEST_GATE' => gate,
                                     'PAG_TEST_RESOLVE_FAIL' => fail_public ? '1' : '0' },
                                   RbConfig.ruby, File.join(examples, 'scripts/prepare-pag-example.rb'))
          processes << public_run
          public_run[0].close
          Timeout.timeout(10) { sleep 0.01 until File.exist?(File.join(gate, 'entered')) }
          local_run = Open3.popen3({ 'PAG_SCREEN_OBJECTS_PACKAGE_DIR' => nil, 'PAG_HAISHINKIT_PACKAGE_DIR' => nil, 'PAG_XCFRAMEWORK_PACKAGE_DIR' => local_binary }, RbConfig.ruby,
                                  File.join(examples, 'scripts/prepare-pag-example.rb'))
          processes << local_run
          local_run[0].close
          assert_nil local_run[3].join(1), 'The second generation must wait while the first is resolving'
          File.write(File.join(gate, 'resume'), 'continue')
          public_status, local_status = Timeout.timeout(20) { [public_run[3].value, local_run[3].value] }
          assert_equal !fail_public, public_status.success?, public_run[2].read
          assert local_status.success?, local_run[2].read
          assert_equal File.realpath(local_binary), File.read(configuration).strip
          notices = File.read(File.join(examples, 'PAGNotices.generated.txt'))
          %w[THIRD-PARTY-LICENSES.txt SOURCE-NOTICE.txt SOURCES.json].each do |name|
            assert_includes notices, File.read(File.join(local_binary, 'libpag.xcframework/Licenses', name))
          end
        ensure
          File.write(File.join(gate, 'resume'), 'continue')
          processes.each do |process|
            unless process[3].join(10)
              Process.kill('TERM', process[3].pid) rescue nil
              process[3].join(5)
            end
            process.first(3).each { |io| io.close unless io.closed? }
          end
        end
      end
      assert_equal original, File.read(File.join(examples, 'Examples.xcodeproj/project.pbxproj'))
    end
  end

  def manifest_dependency(repository, pag_package, environment)
    output, error, status = Open3.capture3(environment, RbConfig.ruby, File.join(repository, 'scripts/with_xcode.rb'),
                                         'swift', 'package', '--package-path', pag_package,
                                         '--scratch-path', File.join(pag_package, 'manifest-test-build'), '--manifest-cache', 'none', 'dump-package')
    assert status.success?, output + error
    JSON.parse(output).fetch('dependencies').last
  end

  def snapshot(paths)
    paths.to_h do |path|
      contents = if File.directory?(path)
                   Dir.glob(path + '/**/*', File::FNM_DOTMATCH).select { |entry| File.file?(entry) }.to_h { |entry| [entry, File.binread(entry)] }
                 elsif File.file?(path)
                   File.binread(path)
                 end
      [path, contents]
    end
  end
end
