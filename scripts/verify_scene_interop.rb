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
              if name == 'rights.json'
                normalize(parsed)
              elsif name == 'scene.json' && parsed.is_a?(Hash) && parsed['scenes'].is_a?(Array)
                parsed['scenes'].each { |entry| entry['rights'] = normalize(entry.fetch('rights')) }
                parsed
              else
                parsed
              end
            else
              bytes.b
            end
    [name, value]
  end
end

allow_credit_format = ARGV.delete('--allow-credit-format')
abort 'Usage: ruby verify_scene_interop.rb [--allow-credit-format] ORIGINAL.scene RETURNED.scene' unless ARGV.length == 2
original, returned = ARGV.map { |path| entries(path) }
different = (original.keys | returned.keys).select do |name|
  next false if allow_credit_format && name == 'CREDITS.txt' && original.key?(name) && returned.key?(name)
  original[name] != returned[name]
end
abort "Expanded archives differ: #{different.join(', ')}" unless different.empty?
if allow_credit_format
  root = original.fetch('scene.json')
  ledgers = root['scenes'].is_a?(Array) ? root['scenes'].map { |entry| entry.fetch('rights') } : [original.fetch('rights.json', {'assets' => []})]
  values = ledgers.flat_map do |ledger|
    ([ledger['scene']].compact + ledger.fetch('assets')).flat_map do |entry|
      [entry['title'], *(entry['creators'] || []), *(entry['rightsHolders'] || []), entry['sourceUrl'], entry['credit'], entry['modifications'], *(entry['license'] || {}).values].compact.reject(&:empty?)
    end
  end
  [original, returned].each do |archive|
    credits = archive.fetch('CREDITS.txt').dup.force_encoding('UTF-8')
    abort 'Invalid credits UTF-8' unless credits.valid_encoding?
    values.each { |value| abort "Missing attribution in credits: #{value}" unless credits.include?(value) }
  end
  puts 'PASS: entry set, collection JSON, per-scene rights and exact media match; credit attribution retained'
else
  puts 'PASS: entry set, JSON, credits and exact media bytes match'
end
