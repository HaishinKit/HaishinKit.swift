#!/usr/bin/env ruby
# Run local checks with the same Xcode selected by GitHub Actions.
require 'open3'

version = File.read(File.expand_path('../.xcode-version', __dir__)).strip
abort 'Invalid .xcode-version' unless version.match?(/\A\d+\.\d+(?:\.\d+)?\z/)
candidates = [ENV['DEVELOPER_DIR'],
              "/Applications/Xcode_#{version}.app/Contents/Developer",
              "/Applications/Xcode_#{version}.0.app/Contents/Developer",
              "/Applications/Xcode-#{version}.0.app/Contents/Developer",
              '/Applications/Xcode.app/Contents/Developer'].compact
selected = candidates.find do |path|
  next false unless File.directory?(path)
  output, status = Open3.capture2e({ 'DEVELOPER_DIR' => path }, 'xcodebuild', '-version')
  status.success? && output.lines.first.to_s.strip == "Xcode #{version}"
end
abort "Install Xcode #{version}, or set DEVELOPER_DIR to that version." unless selected
ENV['DEVELOPER_DIR'] = selected
warn Open3.capture2e('xcodebuild', '-version').first

if ARGV == ['--github-env']
  abort 'GITHUB_ENV is missing' if ENV['GITHUB_ENV'].to_s.empty?
  File.open(ENV.fetch('GITHUB_ENV'), 'a') { |file| file.puts "DEVELOPER_DIR=#{selected}" }
else
  abort 'Usage: ruby scripts/with_xcode.rb COMMAND [ARGS...]' if ARGV.empty?
  exec(*ARGV)
end
