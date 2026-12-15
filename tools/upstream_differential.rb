#!/usr/bin/env ruby
# Compare our implementation and upstream in separate processes. Their BinData
# namespaces never share a VM. Only the documented compatible subset is tested;
# strict validation differences belong in test/conformance.rb.
#
# ruby tools/upstream_differential.rb
# BINDATA_UPSTREAM_LIB=/path/to/bindata/lib ruby tools/upstream_differential.rb
require "json"
require "rbconfig"
require "open3"

ROOT = File.expand_path("..", __dir__)
FIXTURE_PATH = File.join(ROOT, "test", "fixtures", "wire.json")
UPSTREAM_VERSION = "3.0.1"
# Upstream rounds this mixed-order layout to three bytes even though it emits
# four. Keep checking both observed results; local size follows actual bytes.
EXPECTED_DIFFERENCES = {
  'bits-order-switch' => {'num_bytes' => {'ours' => 4, 'upstream' => 3}}
}.freeze

def from_hex(hex)
  hex.scan(/../).map { |pair| pair.to_i(16).chr }.join.b
end

def normalize(value)
  value = value.snapshot if value.respond_to?(:snapshot)
  case value
  when Hash
    value.each_with_object({}) { |(key, item), hash| hash[key.to_s] = normalize(item) }
  when Array
    value.map { |item| normalize(item) }
  when String
    { "bytes" => value.unpack1("H*") }
  else
    value
  end
end

def build_case(test_case, implementation)
  if test_case.fetch("kind") == "standalone_integer"
    options = {}
    options[:overflow] = test_case.fetch("overflow").to_sym if implementation == "ours" && test_case.key?("overflow")
    if test_case["generic"] && implementation == "ours"
      klass = test_case["signed"] ? BinData::Int : BinData::Uint
      options[:bits] = test_case.fetch("bits")
      options[:endian] = test_case.fetch("endian").to_sym
    else
      prefix = test_case["signed"] ? "Int" : "Uint"
      suffix = test_case.fetch("endian") == "little" ? "le" : "be"
      klass = BinData.const_get("#{prefix}#{test_case.fetch('bits')}#{suffix}")
    end
    if test_case.key?("initial_value")
      options[:initial_value] = test_case.fetch("initial_value")
      object = klass.new(options)
    else
      object = klass.new(test_case.fetch("value"), options)
    end
    object.assign(test_case.fetch("assign")) if test_case.key?("assign")
    return [object, ->(bytes) { klass.new(options).read(bytes) }]
  end

  klass = Class.new(BinData::Record)
  values = {}
  case test_case.fetch("kind")
  when "integer", "generic_integer"
    klass.endian(test_case.fetch("endian").to_sym)
    options = {}
    options[:overflow] = test_case.fetch("overflow").to_sym if implementation == "ours" && test_case.key?("overflow")
    if test_case.fetch("kind") == "generic_integer" && implementation == "ours"
      options[:bits] = test_case.fetch("bits")
      options[:signed] = test_case.fetch("signed")
      klass.integer(:number, options)
    else
      type = test_case["type"] || "#{test_case['signed'] ? 'int' : 'uint'}#{test_case.fetch('bits')}"
      klass.send(type.to_sym, :number, options)
    end
    values[:number] = test_case.fetch("value")
  when "string"
    data = from_hex(test_case.fetch("value_hex"))
    klass.string(:data, length: data.bytesize)
    values[:data] = data
  when "stringz"
    klass.stringz(:text)
    values[:text] = test_case.fetch("value")
  when "array"
    items = test_case.fetch("values")
    klass.endian(:little)
    klass.array(:items, type: :uint16, initial_length: items.length)
    values[:items] = items
  when "nested"
    klass.uint8(:tag)
    if implementation == "upstream"
      klass.differential_point(:position)
    else
      klass.record(:position, type: DifferentialPoint)
    end
    values = { tag: 7, position: test_case.fetch("value").transform_keys(&:to_sym) }
  when "packet"
    payload = from_hex(test_case.fetch("payload_hex"))
    klass.endian(:little)
    klass.uint16(:kind)
    klass.uint32(:payload_len)
    klass.string(:payload, read_length: :payload_len)
    values = { kind: test_case.fetch("tag"), payload_len: payload.bytesize, payload: payload }
  when "archive_entry"
    label = from_hex(test_case.fetch("label_hex"))
    klass.endian(:little)
    klass.uint16(:version)
    klass.uint32(:entry_id)
    klass.uint16(:category)
    klass.uint32(:timestamp)
    klass.uint16(:label_len)
    klass.string(:label, read_length: :label_len)
    values = test_case.fetch("value").transform_keys(&:to_sym)
    values[:label_len] = label.bytesize
    values[:label] = label
  else
    raise "unknown fixture kind"
  end
  [klass.new(values), ->(bytes) { klass.read(bytes) }]
