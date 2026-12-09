#!/usr/bin/env ruby
# Run via scripts/with_xcode.rb after swift build --target HaishinKit.
require 'fileutils'
require 'tmpdir'
root = File.expand_path('../..', __dir__)
products = File.join(root, '.build/out/Products/Debug')
abort 'Build HaishinKit first.' unless File.exist?(File.join(products, 'HaishinKit.o'))
Dir.mktmpdir('scene-rights-import') do |directory|
  adapter = File.read(File.join(root, 'Examples/macOS/SceneFile.swift')).split('/// Converts the editor').first
  File.write(File.join(directory, 'Adapter.swift'), adapter)
  File.write(File.join(directory, 'Checks.swift'), <<~'SWIFT')
    import Foundation
    import HaishinKit
    @main struct Checks {
        static func main() throws {
            let node = ScreenObjectSnapshot(type: "container", id: "scene", size: .init(width: 640, height: 360))
            let plain = try SceneFile(snapshot: node).encoded()
            _ = try SceneFileDocument(wrapper: FileWrapper(regularFileWithContents: plain))
            let declared = try SceneFile(snapshot: node, rights: .init(assets: [.init(id: "background")])).encoded()
            let restored = try SceneFile(data: declared)
            precondition(restored.rights.assets.count == 1)
            do {
                _ = try SceneFileDocument(wrapper: FileWrapper(regularFileWithContents: declared))
                fatalError("The editor silently accepted a ledger it cannot retain")
            } catch let error as SceneFileError {
                precondition(error.message.contains("retain asset rights"))
            }
            print("PASS: macOS adapter accepts legacy-compatible scenes and rejects lossy rights imports")
        }
    }
  SWIFT
  command = ['xcrun', 'swiftc', '-parse-as-library', '-target', 'arm64-apple-macos12.0', '-I', products,
             File.join(directory, 'Adapter.swift'), File.join(directory, 'Checks.swift'),
             File.join(products, 'HaishinKit.o'), File.join(products, 'Logboard.o'), '-o', File.join(directory, 'checks')]
  abort 'Compilation failed.' unless system(*command)
  abort 'Import check failed.' unless system(File.join(directory, 'checks'))
end
