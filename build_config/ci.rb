# Run from an mruby checkout:
# MRUBY_CONFIG=/absolute/path/to/mruby-bindata/build_config/ci.rb ruby minirake all test
MRuby::Build.new do |conf|
  toolchain :gcc
  # Start with only the executable gems: this catches undeclared dependencies
  # and avoids pulling socket/IO/regexp test suites into a serializer build.
  conf.gem core: 'mruby-bin-mruby'
  conf.gem core: 'mruby-bin-mrbc'
  conf.cc.defines << 'MRB_INT32' if ENV['BINDATA_INT32'] == '1'
  conf.cc.defines << 'MRB_UTF8_STRING' if ENV['BINDATA_UTF8'] == '1'
  if ENV['BINDATA_SANITIZE'] == '1'
    conf.cc.flags << '-fsanitize=address,undefined' << '-fno-omit-frame-pointer'
    conf.linker.flags << '-fsanitize=address,undefined'
  end
  conf.gem File.expand_path('..', __dir__)
  conf.enable_test
end
