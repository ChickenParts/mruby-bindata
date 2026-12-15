# Lazy parameters and parent/index scopes shared by records and scalar types.
module BinData
  # Keep expression dispatch in one place. Method objects retain their bound
  # receiver; unbound methods select the nearest compatible enclosing object.
  module Expressions
    def self.callable?(value)
      value.is_a?(Proc) ||
        (Object.const_defined?(:Method) && value.is_a?(::Method)) ||
        (Object.const_defined?(:UnboundMethod) && value.is_a?(::UnboundMethod))
    end

    def self.evaluate(expression, scope, *args)
      return scope.instance_exec(*args, &expression) if expression.is_a?(Proc)
      if Object.const_defined?(:Method) && expression.is_a?(::Method)
        return expression.call(*args)
      end
      if Object.const_defined?(:UnboundMethod) && expression.is_a?(::UnboundMethod)
        cursor, visited = scope, []
        while cursor
          if visited.any? { |object| object.equal?(cursor) } || visited.length >= 128
            raise SchemaError, 'cyclic or excessively deep expression scope'
          end
          visited << cursor
          receiver = cursor.respond_to?(:__expression_receiver) ? cursor.__expression_receiver : cursor
          return expression.bind(receiver).call(*args) if receiver.is_a?(expression.owner)
          cursor = receiver.respond_to?(:parent) ? receiver.parent : nil
        end
        raise SchemaError, 'unbound expression has no compatible receiver'
      end
      raise SchemaError, 'expression must be a Proc, Method, or UnboundMethod'
    end
  end

  # Evaluation overrides are local to a single expression. No parameter or
  # record state is changed, including when an expression raises.
  class ExpressionScope
    def initialize(receiver, overrides)
      @receiver, @overrides = receiver, overrides.dup.freeze
      freeze
    end

    def __expression_receiver; @receiver; end

    def evaluate_parameter(expression, overrides = nil)
      return ExpressionScope.new(@receiver, @overrides.merge(overrides)).evaluate_parameter(expression) if overrides
      if Expressions.callable?(expression)
        Expressions.evaluate(expression, self)
      elsif expression.is_a?(Symbol) && @overrides.key?(expression)
        @overrides[expression]
      else
        @receiver.evaluate_parameter(expression)
      end
    end

    def eval_parameter(name, overrides = nil)
      @receiver.eval_parameter(name, @overrides.merge(overrides || {}))
    end

    def method_missing(name, *args, &block)
      return @overrides[name] if args.empty? && !block && @overrides.key?(name)
      return @receiver.__send__(name, *args, &block) if @receiver.respond_to?(name, true)
      super
    end

    def respond_to_missing?(name, include_private = false)
      @overrides.key?(name) || @receiver.respond_to?(name, include_private) || super
    end
  end

  # A controlled view keeps upstream's inspection/declaration API while
  # preserving immutable inherited schemas.
  class AcceptedParameters
    def initialize(owner); @owner = owner; end
    def mandatory(*names); @owner.mandatory_parameters(*names); end
    def optional(*names); @owner.optional_parameters(*names); end
    def default(values = nil); @owner.default_parameters(values); end
    def mutually_exclusive(*names); @owner.mutually_exclusive_parameters(*names); end
    def all; @owner.parameter_names; end
  end

  module ParameterDeclarations
    def inherited(subclass)
      super
      BinData.track_type_class(subclass) if BinData.respond_to?(:track_type_class)
      if respond_to?(:__inherit_endian_schema)
        __inherit_endian_schema(subclass)
      end
    end

    def bindata_name
      value = name
      value && !value.empty? ? BinData::Registry.underscore_name(value).to_sym : nil
    end

    def accepted_parameters
      @accepted_parameters ||= AcceptedParameters.new(self)
    end

    def search_namespace(*names)
      declare_type_search(:@search_namespaces, names) unless names.empty?
      inherited_parameters(:search_namespace, :@search_namespaces)
    end

    def search_prefix(*names)
      declare_type_search(:@search_prefixes, names) unless names.empty?
      inherited_parameters(:search_prefix, :@search_prefixes)
    end

    def type_namespace
      return @type_namespace if @type_namespace
      return superclass.type_namespace if !name && superclass.respond_to?(:type_namespace)
      parts = (name || '').split('::')
      parts.pop
      parts.join('::')
    end

    def __set_type_namespace(namespace)
      parameter_schema_mutable!
      unless namespace.is_a?(Symbol) || namespace.is_a?(::String) || namespace.is_a?(Module)
        raise SchemaError, 'a type namespace must have a name'
      end
      value = namespace.is_a?(Module) ? namespace.name : namespace.to_s
      raise SchemaError, 'an anonymous namespace cannot be used' unless value
      @type_namespace = value.dup.freeze
    end

    def type_resolution_defaults
      { :namespace => type_namespace, :search_namespace => search_namespace,
        :search_prefix => search_prefix }
    end

    # Builtin class forms use the declaration site's hints, just like their
    # Symbol forms. A named custom type resolves its own schema lexically.
    def descriptor_resolution_defaults(defaults)
      own = type_resolution_defaults
      parts = (name || '').split('::')
      builtin = parts.length == 2 && parts[0] == 'BinData' &&
        BinData.builtin_type_name?(Registry.underscore_name(parts[1]).to_sym)
      builtin ? own.merge(defaults) : defaults.merge(own)
    end

    def mandatory_parameters(*names)
      declare_parameters(:@mandatory_parameters, names) unless names.empty?
      inherited_parameters(:mandatory_parameters, :@mandatory_parameters)
    end
    alias mandatory_parameter mandatory_parameters

    def optional_parameters(*names)
      declare_parameters(:@optional_parameters, names) unless names.empty?
      inherited_parameters(:optional_parameters, :@optional_parameters)
    end
    alias optional_parameter optional_parameters

    def default_parameters(values = nil)
      unless values.nil?
        parameter_schema_mutable!
        raise SchemaError, 'default parameters require a Hash' unless values.is_a?(::Hash)
        values.each_key { |name| validate_parameter_name(name) }
        @parameter_defaults = (@parameter_defaults || {}).merge(values).freeze
      end
      parameter_defaults
    end
    alias default_parameter default_parameters

    def mutually_exclusive_parameters(*names)
      unless names.empty?
        parameter_schema_mutable!
        names.each { |name| validate_parameter_name(name) }
        pairs = (@mutually_exclusive_parameters || []).dup
        names.each_with_index do |left, index|
          names[(index + 1)..-1].each do |right|
            raise SchemaError, 'a parameter cannot exclude itself' if left == right
            pair = [left, right].freeze
            pairs << pair unless pairs.any? { |existing| existing == pair || existing == pair.reverse }
          end
        end
        @mutually_exclusive_parameters = pairs.freeze
      end
      inherited_parameters(:mutually_exclusive_parameters, :@mutually_exclusive_parameters)
    end
    alias mutually_exclusive_parameter mutually_exclusive_parameters

    def parameter_defaults
      inherited = superclass.respond_to?(:parameter_defaults) ? superclass.parameter_defaults : {}
      inherited.merge(@parameter_defaults || {}).freeze
    end

    def parameter_names
      (mandatory_parameters + optional_parameters + parameter_defaults.keys).uniq.freeze
    end

    # Keep expressions unevaluated. Descriptors perform their own complete
    # option validation, including common options such as initial_value.
    def prepare_parameters(options)
      raise SchemaError, 'parameters must be a Hash' unless options.is_a?(::Hash)
      result = parameter_defaults.merge(options)
      mandatory_parameters.each do |name|
        raise SchemaError, "missing mandatory parameter #{name}" unless result.key?(name)
      end
      mutually_exclusive_parameters.each do |pair|
        if result.key?(pair[0]) && result.key?(pair[1])
          raise SchemaError, "parameters #{pair[0]} and #{pair[1]} are mutually exclusive"
        end
      end
      result
    end

    def lock_parameters!
      @parameters_locked = true
      superclass.lock_parameters! if superclass.respond_to?(:lock_parameters!)
    end

    private

    def declare_type_search(variable, names)
      parameter_schema_mutable!
      values = []
      names.each do |name|
        entries = name.is_a?(::Array) ? name : [name]
        entries.each do |entry|
          unless entry.is_a?(Symbol) || entry.is_a?(::String) || entry.is_a?(Module)
            raise SchemaError, 'type searches require named namespaces or prefixes'
          end
          text = entry.is_a?(Module) ? entry.name : entry.to_s
          raise SchemaError, 'type searches cannot use anonymous or empty names' if !text || text.empty?
          values << text.dup.freeze
        end
      end
      instance_variable_set(variable, ((instance_variable_get(variable) || []) + values).uniq.freeze)
    end

    def inherited_parameters(method, variable)
      inherited = superclass.respond_to?(method) ? superclass.__send__(method) : []
      (inherited + (instance_variable_get(variable) || [])).uniq.freeze
    end

    def declare_parameters(variable, names)
      parameter_schema_mutable!
      names.each { |name| validate_parameter_name(name) }
      instance_variable_set(variable, ((instance_variable_get(variable) || []) + names).uniq.freeze)
    end

    def validate_parameter_name(name)
      raise SchemaError, 'parameter names must be Symbols' unless name.is_a?(Symbol)
      unless name == :name || name == :type
        if Object.instance_methods.include?(name) || Parameterized.instance_methods.include?(name)
          raise SchemaError, "parameter #{name} shadows an expression method"
        end
      end
    end

    def parameter_schema_mutable!
      if @parameters_locked || @schema_locked
        raise SchemaError, 'parameter schema is already in use'
      end
    end
  end

  module Parameterized
    attr_reader :parent, :index

    def __initialize_parameters(parameters, schema_class = nil)
      @parameter_schema = schema_class || self.class
      all = @parameter_schema.prepare_parameters(parameters)
      @parameter_inputs = {}
      @parameters = {}
      @parameter_schema.parameter_names.each do |name|
        @parameter_inputs[name] = parameters[name] if parameters.key?(name)
        @parameters[name] = all[name] if all.key?(name)
      end
      @parameter_inputs.freeze
      @parameters.freeze
      @parameter_evaluating = {}
      self
    end

    def __bind(parent, index = nil)
      cursor, depth = parent, 0
      while cursor
        raise SchemaError, 'cyclic parent binding' if cursor.equal?(self)
        depth += 1
        raise SchemaError, 'parent binding is too deep' if depth > 128
        cursor = cursor.respond_to?(:parent) ? cursor.parent : nil
      end
      @parent = parent
      @index = index.nil? && parent && parent.respond_to?(:index) ? parent.index : index
      self
    end

    def has_parameter?(name)
      @parameters && @parameters.key?(name)
    end

    def get_parameter(name)
      @parameters && @parameters[name]
    end

    def eval_parameter(name, overrides = nil)
      unless @parameter_schema && @parameter_schema.parameter_names.include?(name)
        raise SchemaError, "unknown parameter #{name}"
      end
      unless overrides.nil? || overrides.is_a?(::Hash)
        raise SchemaError, 'parameter evaluation overrides must be a Hash'
      end
      return nil unless @parameters.key?(name)
      __guard_parameter(name) do
        scope = @parameter_inputs.key?(name) && @parent ? @parent : self
        scope.evaluate_parameter(@parameters[name], overrides)
      end
    end

    def evaluate_parameter(expression, overrides = nil)
      if overrides
        raise SchemaError, 'parameter evaluation overrides must be a Hash' unless overrides.is_a?(::Hash)
        return ExpressionScope.new(self, overrides).evaluate_parameter(expression)
      end
      if Expressions.callable?(expression)
        Expressions.evaluate(expression, self)
      elsif expression.is_a?(Symbol)
        __resolve_parameter_name(expression)
      else
        expression
      end
    end

    def __resolve_parameter_name(name)
      if @parameter_schema && @parameter_schema.parameter_names.include?(name)
        return eval_parameter(name)
      end
      if respond_to?(name, true)
        return __guard_parameter(name) { __send__(name) }
      end
      return @parent.evaluate_parameter(name) if @parent
      raise SchemaError, "unknown parameter or field #{name}"
    end

    def __can_resolve_parameter_name?(name)
      return true if @parameter_schema && @parameter_schema.parameter_names.include?(name)
      return true if respond_to?(name, true)
      @parent && @parent.__can_resolve_parameter_name?(name)
    end

    def element_scope(index)
      ElementScope.new(self, index)
    end

    def method_missing(name, *args, &block)
      if args.empty? && !block && @parameter_schema && @parameter_schema.parameter_names.include?(name)
        return eval_parameter(name)
      end
      if args.empty? && !block && @parent && @parent.respond_to?(name)
        return @parent.__send__(name)
      end
      super
    end

    def respond_to_missing?(name, include_private = false)
      (@parameter_schema && @parameter_schema.parameter_names.include?(name)) ||
        (@parent && @parent.respond_to?(name, include_private)) || super
    end

    private

    def __guard_parameter(name)
      @parameter_evaluating ||= {}
      raise SchemaError, "cyclic parameter or method #{name}" if @parameter_evaluating[name]
      @parameter_evaluating[name] = true
      begin
        yield
      ensure
        @parameter_evaluating.delete(name)
      end
    end
  end

  # Arrays remain ordinary Ruby Arrays. A small immutable scope supplies the
  # element index without changing the containing record's mutable state.
  class ElementScope
    attr_reader :parent, :index
    def initialize(parent, index)
      @parent, @index = parent, index
      freeze
    end

    def evaluate_parameter(expression, overrides = nil)
      if overrides
        raise SchemaError, 'parameter evaluation overrides must be a Hash' unless overrides.is_a?(::Hash)
        return ExpressionScope.new(self, overrides).evaluate_parameter(expression)
      end
      if Expressions.callable?(expression)
        Expressions.evaluate(expression, self)
      elsif expression == :index
        @index
      elsif expression == :parent
        @parent
      elsif expression.is_a?(Symbol)
        @parent.evaluate_parameter(expression)
      else
        expression
      end
    end

    def element_scope(index); ElementScope.new(self, index); end
    def eval_parameter(name, overrides = nil); @parent.eval_parameter(name, overrides); end
    def __can_resolve_parameter_name?(name)
      name == :index || name == :parent || @parent.__can_resolve_parameter_name?(name)
    end
    def type_context; @parent.type_context; end
    def active_type_context; @parent.active_type_context; end
    def copy_type_default(value, context = nil); @parent.copy_type_default(value, context); end
    def default_copy_context; @parent.default_copy_context; end
    def defer_type_validation(descriptor, value, scope = self)
      @parent.defer_type_validation(descriptor, value, scope)
    end

    def method_missing(name, *args, &block)
      return @parent.__send__(name, *args, &block) if @parent.respond_to?(name)
      super
    end
    def respond_to_missing?(name, include_private = false)
      @parent.respond_to?(name, include_private) || super
    end
  end

  Record.extend(ParameterDeclarations)
  Record.include(Parameterized)
end
