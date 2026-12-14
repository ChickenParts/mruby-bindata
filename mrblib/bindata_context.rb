# Lazy parameters and parent/index scopes shared by records and scalar types.
module BinData
  module ParameterDeclarations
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
      if values
        parameter_schema_mutable!
        raise SchemaError, 'default parameters require a Hash' unless values.is_a?(::Hash)
        values.each_key { |name| validate_parameter_name(name) }
        @parameter_defaults = (@parameter_defaults || {}).merge(values).freeze
      end
      parameter_defaults
    end
    alias default_parameter default_parameters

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
      result
    end

    def lock_parameters!
      @parameters_locked = true
      superclass.lock_parameters! if superclass.respond_to?(:lock_parameters!)
    end

    private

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

    def eval_parameter(name)
      unless @parameter_schema && @parameter_schema.parameter_names.include?(name)
        raise SchemaError, "unknown parameter #{name}"
      end
      return nil unless @parameters.key?(name)
      __guard_parameter(name) do
        scope = @parameter_inputs.key?(name) && @parent ? @parent : self
        scope.evaluate_parameter(@parameters[name])
      end
    end

    def evaluate_parameter(expression)
      if expression.is_a?(Proc)
        instance_exec(&expression)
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

    def evaluate_parameter(expression)
      if expression.is_a?(Proc)
        instance_exec(&expression)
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
    def eval_parameter(name); @parent.eval_parameter(name); end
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
