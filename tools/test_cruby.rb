#!/usr/bin/env ruby
# No testing-gem dependency: mirror the small mruby assert interface used by
# test/conformance.rb, so the identical behavioral tests run on both VMs.
require_relative "../lib/bindata"

class BinDataAssertionFailure < StandardError; end

$bindata_cases = 0
$bindata_failures = []
$bindata_checks = 0

def assert(description)
  $bindata_cases += 1
  result = yield
  raise BinDataAssertionFailure, "test returned false" if result == false
  puts "PASS #{description}" if ENV["VERBOSE"]
  true
rescue Exception => error # match a harness: report failures and continue
  raise if error.is_a?(Interrupt) || error.is_a?(SystemExit)
  $bindata_failures << [description, error]
  warn "FAIL #{description}: #{error.class}: #{error.message}"
  warn "  #{error.backtrace.first}" if error.backtrace && error.backtrace.first
  false
end

def assert_equal(expected, actual)
  $bindata_checks += 1
  return true if expected == actual
  raise BinDataAssertionFailure, "expected #{expected.inspect}, got #{actual.inspect}"
end

def assert_true(actual)
  assert_equal(true, actual)
end

def assert_false(actual)
  assert_equal(false, actual)
end

def assert_raise(*classes)
  $bindata_checks += 1
  begin
    yield
  rescue Exception => error
    return true if classes.any? { |klass| error.is_a?(klass) }
    raise BinDataAssertionFailure,
          "expected #{classes.map(&:to_s).join(' or ')}, got #{error.class}: #{error.message}"
  end
  raise BinDataAssertionFailure,
        "expected #{classes.map(&:to_s).join(' or ')}, but nothing was raised"
end

load File.expand_path("../test/conformance.rb", __dir__)
load File.expand_path("../test/edge_cases.rb", __dir__)
native_tests = File.expand_path("../test/native_binding.rb", __dir__)
load native_tests if File.file?(native_tests)
puts "#{$bindata_cases} cases, #{$bindata_checks} checks, #{$bindata_failures.length} failures"
exit($bindata_failures.empty? ? 0 : 1)
