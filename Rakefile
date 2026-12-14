require 'rake'
require 'rbconfig'

desc 'Run the shared record conformance suite on CRuby'
task :ruby do
  sh RbConfig.ruby, 'tools/test_cruby.rb'
end

desc 'Compile and run the standalone portable C codec tests'
task :native do
  mkdir_p 'build'
  sh ENV.fetch('CC', 'cc'), '-std=c99', '-Wall', '-Wextra', '-Werror',
     '-Wconversion', '-pedantic', '-Iinclude', 'src/codec.c',
     'tools/test_native.c', '-o', 'build/test_native'
  sh './build/test_native'
end

desc 'Run C codecs under AddressSanitizer and UndefinedBehaviorSanitizer'
task :sanitize do
  mkdir_p 'build'
  sh ENV.fetch('CC', 'cc'), '-std=c99', '-Wall', '-Wextra', '-Werror',
     '-Wconversion', '-pedantic', '-g', '-fsanitize=address,undefined',
     '-fno-omit-frame-pointer', '-Iinclude', 'src/codec.c',
     'tools/test_native.c', '-o', 'build/test_native_sanitize'
  sh './build/test_native_sanitize'
end

desc 'Compare independent wire fixtures with upstream BinData in a separate VM'
task :differential do
  sh RbConfig.ruby, 'tools/upstream_differential.rb'
end

desc 'Run CRuby and portable C tests (mruby builds use build_config/ci.rb)'
task :test => [:ruby, :native]
task :default => :test