end

if ARGV[0] == "--worker"
  implementation = ARGV.fetch(1)
  if implementation == "upstream"
    if ENV["BINDATA_UPSTREAM_LIB"]
      $LOAD_PATH.unshift(File.expand_path(ENV.fetch("BINDATA_UPSTREAM_LIB")))
    else
      require "rubygems"
      gem "bindata", "= #{UPSTREAM_VERSION}"
    end
    require "bindata"
    unless BinData::VERSION == UPSTREAM_VERSION
      abort "Expected upstream BinData #{UPSTREAM_VERSION}, loaded #{BinData::VERSION}."
    end
  else
    require File.join(ROOT, "lib", "bindata")
  end

  class DifferentialPoint < BinData::Record
    endian :little
    int32 :x
    int32 :y
  end

  results = JSON.parse(File.read(FIXTURE_PATH)).map do |test_case|
    object, decoder = build_case(test_case, implementation)
    assigned = normalize(object)
    bytes = object.to_binary_s
    decoded = decoder.call(from_hex(test_case.fetch("hex")))
    {
      "name" => test_case.fetch("name"),
      "hex" => bytes.unpack1("H*"),
      "num_bytes" => object.num_bytes,
      "assigned" => assigned,
      "decoded" => normalize(decoded)
    }
  end
  require_relative 'upstream_features'
  results.concat(FeatureDifferential.run)
  require_relative 'upstream_array_layout'
  results.concat(ArrayLayoutDifferential.run)
  require_relative 'upstream_registry_endian'
  results.concat(RegistryEndianDifferential.run)
  require_relative 'upstream_value_lifecycle'
  results.concat(ValueLifecycleDifferential.run)
  require_relative 'upstream_delayed'
  results.concat(DelayedDifferential.run)
  require_relative 'upstream_sections'
  results.concat(SectionDifferential.run)
  require_relative 'upstream_scanning'
  results.concat(ScanningDifferential.run)
  puts JSON.generate({
    "implementation" => implementation,
    "version" => BinData.const_defined?(:VERSION) ? BinData::VERSION : "unknown",
    "cases" => results
  })
  exit
end

def run_worker(implementation)
  out, err, status = Open3.capture3(RbConfig.ruby, __FILE__, "--worker", implementation)
  unless status.success?
    warn err
    if implementation == "upstream"
      warn "Install bindata #{UPSTREAM_VERSION}, or set BINDATA_UPSTREAM_LIB to the pinned source lib directory."
    end
    abort "#{implementation} worker failed (#{status.exitstatus})"
  end
  JSON.parse(out)
end

upstream = run_worker("upstream")
ours = run_worker("ours")
expected = JSON.parse(File.read(FIXTURE_PATH)).to_h { |entry| [entry.fetch("name"), entry.fetch("hex")] }
upstream_by_name = upstream.fetch("cases").to_h { |entry| [entry.fetch("name"), entry] }
failures = []
ours.fetch("cases").each do |entry|
  name = entry.fetch("name")
  oracle = upstream_by_name.fetch(name)
  fields = (entry.keys | oracle.keys).select { |key| entry[key] != oracle[key] }
  (EXPECTED_DIFFERENCES[name] || {}).each do |field, values|
    if entry[field] == values['ours'] && oracle[field] == values['upstream']
      fields.delete(field)
    else
      failures << "#{name}: documented #{field} difference changed"
    end
  end
  unless fields.empty?
    failures << "#{name}: local result differs from upstream (#{fields.join(', ')})"
  end
  golden = entry['expected_hex'] || expected.fetch(name)
  failures << "#{name}: local bytes differ from independent fixture" unless entry.fetch("hex") == golden
  failures << "#{name}: upstream bytes differ from independent fixture" unless oracle.fetch("hex") == golden
end
if failures.empty?
  puts "#{ours.fetch('cases').length} differential cases passed against upstream BinData #{upstream.fetch('version')} (#{EXPECTED_DIFFERENCES.length} documented size difference)."
else
  abort failures.join("\n")
end
