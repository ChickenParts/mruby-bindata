MRuby::Gem::Specification.new('mruby-bindata') do |spec|
  spec.license = 'MIT'
  spec.author = 'ChickenParts contributors'
  spec.summary = 'Bounded binary records for mruby with a BinData-style Ruby DSL'
  spec.version = '0.1.0'
  spec.add_dependency 'mruby-bigint'
  spec.add_dependency 'mruby-metaprog'
  spec.add_dependency 'mruby-object-ext'
  spec.add_dependency 'mruby-class-ext'
  spec.add_dependency 'mruby-string-ext'
  spec.add_dependency 'mruby-enum-ext'
  spec.add_dependency 'mruby-method'
end
