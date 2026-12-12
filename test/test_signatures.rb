# frozen_string_literal: true

require "minitest/autorun"
require "branchout"

class SignaturesTest < Minitest::Test
  def test_module_function_visibility
    begin
      require "rbs"
    rescue LoadError
      skip "the types group is omitted on Ruby 3.3"
    end

    loader = RBS::EnvironmentLoader.new
    loader.add(path: Pathname(__dir__).parent + "sig")
    env = RBS::Environment.from_loader(loader).resolve_type_names
    builder = RBS::DefinitionBuilder.new(env: env)
    branchout = RBS::TypeName.parse("::Branchout")
    singleton = builder.build_singleton(branchout).methods
    instance = builder.build_instance(branchout).methods

    assert Branchout.respond_to?(:explore)
    assert_equal :public, singleton.fetch(:explore).accessibility
    %i[defining_file parse_inputs loaded_helper spec_type_of].each do |name|
      assert Branchout.singleton_class.private_method_defined?(name)
      assert_equal :private, singleton.fetch(name).accessibility
      assert_equal :private, instance.fetch(name).accessibility
      assert_equal instance.fetch(name).method_types, singleton.fetch(name).method_types
    end

    # Support's module_function does not extend into the nested class.
    key = RBS::TypeName.parse("::Branchout::Emitters::Support::SymbolKey")
    to_s_method = builder.build_instance(key).methods.fetch(:to_s)
    assert_equal key, to_s_method.defined_in
    assert_equal :public, to_s_method.accessibility
    refute_equal key, builder.build_singleton(key).methods.fetch(:to_s).defined_in
  end
end
