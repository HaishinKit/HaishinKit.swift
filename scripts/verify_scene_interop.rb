#!/usr/bin/env ruby
# Compare the small interop fixtures after expansion, never compressed ZIP bytes.
require 'json'
require 'open3'

def normalize(value)
  case value
  when Hash
    value.reject { |_, item| item.nil? }.transform_values { |item| normalize(item) }
  when Array
    value.map { |item| normalize(item) }
  else
    value
  end
end

def entries(path)
  names, status = Open3.capture2('/usr/bin/unzip', '-Z1', path)
  abort "Cannot list #{path}" unless status.success?
  names.lines.map(&:chomp).to_h do |name|
    bytes, status = Open3.capture2('/usr/bin/unzip', '-p', path, name)
    abort "Cannot extract #{name}" unless status.success?
    value = if ['manifest.json', 'scene.json', 'rights.json'].include?(name)
              parsed = JSON.parse(bytes)
              name == 'rights.json' ? normalize(parsed) : parsed
            else
              bytes.b
            end
    [name, value]
  end
end

abort 'Usage: ruby verify_scene_interop.rb ORIGINAL.scene RETURNED.scene' unless ARGV.length == 2
original, returned = ARGV.map { |path| entries(path) }
different = (original.keys | returned.keys).select { |name| original[name] != returned[name] }
abort "Expanded archives differ: #{different.join(', ')}" unless different.empty?
puts 'PASS: entry set, JSON, credits and exact media bytes match'
