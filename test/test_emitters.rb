# frozen_string_literal: true

require "minitest/autorun"
require "date"
require "json"
require "open3"
require "branchout"
require_relative "support/cli"

class EmitterTest < Minitest::Test
  parallelize_me!

  ROOT = File.expand_path("..", __dir__)
  BIN = File.join(ROOT, "bin/branchout")

  # The local that holds a nonliteral return must leave the receiver
  # available to after. A named subject must not hide RSpec's match.
  def test_the_return_does_not_shadow_the_receiver_or_the_matcher
    Dir.mktmpdir do |dir|
      target = File.join(dir, "value.rb")
      File.write(target, <<~RUBY)
        class Value
          attr_reader :touched
          def match
            @touched = true
            [Object.new]
          end
        end
      RUBY
      inputs = File.join(dir, "inputs.json")
      File.write(inputs, JSON.generate({"inputs" => [{"after" => {"ruby" => "value.touched"}}]}))
      {"minitest" => "value_test.rb", "rspec" => "value_spec.rb"}.each do |format, file|
        path = File.join(dir, file)
        _, err, status = run_cli("explore", target, "Value#match", "--inputs", inputs, "--strategy", "inputs",
                                 "--random", "0", "--seed", "1", "--emit-tests", path, "--format", format)
        assert status.success?, err
        assert_includes File.read(path), "value.touched"
        args = format == "rspec" ? ["-rrspec/autorun", "-e", ""] : []
        out, err, status = Open3.capture3(RbConfig.ruby, *args, path, chdir: dir)
        assert status.success?, "#{out}#{err}"
      end
    end
  end

  def test_a_receiver_named_match_keeps_its_name_in_after_and_leaves_the_matcher_callable
    Dir.mktmpdir do |dir|
      target = File.join(dir, "match.rb")
      File.write(target, <<~RUBY)
        class Match
          attr_reader :touched
          def branchout_match
            @touched = true
            ["match(", Object.new]
          end
        end
      RUBY
      inputs = File.join(dir, "inputs.json")
      File.write(inputs, JSON.generate({"inputs" => [{"after" => {"ruby" => "match.touched"}}]}))
      path = File.join(dir, "match_spec.rb")
      _, err, status = run_cli("explore", target, "Match#branchout_match", "--inputs", inputs, "--strategy", "inputs",
                               "--random", "0", "--seed", "1", "--emit-tests", path, "--format", "rspec")
      assert status.success?, err
      assert_includes File.read(path), "expect(match.touched).to be(true)"
      out, err, status = Open3.capture3(RbConfig.ruby, "-rrspec/autorun", "-e", "", path, chdir: dir)
      assert status.success?, "#{out}#{err}"
    end
  end

  def test_an_incomplete_step_or_observation_cannot_render_empty_code
    step = Branchout::Emitters::RSpec::Step.new(kind: :before, label: "setup")
    assert_raises(Branchout::Error) { step.source }
    pin = Branchout::Engine::Pin.new(input: Branchout::Input.new(args: []), varying: :whole)
    assert_raises(Branchout::Error) { Branchout::Emitters.after_varying_warning(pin) }
  end

  def test_format_resolution
    assert_equal "minitest", Branchout::Emitters.resolve(nil, "out/magic_test.rb")
    assert_equal "rspec", Branchout::Emitters.resolve(nil, "spec/generated/magic_value_spec.rb")
    assert_equal "minitest", Branchout::Emitters.resolve("minitest", "spec/generated/magic_value_spec.rb")
    assert_equal "rspec", Branchout::Emitters.resolve("rspec", "test/generated/magic_value_test.rb")
    error = assert_raises(Branchout::Error) { Branchout::Emitters.resolve("pytest", "x.rb") }
    assert_match(/format must be/, error.message)
  end

  def test_rspec_emitter_matches_minitest_cases
    Dir.mktmpdir do |dir|
      inputs = File.join(dir, "inputs.json")
      File.write(inputs, JSON.generate({
        "inputs" => [{ "args" => [0, 0] }, { "args" => [11, 11] }, { "args" => [24, 12] }]
      }))
      spec = File.join(dir, "scale_spec.rb")
      test = File.join(dir, "scale_test.rb")
      _out, err, status = run_cli(
        "explore", "test/fixtures/scale.rb", "FixtureScale.scale",
        "--inputs", inputs, "--strategy", "inputs", "--random", "0",
        "--emit-tests", spec
      )
      assert status.success?, err
      _out, err, status = run_cli(
        "explore", "test/fixtures/scale.rb", "FixtureScale.scale",
        "--inputs", inputs, "--strategy", "inputs", "--random", "0",
        "--emit-tests", test, "--format", "minitest"
      )
      assert status.success?, err

      spec_source = File.read(spec)
      test_source = File.read(test)
      assert_includes spec_source, "RSpec.describe FixtureScale do\n  describe \".scale\" do\n"
      assert_includes spec_source, "expect(described_class.scale(0, 0)).to eq(:out_of_range)"
      assert_includes spec_source, "expect(described_class.scale(11, 11)).to eq(-91)"
      assert_includes spec_source, 'expect { described_class.scale(24, 12) }.to raise_error(ZeroDivisionError, "divided by 0")'
      refute_includes spec_source, "require \"minitest"
      assert_includes test_source, "assert_equal :out_of_range, FixtureScale.scale(0, 0)"
      assert_includes test_source, "assert_raises(ZeroDivisionError)"
      assert_equal spec_source, File.read(spec)
    end
  end

  # A name says what the test pins. An input that no other input shares its
  # words with keeps its name when inputs are added.
  def test_emitted_names_say_what_they_pin
    Dir.mktmpdir do |dir|
      sources = [[[0, 0], [24, 12]], [[0, 0], [24, 12], [11, 11], [-3, 5]]].map do |list|
        inputs = File.join(dir, "inputs.json")
        File.write(inputs, JSON.generate({ "inputs" => list }))
        %w[scale_test.rb scale_spec.rb].map do |name|
          out = File.join(dir, name)
          _out, err, status = run_cli(
            "explore", "test/fixtures/scale.rb", "FixtureScale.scale",
            "--inputs", inputs, "--strategy", "inputs", "--random", "0", "--emit-tests", out
          )
          assert status.success?, err
          File.read(out)
        end
      end
      test_names = sources.map { |test, _spec| test.scan(/^  def (test_\w+)$/).flatten }
      assert_match(/\Atest_0_0_returns_out_of_range\z/, test_names[0][0])
      assert_match(/\Atest_24_12_raises_zero_division_error\z/, test_names[0][1])
      assert_includes test_names[1], "test_neg3_5_returns_out_of_range"
      assert_empty test_names[0] - test_names[1]
      assert_equal test_names[1].uniq, test_names[1]

      spec_names = sources.map { |_test, spec| spec.scan(/^    it (".*") do$/).flatten }
      assert_equal ['"returns :out_of_range when a is 0 and b is 0"', '"raises ZeroDivisionError when a is 24 and b is 12"'], spec_names[0]
      assert_empty spec_names[0] - spec_names[1]
    end
  end

  def test_a_target_that_mutates_its_arguments_sees_the_values_the_test_passes
    Dir.mktmpdir do |dir|
      inputs = File.join(dir, "inputs.json")
      File.write(inputs, JSON.generate({ "inputs" => [[[], "a"]] }))
      test = File.join(dir, "grow_test.rb")
      stdout, err, status = run_cli(
        "explore", "--verbose", "test/fixtures/grow.rb", "FixtureGrow.add",
        "--inputs", inputs, "--strategy", "inputs", "--random", "0",
        "--emit-tests", test
      )
      assert status.success?, err
      assert_includes stdout, "input: [[],\"a\"]"
      assert_includes stdout, "EXCEPTIONS\n(none)"
      assert_includes File.read(test), "#{thawed_comment("    ")}    assert_equal :one, FixtureGrow.add([], +\"a\")\n"

      _out, err, status = Open3.capture3(RbConfig.ruby, test)
      assert status.success?, err
    end
  end

  # A reviewer reads each arm an input took as its line, the condition as
  # written (elsif, a modifier unless, a ternary), and the arm.
  def test_the_covers_comment_names_each_arm_by_its_line_and_condition
    Dir.mktmpdir do |dir|
      inputs = File.join(dir, "inputs.json")
      File.write(inputs, JSON.generate({ "inputs" => [[0, "x"]] }))
      test = File.join(dir, "review_test.rb")
      spec = File.join(dir, "review_spec.rb")
      [test, spec].each do |path|
        _stdout, err, status = run_cli(
          "explore", "test/fixtures/review.rb", "FixtureReview.rate",
          "--inputs", inputs, "--strategy", "inputs", "--random", "0", "--emit-tests", path
        )
        assert status.success?, err
      end
      covers = <<~TEXT
        # covers:
        #   line 5: unless rate.is_a?(Numeric) -> else
        #   line 6: label = note&.strip -> &. receiver present
        #   line 7: if rate > 10 -> else
        #   line 9: elsif rate.zero? -> then
        #   line 10: label ? :zero_noted : :zero -> then
      TEXT
      assert_includes File.read(test), covers.gsub(/^/, "    ")
      assert_includes File.read(spec), covers.gsub(/^/, "      ")
    end
    Dir.mktmpdir do |dir|
      inputs = File.join(dir, "inputs.json")
      File.write(inputs, JSON.generate({ "inputs" => [[5]] }))
      test = File.join(dir, "count_test.rb")
      _stdout, err, status = run_cli(
        "explore", "test/fixtures/review.rb", "FixtureReview.count",
        "--inputs", inputs, "--strategy", "inputs", "--random", "0", "--emit-tests", test
      )
      assert status.success?, err
      assert_includes File.read(test), "    # covers:\n    #   line 17: while n > 3 -> body\n"
    end
    # A when arm sits on its own when line, and the else arm on its else.
    Dir.mktmpdir do |dir|
      inputs = File.join(dir, "inputs.json")
      File.write(inputs, JSON.generate({ "inputs" => [[2], [5], [9]] }))
      test = File.join(dir, "grade_test.rb")
      _stdout, err, status = run_cli(
        "explore", "test/fixtures/review.rb", "FixtureReview.grade",
        "--inputs", inputs, "--strategy", "inputs", "--random", "0", "--emit-tests", test
      )
      assert status.success?, err
      emitted = File.read(test)
      assert_includes emitted, "    # covers:\n    #   line 23: when 0..4\n"
      assert_includes emitted, "    # covers:\n    #   line 25: when 5 then :mid\n"
      assert_includes emitted, "    # covers:\n    #   line 26: case score else\n"
    end
  end

  THAWED_COMMENT = ["# With frozen Strings this input raised FrozenError, so its Strings are unfrozen (+\"...\").",
                    "# This value is from a second run, which saw what the first run changed before it raised and no " \
                    "savepoint undid, such as a global, a class variable, or a file."].freeze

  def thawed_comment(indent) = THAWED_COMMENT.map { |line| "#{indent}#{line}\n" }.join

  # A String reaches the target frozen, as a literal in an emitted test
  # does, so only a target that changes its argument gets an unfrozen copy.
  def test_a_string_argument_is_frozen_unless_the_target_changes_it
    Dir.mktmpdir do |dir|
      inputs = File.join(dir, "inputs.json")
      File.write(inputs, JSON.generate({ "inputs" => [["a"], ["ab"]] }))
      Dir.mktmpdir do |out|
        test = File.join(out, "label_test.rb")
        spec = File.join(out, "label_spec.rb")
        [test, spec].each do |path|
          _stdout, err, status = run_cli(
            "explore", "test/fixtures/label.rb", "FixtureLabel.shout",
            "--inputs", inputs, "--strategy", "inputs", "--random", "0", "--emit-tests", path
          )
          assert status.success?, err
        end
        source = File.read(test)
        assert_includes source, "assert_equal \"A\", FixtureLabel.shout(\"a\")"
        refute_includes source, "+\""
        refute_includes source, "FrozenError"
        assert_includes File.read(spec), "expect(described_class.shout(\"a\")).to eq(\"A\")"
        refute_includes File.read(spec), "+\""
        _out, err, status = Open3.capture3(RbConfig.ruby, test)
        assert status.success?, err
      end
    end
  end

  def test_an_input_that_raises_frozen_error_on_its_own_code_stays_frozen
    Dir.mktmpdir do |dir|
      inputs = File.join(dir, "inputs.json")
      File.write(inputs, JSON.generate({ "inputs" => [["a"]] }))
      test = File.join(dir, "label_test.rb")
      stdout, err, status = run_cli(
        "explore", "--verbose", "test/fixtures/label.rb", "FixtureLabel.stamp",
        "--inputs", inputs, "--strategy", "inputs", "--random", "0", "--emit-tests", test
      )
      assert status.success?, err
      assert_includes stdout, "class: FrozenError"
      source = File.read(test)
      assert_includes source, "FixtureLabel.stamp(\"a\")"
      refute_includes source, "FrozenError, so"
    end
  end

  def test_a_struct_whose_members_have_literals_is_pinned_by_value
    Dir.mktmpdir do |dir|
      inputs = File.join(dir, "inputs.json")
      File.write(inputs, JSON.generate({ "inputs" => [[1]] }))
      test = File.join(dir, "shape_test.rb")
      spec = File.join(dir, "shape_spec.rb")
      [test, spec].each do |destination|
        _out, err, status = run_cli(
          "explore", "test/fixtures/shape.rb", "FixtureShape.build",
          "--inputs", inputs, "--strategy", "inputs", "--random", "0", "--emit-tests", destination
        )
        assert status.success?, err
      end
      assert_includes File.read(test), "assert_equal FixtureShape::Point.new(x: 1), FixtureShape.build(1)"
      assert_includes File.read(spec), "expect(described_class.build(1)).to eq(FixtureShape::Point.new(x: 1))"
      _out, err, status = Open3.capture3(RbConfig.ruby, "-rrspec/autorun", "-e", "", spec)
      assert status.success?, err
      _out, err, status = Open3.capture3(RbConfig.ruby, test)
      assert status.success?, err
    end
  end

  # A Date, and a Data or Struct whose members all have a literal, are
  # pinned by value, so a test fails when a date moves by a day. A member
  # with no literal leaves its value object pinned by its class.
  def test_dates_and_value_objects_are_pinned_by_value
    Dir.mktmpdir do |dir|
      FileUtils.cp(File.join(ROOT, "test/fixtures/calendar.rb"), dir)
      inputs = File.join(dir, "inputs.json")
      receiver = { "ruby" => "FixtureCalendar.new(Date.new(2026, 1, 1))" }
      File.write(inputs, JSON.generate({ "inputs" => [0, 3].map { |days| { "receiver" => receiver, "args" => [days] } } }))
      emitted = %w[plan_test.rb plan_spec.rb].map do |name|
        destination = File.join(dir, name)
        _out, err, status = CLIProcess.run("explore", "calendar.rb", "FixtureCalendar#plan", "--inputs", inputs, "--strategy", "inputs",
                                    "--emit-tests", destination, chdir: dir)
        assert status.success?, err
        destination
      end
      value = '{ kind: "span", start_at: Date.new(2026, 1, 4), slots: [FixtureCalendar::Slot.new(name: "a", on: Date.new(2026, 1, 4), ' \
              'note: nil), FixtureCalendar::Pair.new(name: "b", on: Date.new(2026, 1, 1))] }'
      assert_includes File.read(emitted[0]), "assert_equal(#{value}, fixture_calendar.plan(3))"
      assert_includes File.read(emitted[1]), "expect(fixture_calendar.plan(3)).to eq(#{value})"
      run_emitted = ->(path) { Open3.capture3(RbConfig.ruby, *(path.end_with?("_spec.rb") ? ["-rrspec/autorun", "-e", ""] : []), path, chdir: dir) }
      emitted.each { |path| assert run_emitted.(path)[2].success?, run_emitted.(path)[1] }
      source = File.join(dir, "calendar.rb")
      File.write(source, File.read(source).sub("Pair.new(\"b\", @start)", "Pair.new(\"b\", @start + 1)"))
      emitted.each { |path| refute run_emitted.(path)[2].success?, "#{path} passed with a date moved by a day" }

      marks = File.join(dir, "marks_spec.rb")
      _out, err, status = CLIProcess.run("explore", "calendar.rb", "FixtureCalendar#marks", "--inputs", inputs, "--strategy", "inputs",
                                  "--emit-tests", marks, chdir: dir)
      assert status.success?, err
      assert_includes File.read(marks), "match([a_kind_of(FixtureCalendar::Mark).and(have_attributes(name: \"m\", at: a_kind_of(Object)))])"
    end
  end

  def test_a_hash_return_value_emits_valid_minitest
    Dir.mktmpdir do |dir|
      inputs = File.join(dir, "inputs.json")
      File.write(inputs, JSON.generate({ "inputs" => [[0]] }))
      test = File.join(dir, "shape_test.rb")
      _out, err, status = run_cli(
        "explore", "test/fixtures/shape.rb", "FixtureShape.build",
        "--inputs", inputs, "--strategy", "inputs", "--random", "0", "--emit-tests", test
      )
      assert status.success?, err
      # The expected Hash keeps the value's own key order, so a failure diff
      # lines up key by key with the actual value.
      assert_includes File.read(test), 'assert_equal({ "n" => 0, "as" => :zero }, FixtureShape.build(0))'
      _out, err, status = Open3.capture3(RbConfig.ruby, test)
      assert status.success?, err
    end
  end

  # NameError and NoMethodError reword their messages between Ruby 3.3 and
  # 3.4, so their pin is the missing name.
  def test_a_name_error_is_pinned_by_its_name_not_its_message
    Dir.mktmpdir do |dir|
      target = File.join(dir, "names.rb")
      File.write(target, "module T\n  def self.f(x) = x.zero? ? x.upcase : Missing\nend\n")
      inputs = File.join(dir, "inputs.json")
      File.write(inputs, JSON.generate({ "inputs" => [[0], [1]] }))
      test = File.join(dir, "names_test.rb")
      spec = File.join(dir, "names_spec.rb")
      [test, spec].each do |path|
        _out, err, status = run_cli(
          "explore", target, "T.f", "--inputs", inputs, "--strategy", "inputs", "--random", "0", "--emit-tests", path
        )
        assert status.success?, err
      end
      test_source = File.read(test)
      assert_includes test_source, "    error = assert_raises(NoMethodError) do\n      T.f(0)\n    end\n" \
                                   "    assert_equal :upcase, error.name\n"
      assert_includes test_source, "    assert_equal :Missing, error.name\n"
      refute_includes test_source, "undefined"
      spec_source = File.read(spec)
      assert_includes spec_source, "expect { described_class.f(0) }.to raise_error(NoMethodError) { |error| expect(error.name).to eq(:upcase) }"
      assert_includes spec_source, "expect { described_class.f(1) }.to raise_error(NameError) { |error| expect(error.name).to eq(:Missing) }"
      _out, err, status = Open3.capture3(RbConfig.ruby, test)
      assert status.success?, err
    end
  end

  # explore calls a private or protected method, and so does the emitted
  # test, through send. A private new is reached the same way.
  def test_private_and_protected_targets_and_a_private_new_are_called_through_send
    Dir.mktmpdir do |dir|
      cases = {
        "FixtureVault#check" => [{ "new" => [3], "args" => [3] }, { "new" => [3], "args" => [4] }],
        "FixtureVault#peek" => [{ "new" => [3], "args" => [3] }],
        "FixtureVault#unlock" => [{ "new" => [3], "args" => [4] }],
        "FixtureVault.seal" => [[""], ["a"]]
      }
      paths = cases.flat_map do |entry, list|
        inputs = File.join(dir, "inputs.json")
        File.write(inputs, JSON.generate({ "inputs" => list }))
        %w[test.rb spec.rb].map do |suffix|
          path = File.join(dir, "#{entry.tr("#.", "__").downcase}_#{suffix}")
          stdout, err, status = run_cli(
            "explore", "--verbose", "test/fixtures/vault.rb", entry,
            "--inputs", inputs, "--strategy", "inputs", "--random", "0", "--emit-tests", path
          )
          assert status.success?, err
          assert_includes stdout, "EXCEPTIONS\n(none)"
          path
        end
      end
      tests, specs = paths.partition { |path| path.end_with?("_test.rb") }
      # One process per format: each emitted file loads on its own.
      out, err, status = Open3.capture3(RbConfig.ruby, "-e", "ARGV.each { |path| require path }", *tests)
      assert status.success?, err + out
      assert_includes out, "6 runs, 6 assertions, 0 failures, 0 errors"
      out, err, status = Open3.capture3(RbConfig.ruby, "-rrspec/autorun", "-e", "", *specs)
      assert status.success?, err + out
      assert_includes out, "6 examples, 0 failures"
      sources = paths.map { |path| File.read(path) }.join
      assert_includes sources, "assert_equal :open, FixtureVault.send(:new, 3).send(:check, 3)"
      assert_includes sources, "let(:fixture_vault) { described_class.send(:new, 3) }"
      assert_includes sources, "expect(fixture_vault.send(:peek, 3)).to eq(:match)"
      assert_includes sources, "assert_equal :shut, FixtureVault.send(:new, 3).unlock(4)"
      assert_includes sources, 'expect(described_class.send(:seal, "")).to eq(:blank)'
    end
  end

  # A private new is not a dead end: its arguments still go in "new".
  def test_a_private_new_without_arguments_says_they_go_in_new
    Dir.mktmpdir do |dir|
      inputs = File.join(dir, "inputs.json")
      File.write(inputs, JSON.generate({ "inputs" => [[3]] }))
      _out, err, status = run_cli(
        "explore", "test/fixtures/vault.rb", "FixtureVault#check", "--inputs", inputs, "--strategy", "inputs", "--random", "0"
      )
      refute status.success?
      assert_includes err, "FixtureVault#initialize requires 1 argument; give it in \"new\" on each input. " \
                           "FixtureVault.new is private, so explore and the emitted tests call it through send."
    end
  end

  def test_a_nil_return_value_emits_assert_nil
    Dir.mktmpdir do |dir|
      inputs = File.join(dir, "inputs.json")
      File.write(inputs, JSON.generate({ "inputs" => [[-1]] }))
      test = File.join(dir, "shape_test.rb")
      _out, err, status = run_cli(
        "explore", "test/fixtures/shape.rb", "FixtureShape.build",
        "--inputs", inputs, "--strategy", "inputs", "--random", "0", "--emit-tests", test
      )
      assert status.success?, err
      assert_includes File.read(test), "assert_nil FixtureShape.build(-1)"
      _out, err, status = Open3.capture3(RbConfig.ruby, test)
      assert status.success?, err
    end
  end

  def test_literals_calls_and_class_names
    support = Branchout::Emitters::Support
    assert_equal '{ "b" => true, c: +"x", "a" => [nil, false], d?: 1, "e f": 2, "+": 3 }',
                 support.ruby_literal({ "b" => true, c: "x", "a" => [nil, false], d?: 1, "e f": 2, "+": 3 }, thawed: true)
    target = Struct.new(:singleton, :const_name, :method_name, :entry, :display_path, :path, :parameters, :positional)
                   .new(true, "Foo::Bar", :baz?, "Foo::Bar.baz?", "lib/bar.rb", File.join(ROOT, "lib/bar.rb"), [], [])
    input = Branchout::Input.new(args: [1], kwargs: { "z" => 1, "a b" => "s" })
    assert_equal [[], 'Foo::Bar.baz?(1, z: 1, "a b": "s")'], support.arrange(target, input)
    assert_equal [[], 'Foo::Bar.baz?(1, z: 1, "a b": +"s")'], support.arrange(target, input, thawed: true)
    target.singleton = false
    setup = [Branchout::Input::SetupCall.new("<<", Branchout::Input.new(args: ["x"])), Branchout::Input::SetupCall.new("clear", Branchout::Input.new(args: []))]
    assert_equal [["bar = Foo::Bar.new(2)", 'bar.send(:<<, "x")', "bar.clear"], "bar.baz?"],
                 support.arrange(target, Branchout::Input.new(args: [], receiver: Branchout::Input.new(args: [2]), setup: setup))
    { "HTTPClient" => "http_client", "Class" => "subject", "Error" => "subject", "X" => "x" }.each do |const, name|
      target.const_name = const
      assert_equal name, support.receiver_name(target), const
    end
    { "Class" => "object", "Example" => "object", "Loan" => "loan" }.each do |const, name|
      target.const_name = const
      assert_equal name, support.built_receiver_name(target), const
    end
    target.const_name = "Foo::Bar"
    target.singleton = true
    assert_equal "FooBarBazPredicateCharacterizationTest", support.class_name_for(target)
    target.method_name = :record_score!
    assert_equal "FooBarRecordScoreBangCharacterizationTest", support.class_name_for(target)
    target.method_name = :limit=
    assert_equal "FooBarLimitWriterCharacterizationTest", support.class_name_for(target)
    target.const_name = "JitCatch::Render"
    target.method_name = :run_text
    assert_equal "JitCatchRenderRunTextCharacterizationTest", support.class_name_for(target)
  end

  # A blank argument still shows in the name, and the outcome is cut at a
  # word boundary, with a Hash outcome named by its keys.
  def test_names_keep_blank_arguments_and_cut_at_word_boundaries
    pin = ->(args, value, error = nil) {
      Branchout::Engine::Pin.new(input: Branchout::Input.new(args: args), value: value, error: error, covers: [], thawed: false)
    }
    receipt = { discount: 50, discount_cents: 0, due_cents: 999, lines: [{ qty: 1 }] }
    error = Branchout::Runner::ExceptionInfo.new(class_name: "ArgumentError")
    names = Branchout::Emitters::Support.test_names([
      pin.(["   ", 1], nil, error),
      pin.([""], :ok),
      pin.([50], receipt),
      pin.([51], { "line_items" => [], sum: 0, "discount" => 1 }),
      pin.([1], "raised ArgumentError: bad quantity"),
      pin.([2], [[1, 2], [3]]),
      pin.([3], {})
    ])
    expected = [
      /\Atest_blank_1_raises_argument_error\z/,
      /\Atest_empty_returns_ok\z/,
      /\Atest_50_returns_discount_50\z/,
      /\Atest_51_returns_discount_1\z/,
      /\Atest_1_returns_raised_argumenterror\z/,
      /\Atest_2_returns_array_of_2\z/,
      /\Atest_3_returns_empty_hash\z/
    ]
    expected.zip(names).each { |pattern, name| assert_match pattern, name }

    # A Hash argument is named by its values, and a collection nested in an
    # argument by its kind, so a tree of arguments still reads.
    error = Branchout::Runner::ExceptionInfo.new(class_name: "QuintDriver::Unsupported")
    tree = [{ "kind" => "name", "name" => "l" }, { "kind" => "app", "args" => [{ "kind" => "int", "value" => -1 }] }]
    nested = Branchout::Engine::Pin.new(input: Branchout::Input.new(args: tree, kwargs: { "env" => 1 }), value: nil, error: error, covers: [], thawed: false)
    assert_match(/\Atest_name_l_app_args_1_env_1_raises_quint_driver\z/, Branchout::Emitters::Support.test_names([nested]).first)

    point = Struct.new(:x)
    long_word = "a" * 50
    names = Branchout::Emitters::Support.test_names([pin.([long_word], Set[1]), pin.([4], point.new(4))])
    assert_match(/\Atest_#{"a" * 40}_returns_set_1\z/, names[0])
    assert_match(/\Atest_4_returns_struct\z/, names[1])
  end

  # Inputs whose names would differ only in a digest are named by the leaves
  # that differ between them. A key one input lacks reads "none".
  def test_sibling_inputs_are_named_by_the_leaves_that_differ
    pin = ->(args) { Branchout::Engine::Pin.new(input: Branchout::Input.new(args: args), value: :ok, error: nil, covers: [], thawed: false) }
    head = ->(fields) { { "methods" => [{ "id" => "m1" }], "tests" => [{ "id" => "t1", "head" => fields }] } }
    pins = [
      pin.([head.({ "status" => "fail", "error_class" => "Minitest::Assertion" })]),
      pin.([head.({ "status" => "timeout", "error_class" => "Timeout" })]),
      pin.([head.({ "status" => "pass" })]),
      pin.([1]),
      pin.(["!"]),
      pin.(["?"])
    ]
    names = Branchout::Emitters::Support.test_names(pins)
    assert_equal "test_status_fail_and_error_class_minitest_returns_ok", names[0]
    assert_equal "test_status_timeout_and_error_class_timeout_returns_ok", names[1]
    assert_equal "test_status_pass_and_error_class_none_returns_ok", names[2]
    assert_equal "test_1_returns_ok", names[3]
    assert_match(/\Atest_text_returns_ok_\h{6}\z/, names[4])
    assert_match(/\Atest_text_returns_ok_\h{6}\z/, names[5])
    refute_equal names[4], names[5]
  end

  # Keywords, new, and setup calls are leaves too, and an empty collection
  # reads "empty".
  def test_siblings_differ_in_keywords_new_setup_and_empty_values
    support = Branchout::Emitters::Support
    pin = ->(input) { Branchout::Engine::Pin.new(input: input, value: :ok, error: nil, covers: [], thawed: false) }
    input = ->(**parts) { Branchout::Input.new(args: [], **parts) }
    call = ->(name, arg) { Branchout::Input::SetupCall.new(name, Branchout::Input.new(args: [arg])) }
    names = support.test_names([[{ "a" => [] }], [{ "a" => {} }], [{ "a" => 1 }]].map { |arg| pin.(Branchout::Input.new(args: [{ "x" => arg.first }])) })
    assert_match(/\Atest_a_empty_returns_ok_\h{6}\z/, names[0])
    assert_match(/\Atest_a_empty_returns_ok_\h{6}\z/, names[1])
    assert_equal "test_a_1_returns_ok", names[2]
    assert_equal %w[test_b_1_returns_ok test_b_2_returns_ok],
                 support.test_names([1, 2].map { |n| pin.(input.(kwargs: { "k" => { "a" => { "b" => n } } })) })
    assert_equal %w[test_b_1_returns_ok test_b_2_returns_ok],
                 support.test_names([1, 2].map { |n| pin.(input.(receiver: Branchout::Input.new(args: [{ "a" => { "b" => n } }]))) })
    assert_equal %w[test_b_1_returns_ok test_b_2_returns_ok],
                 support.test_names([1, 2].map { |n| pin.(input.(setup: [call.("add", { "a" => { "b" => n } })])) })
    names = support.test_names(%w[add! add?].map { |name| pin.(input.(setup: [call.(name, {})])) })
    names.each { |name| assert_match(/\Atest_add_returns_ok_\h{6}\z/, name) }
  end

  # Receivers whose new differs only in some keywords are named by those
  # keywords, and new takes its keywords in the input's order.
  def test_receivers_are_named_by_the_new_keywords_that_differ
    part = Branchout::Code.parse('"0190a6b2-7c1e-7d4b-9a2f-3c5d8e1f2a3b"')
    date = ->(month) { Branchout::Code.parse("Date.new(2026, #{month}, 1)") }
    pins = [[date.(1), nil], [date.(1), date.(3)], [date.(5), date.(3)]].map do |start_at, end_at|
      receiver = Branchout::Input.new(args: [], kwargs: { "start_at" => start_at, "end_at" => end_at, "part_id" => part, "quantity" => 1 })
      Branchout::Engine::Pin.new(input: Branchout::Input.new(args: [], kwargs: { "on" => date.(2) }, receiver: receiver),
                                 value: :ok, error: nil, covers: [], thawed: false)
    end
    target = Struct.new(:singleton, :const_name, :method_name, :entry, :display_path, :path, :parameters, :positional)
                   .new(false, "Booking", :status, "Booking#status", "lib/booking.rb", File.join(ROOT, "lib/booking.rb"), [], [])
    result = Branchout::Engine::Result.new(pins: pins, requires: [], load_paths: [], private_calls: [])
    spec = Branchout::Emitters.render("rspec", result, target, File.join(ROOT, "spec/booking_spec.rb"))
    assert_equal ['context "with start_at: Date.new(2026, 1, 1), end_at: nil"', 'context "with start_at: Date.new(2026, 1, 1), end_at: Date.new(2026, 3, 1)"',
                  'context "with start_at: Date.new(2026, 5, 1), end_at: Date.new(2026, 3, 1)"'],
                 spec.scan(/^ *(context .*) do$/).flatten
    assert_includes spec, "let(:booking) { described_class.new(start_at: Date.new(2026, 5, 1), end_at: Date.new(2026, 3, 1), " \
                          "part_id: \"0190a6b2-7c1e-7d4b-9a2f-3c5d8e1f2a3b\", quantity: 1) }"
    test = Branchout::Emitters.render("minitest", result, target, File.join(ROOT, "test/booking_test.rb"))
    assert_includes test, "Booking.new(start_at: Date.new(2026, 1, 1), end_at: nil, part_id: "

    # A sibling whose new takes other arguments or other keywords is no
    # sibling to compare keywords with.
    pins = [Branchout::Input.new(args: [], kwargs: { "x" => 1, "y" => 1 }), Branchout::Input.new(args: [5], kwargs: { "x" => 2, "y" => 1 }),
            Branchout::Input.new(args: [], kwargs: { "x" => 3 })].map do |receiver|
      Branchout::Engine::Pin.new(input: Branchout::Input.new(args: [], receiver: receiver), value: :ok, error: nil, covers: [], thawed: false)
    end
    spec = Branchout::Emitters.render("rspec", Branchout::Engine::Result.new(pins: pins, requires: [], load_paths: [], private_calls: []),
                                      target, File.join(ROOT, "spec/booking_spec.rb"))
    assert_equal ['context "with new(x: 1, y: 1)"', 'context "with new(5, x: 2, y: 1)"', 'context "with new(x: 3)"'],
                 spec.scan(/^ *(context .*) do$/).flatten
  end

  # Hash outcomes with the same keys are named by the scalar entries that
  # differ between them, so the name says how the results differ.
  def test_hash_outcomes_are_named_by_the_entries_that_differ
    snapshot = ->(due, discount) { { lines: [{ sku: "A" }], discount: 10, due_cents: due, discount_cents: discount } }
    pins = [[1, snapshot.(0, 1000)], [2, snapshot.(900, 100)], [3, :none]].map do |arg, value|
      Branchout::Engine::Pin.new(input: Branchout::Input.new(args: [arg]), value: value, error: nil, covers: [], thawed: false)
    end
    assert_equal %w[test_1_returns_due_cents_0 test_2_returns_due_cents_900 test_3_returns_none],
                 Branchout::Emitters::Support.test_names(pins)
  end

  def test_returned_keys_with_the_same_spelling_keep_their_own_values
    pins = [[0, 0], [1, 0], [0, 1]].map.with_index do |(first, second), index|
      value = { 1 => [first], "1" => { "key" => second } }
      Branchout::Engine::Pin.new(input: Branchout::Input.new(args: [index]), value: value, error: nil, covers: [], thawed: false)
    end
    assert_equal ['returns { 1 => [0], "1" => { "key" => 0 } }',
                  'returns { 1 => [1], "1" => { "key" => 0 } }',
                  'returns { 1 => [0], "1" => { "key" => 1 } }'], Branchout::Emitters::Support.outcomes(pins).values
  end

  # Both formats name a Hash outcome by the same leaves: the fewest that
  # tell every two different Hashes apart, nested ones too. A discount that
  # two results share needs the due as well, and a document whose
  # results differ only in its counts is named by the count that differs.
  def test_both_formats_name_hash_outcomes_by_the_same_leaves
    support = Branchout::Emitters::Support
    pin = ->(arg, value) { Branchout::Engine::Pin.new(input: Branchout::Input.new(args: [arg]), value: value, error: nil, covers: [], thawed: false) }
    snapshot = ->(due, discount, cents) { { lines: [], discount: discount, due_cents: due, discount_cents: cents } }
    pins = [[0, 0, 0], [0, 100, 1000], [900, 10, 100], [100, 10, 0], [150, 0, 0]].each_with_index.map { |due, index| pin.(index, snapshot.(*due)) }
    assert_equal %w[test_0_returns_due_cents_0_and_discount_0 test_1_returns_due_cents_0_and_discount_100 test_2_returns_due_cents_900_and_discount_10
                    test_3_returns_due_cents_100_and_discount_10 test_4_returns_due_cents_150_and_discount_0],
                 support.test_names(pins)
    assert_equal ["returns due_cents: 0, discount: 0", "returns due_cents: 0, discount: 100", "returns due_cents: 900, discount: 10",
                  "returns due_cents: 100, discount: 10", "returns due_cents: 150, discount: 0"],
                 support.outcomes(pins).values

    doc = ->(discarded) { { "tests" => [{ "id" => "t1" }], "counts" => { "generated" => 1, "discarded" => discarded, "reported" => 1 - discarded } } }
    pins = [pin.(1, doc.(0)), pin.(2, doc.(1))]
    assert_equal %w[test_1_returns_discarded_0 test_2_returns_discarded_1], support.test_names(pins)
    assert_equal ['returns "counts" => {"discarded" => 0}', 'returns "counts" => {"discarded" => 1}'], support.outcomes(pins).values

    # The line items tell more pairs apart, but the due says something about every cart.
    cart = ->(skus, due) { { lines: skus.map { |sku| { sku: sku } }, due_cents: due } }
    pins = [pin.(1, cart.([], 0)), pin.(2, cart.(%w[A], 100)), pin.(3, cart.(%w[B A], 100)), pin.(4, cart.(%w[A B], 200))]
    assert_equal ["returns due_cents: 0", "returns due_cents: 100, lines[0].sku: \"A\"",
                  "returns due_cents: 100, lines[0].sku: \"B\"", "returns due_cents: 200, lines[0].sku: \"A\""],
                 support.outcomes(pins).values

    # A document the method merges into repeats each file; the disposition is what it decided.
    pins = [%w[a_spec.rb reported], %w[b_spec.rb reported], %w[c_spec.rb flaky]].map do |file, disposition|
      doc = { "tests" => [{ "file" => file }] }
      Branchout::Engine::Pin.new(input: Branchout::Input.new(args: [doc]), value: { "tests" => [{ "file" => file, "disposition" => disposition }] },
                                 error: nil, covers: [], thawed: false)
    end
    assert_equal ['returns "tests" => [{"disposition" => "reported", "file" => "a_spec.rb"}]',
                  'returns "tests" => [{"disposition" => "reported", "file" => "b_spec.rb"}]',
                  'returns "tests" => [{"disposition" => "flaky", "file" => "c_spec.rb"}]'],
                 support.outcomes(pins).values
    # An element that no leaf is in reads as _, so the leaf keeps its place.
    pins = %w[ok failed].each_with_index.map { |state, index| pin.(index, { "tests" => [{ "id" => "t1" }, { "state" => state }] }) }
    assert_equal ['returns "tests" => [_, {"state" => "ok"}]', 'returns "tests" => [_, {"state" => "failed"}]'], support.outcomes(pins).values
    # Leaves under different keys keep the order of the Hash, a Symbol key between them too.
    base = { "a" => 0, due: 0, "b" => 0 }
    pins = [base, base.merge("a" => 1), base.merge(due: 1), base.merge("b" => 1)].each_with_index.map { |value, index| pin.(index, value) }
    assert_equal 'returns "a" => 0, due: 1, "b" => 0', support.outcomes(pins).values[2]

    # A leaf the method changed is not a repeat of its input, even at a path the input has.
    pins = [%w[open closed 1], %w[open merged 2], %w[open closed 3]].map do |given, state, id|
      Branchout::Engine::Pin.new(input: Branchout::Input.new(args: [{ "state" => given, "id" => id }]),
                                 value: { "state" => state, "id" => id }, error: nil, covers: [], thawed: false)
    end
    assert_equal ['returns "state" => "closed", "id" => "1"', 'returns "state" => "merged", "id" => "2"', 'returns "state" => "closed", "id" => "3"'],
                 support.outcomes(pins).values
  end

  # At most three leaves name a Hash outcome, a leaf that would make a
  # minitest outcome longer than 51 characters is not taken, and an empty
  # collection says empty.
  def test_hash_outcome_leaves_stop_at_three_and_at_the_length_limit
    support = Branchout::Emitters::Support
    pin = ->(arg, value) { Branchout::Engine::Pin.new(input: Branchout::Input.new(args: [arg]), value: value, error: nil, covers: [], thawed: false) }
    base = { a: 0, b: 0, c: 0, d: 0 }
    pins = [pin.(0, base)] + %i[a b c d].each_with_index.map { |key, index| pin.(index + 1, base.merge(key => 1)) }
    assert_equal [3], support.outcomes(pins).values.map { |text| text.count(":") }.uniq
    long = :a_very_long_key_name_that_goes_on_and_on
    pins = [[0, 0], [1, 0], [2, 0], [0, 1]].each_with_index.map { |(a, x), index| pin.(index, { a: a, long => x }) }
    assert_equal ["returns a: 0", "returns a: 1", "returns a: 2", "returns a: 0"], support.outcomes(pins).values
    assert_equal %w[test_1_returns_tags_empty test_2_returns_tags_empty], support.test_names([pin.(1, { tags: [] }), pin.(2, { tags: {} })])
  end

  # A scalar deep in a Hash argument reaches the name: 7 % 0, -7 % 3, and
  # 7 % 3 as quint IR differ only in two nested ints.
  def test_a_scalar_inside_a_nested_hash_names_its_sibling
    modulo = ->(a, b) { { "kind" => "app", "opcode" => "imod", "args" => [{ "kind" => "int", "value" => a }, { "kind" => "int", "value" => b }] } }
    pins = [[7, 0], [-7, 3], [7, 3]].map do |a, b|
      Branchout::Engine::Pin.new(input: Branchout::Input.new(args: [modulo.(a, b)], receiver: Branchout::Input.new(args: [[], []])),
                                 value: :ok, error: nil, covers: [], thawed: false)
    end
    assert_equal %w[test_value_7_and_value_0_returns_ok test_value_neg7_and_value_3_returns_ok test_value_7_and_value_3_returns_ok],
                 Branchout::Emitters::Support.test_names(pins)
  end

  # A Hash argument that holds Arrays of Hashes is named, in both formats,
  # by the one leaf that differs, and not by the empty Array beside it.
  def test_a_leaf_inside_an_array_of_a_hash_argument_names_its_sibling
    doc = ->(name) { { "methods" => [{ "id" => "m01", "bare_name" => name }], "tests" => [] } }
    pins = %w[a b].map do |name|
      Branchout::Engine::Pin.new(input: Branchout::Input.new(args: [doc.(name)]), value: 0, error: nil, covers: [], thawed: false)
    end
    assert_equal %w[test_bare_name_a_returns_0 test_bare_name_b_returns_0], Branchout::Emitters::Support.test_names(pins)
    target = Struct.new(:singleton, :const_name, :method_name, :entry, :display_path, :path, :parameters, :positional)
                   .new(true, "Plan", :count, "Plan.count", "lib/plan.rb", File.join(ROOT, "lib/plan.rb"), [], [Struct.new(:name).new(:doc)])
    result = Branchout::Engine::Result.new(pins: pins, requires: [], load_paths: [], private_calls: [])
    spec = Branchout::Emitters.render("rspec", result, target, File.join(ROOT, "spec/plan_spec.rb"))
    descriptions = spec.scan(/^ *it (.*) do$/).flatten
    assert_equal 2, descriptions.length
    descriptions.zip(%w[a b]) { |text, name| assert_match(/bare_name\b.*\b#{name}\b/, text) }
    refute_match(/none/, spec)
  end

  # An Array that is empty in one input and holds items in another is not
  # missing from either: the empty one says "empty", and the other is
  # named by its items, never "none".
  def test_an_empty_array_beside_a_full_one_is_not_none
    pins = [[], [{ "id" => "k01" }]].map do |constants|
      Branchout::Engine::Pin.new(input: Branchout::Input.new(args: [{ "constants" => constants, "tests" => [1] }]), value: 0, error: nil, covers: [], thawed: false)
    end
    assert_equal %w[test_constants_empty_tests_1_returns_0 test_constants_1_tests_1_returns_0], Branchout::Emitters::Support.test_names(pins)
  end

  # Ruby calls that share a long start, as factory calls do, are named by
  # the keyword arguments that differ between them, and an error's class
  # is never cut.
  # A Ruby argument that runs a block through tap or then is named by its
  # block when siblings differ there, not by a cut source and a digest.
  def test_a_ruby_argument_with_a_tap_block_is_named_by_its_block
    fact = %(Parts.build_fact(kind: "widget", code: "A", name: "Long widget name"))
    taps = ['.tap { Parts.rows.replace(["A"]) }', '.tap { Parts.rows.replace(["B"]) }', ".tap { |f| Parts.rows.replace([f.code]) }",
            ".then do |f|\n  Parts.rows.replace([])\n  f\nend"]
    pins = taps.zip([true, false, true, false]).map do |tap, found|
      Branchout::Engine::Pin.new(input: Branchout::Input.new(args: [Branchout::Code.parse("#{fact}#{tap}")]), value: { kind: "widget", found: found },
                                 error: nil, covers: [], thawed: false)
    end
    target = Struct.new(:singleton, :const_name, :method_name, :entry, :display_path, :path, :parameters, :positional)
                   .new(true, "Parts", :attributes_from, "Parts.attributes_from", "lib/parts.rb", File.join(ROOT, "lib/parts.rb"), [],
                        [Struct.new(:name).new(:fact)])
    result = Branchout::Engine::Result.new(pins: pins, requires: [], load_paths: [], private_calls: [])
    spec = Branchout::Emitters.render("rspec", result, target, File.join(ROOT, "spec/parts_spec.rb"))
    assert_equal ['returns found: true when fact.tap { Parts.rows.replace(["A"]) }', 'returns found: false when fact.tap { Parts.rows.replace(["B"]) }',
                  "returns found: true when fact.tap { |f| Parts.rows.replace([f.code]) }",
                  "returns found: false when fact.then do |f| Parts.rows.replace([]); f end"],
                 spec.scan(/^ *it ['"](.*)['"] do$/).flatten
  end

  # A Hash or an Array with a part that has no literal, as --pin-keys or a
  # varying id leaves one, is named in both formats by the literal leaves
  # that differ between siblings, else by its keys or its size.
  def test_a_value_with_a_part_that_has_no_literal_is_named_alike_in_both_formats
    target = Struct.new(:singleton, :const_name, :method_name, :entry, :display_path, :path, :parameters, :positional)
                   .new(true, "Bill", :total, "Bill.total", "lib/bill.rb", File.join(ROOT, "lib/bill.rb"), [], [Struct.new(:name).new(:n)])
    names = lambda do |values, pin_keys: []|
      pins = values.each_with_index.map do |value, index|
        Branchout::Engine::Pin.new(input: Branchout::Input.new(args: [index]), value: value, error: nil, covers: [], thawed: false)
      end
      result = Branchout::Engine::Result.new(pins: pins, requires: [], load_paths: [], private_calls: [])
      %w[minitest rspec].map do |format|
        Branchout::Emitters.render(format, result, target, File.join(ROOT, "x"), pin_keys: pin_keys)
                           .scan(/^ *(?:def (test_\w+)|it ['"](.*)['"] do)$/).map(&:compact).flatten
      end
    end
    assert_equal [%w[test_0_returns_due_cents_0 test_1_returns_due_cents_100], ["returns due_cents: 0 when n is 0", "returns due_cents: 100 when n is 1"]],
                 names.([{ due_cents: 0, at: Object.new, note: "x" }, { due_cents: 100, at: Object.new, note: "x" }], pin_keys: %w[due_cents at])
    assert_equal [%w[test_0_returns_hash_name_and_at], ["returns a Hash of name, at"]], names.([{ name: "n", at: Object.new }])
    assert_equal [%w[test_0_returns_array_of_2], ["returns an Array of 2"]], names.([[1, Object.new]])
    assert_equal [%w[test_0_returns_hash], ["returns a Hash"]], names.([{ Object.new => 1 }])
  end

  # Long tap blocks that differ only at their end are named by that end,
  # not cut at 80 characters with a digest.
  def test_long_tap_blocks_are_named_by_the_part_that_differs
    fact = %(Parts.build_fact(kind: "widget", code: "A"))
    block = ".tap { |f| Parts.rows.replace([f.code, f.kind, f.name, f.code * 2, 'one more long piece', %s]) }"
    pins = [1, 2, 3].zip([true, false, false]).map do |item, found|
      Branchout::Engine::Pin.new(input: Branchout::Input.new(args: [Branchout::Code.parse("#{fact}#{format(block, item)}")]),
                                 value: { kind: "widget", found: found }, error: nil, covers: [], thawed: false)
    end
    target = Struct.new(:singleton, :const_name, :method_name, :entry, :display_path, :path, :parameters, :positional)
                   .new(true, "Parts", :attributes_from, "Parts.attributes_from", "lib/parts.rb", File.join(ROOT, "lib/parts.rb"), [],
                        [Struct.new(:name).new(:fact)])
    result = Branchout::Engine::Result.new(pins: pins, requires: [], load_paths: [], private_calls: [])
    spec = Branchout::Emitters.render("rspec", result, target, File.join(ROOT, "spec/parts_spec.rb"))
    assert_equal ["returns found: true when fact.tap { ...long piece', 1]) }", "returns found: false when fact.tap { ...long piece', 2]) }",
                  "returns found: false when fact.tap { ...long piece', 3]) }"],
                 spec.scan(/^ *it ['"](.*)['"] do$/).flatten

    befores = (1..3).map { |weight| %(FactoryBot.create(:part).tap { |p| p.update!(size: 1, name: "a long shared name here", weight: #{weight}) }) }
    pins = befores.each_with_index.map do |before, index|
      Branchout::Engine::Pin.new(input: Branchout::Input.new(args: [1], before: Branchout::Code.parse(before)), value: index, error: nil, covers: [], thawed: false)
    end
    result = Branchout::Engine::Result.new(pins: pins, requires: [], load_paths: [], private_calls: [])
    spec = Branchout::Emitters.render("rspec", result, target, File.join(ROOT, "spec/parts_spec.rb"))
    assert_equal((1..3).map { |weight| "after FactoryBot.create(:part).tap { ...here\", weight: #{weight}) }" },
                 spec.scan(/^ *context ['"](.*)['"] do$/).flatten)
  end

  # A before that runs a block through tap is named by the block when its
  # siblings differ there, beside the keywords that differ. A label over
  # 80 characters keeps the fewest of them that tell it from each sibling.
  def test_a_before_with_a_tap_block_is_named_by_its_block
    befores = ['FactoryBot.create(:part, code: "A").tap { |p| p.update!(size: 1) }',
               'FactoryBot.create(:part, code: "A").tap { |p| p.update!(size: 2) }',
               'FactoryBot.create(:part, code: "B").tap { |p| p.update!(size: 3) }',
               "Shelf.reset!\nFactoryBot.create(:part).tap { |p| p.update!(size: 4) }",
               "Shelf.reset!\nFactoryBot.create(:part).tap { |p| p.update!(size: 5) }"]
    pins = befores.each_with_index.map do |before, index|
      Branchout::Engine::Pin.new(input: Branchout::Input.new(args: [1], before: Branchout::Code.parse(before)), value: index, error: nil, covers: [], thawed: false)
    end
    target = Struct.new(:singleton, :const_name, :method_name, :entry, :display_path, :path, :parameters, :positional)
                   .new(true, "Parts", :count, "Parts.count", "lib/parts.rb", File.join(ROOT, "lib/parts.rb"), [], [Struct.new(:name).new(:n)])
    result = Branchout::Engine::Result.new(pins: pins, requires: [], load_paths: [], private_calls: [])
    spec = Branchout::Emitters.render("rspec", result, target, File.join(ROOT, "spec/parts_spec.rb"))
    assert_equal ["after FactoryBot.create(:part).tap { |p| p.update!(size: 1) }", "after FactoryBot.create(:part).tap { |p| p.update!(size: 2) }",
                  'after FactoryBot.create(:part) with code: "B"',
                  "after FactoryBot.create(:part).tap { |p| p.update!(size: 4) }", "after FactoryBot.create(:part).tap { |p| p.update!(size: 5) }"],
                 spec.scan(/^ *context ['"](.*)['"] do$/).flatten
    pins = ['FactoryBot.create(:part, code: "A").tap { |p| p.x }', 'FactoryBot.create(:part, code: "B").tap { |p| p.y }'].map do |before|
      Branchout::Engine::Pin.new(input: Branchout::Input.new(args: [1], before: Branchout::Code.parse(before)), value: 1, error: nil, covers: [], thawed: false)
    end
    spec = Branchout::Emitters.render("rspec", Branchout::Engine::Result.new(pins: pins, requires: [], load_paths: [], private_calls: []),
                                      target, File.join(ROOT, "spec/parts_spec.rb"))
    assert_equal ['after FactoryBot.create(:part) with code: "A" and .tap { |p| p.x }','after FactoryBot.create(:part) with code: "B" and .tap { |p| p.y }'],
                 spec.scan(/^ *context ['"](.*)['"] do$/).flatten
  end

  def test_ruby_calls_are_named_by_the_keywords_that_differ
    call = ->(b, d) { Branchout::Code.parse(%(Widget.build(a: "some long shared value", c: "another shared value", b: #{b}, d: #{d}))) }
    error = Branchout::Runner::ExceptionInfo.new(class_name: "Widget::PartNotFoundForThisLine")
    pins = [[call.("nil", 1), { kind: :plain }, nil], [call.('"Y"', 1), { kind: :Y }, nil], [call.('"Y"', 2), { kind: :Y }, nil],
            [call.('"missing"', 1), nil, error]].map do |arg, value, raised|
      Branchout::Engine::Pin.new(input: Branchout::Input.new(args: [arg]), value: value, error: raised, covers: [], thawed: false)
    end
    target = Struct.new(:singleton, :const_name, :method_name, :entry, :display_path, :path, :parameters, :positional)
                   .new(true, "Widget", :attributes_from, "Widget.attributes_from", "lib/widget.rb", File.join(ROOT, "lib/widget.rb"), [],
                        [Struct.new(:name).new(:fact)])
    result = Branchout::Engine::Result.new(pins: pins, requires: [], load_paths: [], private_calls: [])
    spec = Branchout::Emitters.render("rspec", result, target, File.join(ROOT, "spec/widget_spec.rb"))
    assert_equal ['returns kind: :plain when b is nil and d is 1', "returns kind: :Y when d is 1", "returns kind: :Y when d is 2",
                  'raises Widget::PartNotFoundForThisLine when b is "missing" and d is 1'].sort,
                 spec.scan(/^ *it ['"](.*)['"] do$/).flatten.sort
    long = Branchout::Runner::ExceptionInfo.new(class_name: "Widget::Parts::PartNotFoundForThisLineOfTheOrderError")
    texts = %w[alpha beta].map do |word|
      pin = Branchout::Engine::Pin.new(input: Branchout::Input.new(args: ["#{word} #{"x" * 60}"]), value: nil, error: long, covers: [], thawed: false)
      Branchout::Emitters.render("rspec", Branchout::Engine::Result.new(pins: [pin, pins[0]], requires: [], load_paths: [], private_calls: []),
                                 target, File.join(ROOT, "spec/widget_spec.rb")).scan(/^ *it ['"](.*)['"] do$/).flatten.first
    end
    texts.each { |text| assert text.start_with?("raises PartNotFoundForThisLineOfTheOrderError when fact is \""), text }
    assert_operator texts.map(&:length).max, :<=, 80
    assert_equal %w[test_widget_build_a_some_long_shared_value_c_returns_kind_plain test_d_1_returns_kind_y test_d_2_returns_kind_y
                    test_widget_build_a_some_long_shared_value_c_raises_widget_part_not_found],
                 Branchout::Emitters::Support.test_names(pins)
  end

  # A description that a long error class would push past 80 characters
  # names the class by its last segment, so the facts that tell it from
  # its siblings stay whole.
  def test_a_long_error_class_gives_way_to_the_facts_that_differ
    error = Branchout::Runner::ExceptionInfo.new(class_name: "Stock::Errors::PartNotFoundError")
    pins = %w[a_rather_long_kind_name_one a_rather_long_kind_name_two].map do |kind|
      Branchout::Engine::Pin.new(input: Branchout::Input.new(args: ["A"], kwargs: { kind_name: kind }), value: nil, error: error, covers: [], thawed: false)
    end
    target = Struct.new(:singleton, :const_name, :method_name, :entry, :display_path, :path, :parameters, :positional)
                   .new(true, "Stock", :lookup, "Stock.lookup", "lib/stock.rb", File.join(ROOT, "lib/stock.rb"), [], [Struct.new(:name).new(:code)])
    result = Branchout::Engine::Result.new(pins: pins, requires: [], load_paths: [], private_calls: [])
    spec = Branchout::Emitters.render("rspec", result, target, File.join(ROOT, "spec/stock_spec.rb"))
    assert_equal ['raises PartNotFoundError when kind_name is "a_rather_long_kind_name_one"',
                  'raises PartNotFoundError when kind_name is "a_rather_long_kind_name_two"'],
                 spec.scan(/^ *it ['"](.*)['"] do$/).flatten
    assert_includes spec, "to raise_error(Stock::Errors::PartNotFoundError)"
  end

  # Contexts made by befores that call one method are named by the
  # keywords that differ between them, as arguments are.
  def test_contexts_from_befores_are_named_by_the_keywords_that_differ
    add = ->(size) { Branchout::Code.parse(%(FactoryBot.create(:part, code: "A", size: #{size}, label: "some long label text that fills it"))) }
    pins = [add.(1), add.(2), Branchout::Code.parse("make(:other)"), nil].map do |before|
      Branchout::Engine::Pin.new(input: Branchout::Input.new(args: ["A"], before: before), value: before ? :found : :missing, error: nil, covers: [], thawed: false)
    end
    target = Struct.new(:singleton, :const_name, :method_name, :entry, :display_path, :path, :parameters, :positional)
                   .new(true, "Stock", :lookup, "Stock.lookup", "lib/stock.rb", File.join(ROOT, "lib/stock.rb"), [], [Struct.new(:name).new(:code)])
    result = Branchout::Emitters.render("rspec", Branchout::Engine::Result.new(pins: pins, requires: [], load_paths: [], private_calls: []),
                                        target, File.join(ROOT, "spec/stock_spec.rb"))
    assert_equal ['context "after FactoryBot.create(:part) with size: 1"', 'context "after FactoryBot.create(:part) with size: 2"',
                  'context "after make(:other)"'],
                 result.scan(/^ *(context .*) do$/).flatten
    assert_includes result, %(        FactoryBot.create(:part, code: "A", size: 1, label: "some long label text that fills it")\n)

    # Befores with no keyword to tell them apart are cut alike and end in
    # a digest.
    pins = %w[1 2].map do |tail|
      before = Branchout::Code.parse(%(make(:part, "#{"x" * 80}#{tail}")))
      Branchout::Engine::Pin.new(input: Branchout::Input.new(args: ["A"], before: before), value: :found, error: nil, covers: [], thawed: false)
    end
    result = Branchout::Emitters.render("rspec", Branchout::Engine::Result.new(pins: pins, requires: [], load_paths: [], private_calls: []),
                                        target, File.join(ROOT, "spec/stock_spec.rb"))
    contexts = result.scan(/^ *context (.*) do$/).flatten
    assert_equal 2, contexts.uniq.length
    contexts.each { |text| assert_match(/\A'after make\(:part, "x+\.\.\. \(input \h{6}\)'\z/, text) }
  end

  # A before of several lines keeps each line indented in both formats, and
  # siblings are named by the line that differs, by its keywords.
  def test_a_before_of_several_lines_is_indented_and_named_by_the_line_that_differs
    before = lambda do |enabled|
      Branchout::Code.parse(%(owner = FactoryBot.create(:owner, id: "00000000-0000-0000-0000-000000000001")\n) +
                            %(group = FactoryBot.create(:group, owner_id: owner.id)\n) +
                            %(FactoryBot.create(:membership, group_id: group.id, enabled: #{enabled})))
    end
    pins = %w[true false nil].map do |enabled|
      Branchout::Engine::Pin.new(input: Branchout::Input.new(args: [], before: before.(enabled)), value: enabled == "true" ? :member : :none, error: nil, covers: [], thawed: false)
    end
    target = Struct.new(:singleton, :const_name, :method_name, :entry, :display_path, :path, :parameters, :positional)
                   .new(true, "Group", :status, "Group.status", "lib/group.rb", File.join(ROOT, "lib/group.rb"), [], [])
    result = Branchout::Engine::Result.new(pins: pins, requires: [], load_paths: [], private_calls: [])
    spec = Branchout::Emitters.render("rspec", result, target, File.join(ROOT, "spec/group_spec.rb"))
    assert_equal ['context "after FactoryBot.create(:membership) with enabled: true"',
                  'context "after FactoryBot.create(:membership) with enabled: false"',
                  'context "after FactoryBot.create(:membership) with enabled: nil"'],
                 spec.scan(/^ *(context .*) do$/).flatten
    assert_includes spec, %(      before do\n        owner = FactoryBot.create(:owner, id: "00000000-0000-0000-0000-000000000001")\n) +
                          %(        group = FactoryBot.create(:group, owner_id: owner.id)\n) +
                          %(        FactoryBot.create(:membership, group_id: group.id, enabled: true)\n      end\n)
    test = Branchout::Emitters.render("minitest", result, target, File.join(ROOT, "test/group_test.rb"))
    assert_includes test, %(    owner = FactoryBot.create(:owner, id: "00000000-0000-0000-0000-000000000001")\n) +
                          %(    group = FactoryBot.create(:group, owner_id: owner.id)\n) +
                          %(    FactoryBot.create(:membership, group_id: group.id, enabled: true)\n    assert_equal :member, Group.status\n)
  end

  # Both formats check the same parts of a value with no literal: each
  # part that has a literal by its value and each part PINNED BY CLASS
  # names by its class. So for each change of the method, the same tests
  # fail in both formats, and the report lists every part that no test
  # checks by value.
  def test_both_formats_check_the_parts_pinned_by_class_and_no_fewer
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "shapes.rb"), <<~RUBY)
        module Shapes
          Point = Struct.new(:x, :at)
          def self.value(kind)
            change = ENV.fetch("SHAPES_CHANGE", "none")
            n = change == "literal" ? 2 : 1
            at = Time.at(change == "class" ? 5 : 0)
            extra = change == "extra" ? { more: 1 } : {}
            case kind
            when "hash" then { n: n, at: at, list: [n, at], **extra }
            when "key" then { at => n }
            when "array" then change == "extra" ? [n, at, 1] : [n, at]
            when "point" then Point.new(n, at)
            when "nested" then [{ "a" => at, "b" => n }, Point.new(n, { at: at, n: n, **extra })]
            else at
            end
          end
        end
      RUBY
      inputs = File.join(dir, "inputs.json")
      File.write(inputs, JSON.generate({ "inputs" => %w[hash key array point nested time].map { |kind| [kind] } }))
      reports = %w[shapes_spec.rb shapes_test.rb].map do |name|
        out, err, status = run_cli("explore", File.join(dir, "shapes.rb"), "Shapes.value", "--strategy", "inputs", "--random", "0",
                                   "--inputs", inputs, "--emit-tests", File.join(dir, name))
        assert status.success?, err
        out[/^PINNED BY CLASS.*?\n\n/m]
      end
      assert_equal reports.first, reports.last
      assert_equal "PINNED BY CLASS (the emitted tests check only the class of these returned values, which have no Ruby literal; " \
                   "assert what matters in each by hand)\nvalue[1] is a Time: [\"array\"]\nvalue[:at] is a Time: [\"hash\"]\n" \
                   "value[:list][1] is a Time: [\"hash\"]\nvalue is a Hash: [\"key\"]\nvalue[0][\"a\"] is a Time: [\"nested\"]\n" \
                   "value[1].at[:at] is a Time: [\"nested\"]\nvalue.at is a Time: [\"point\"]\nvalue is a Time: [\"time\"]\n\n", reports.first
      failures = { "none" => 0, "class" => 0, "literal" => 4, "extra" => 3 }
      failures.each do |change, count|
        env = { "SHAPES_CHANGE" => change }
        out, err, = Open3.capture3(env, RbConfig.ruby, "-rrspec/autorun", "-e", "", File.join(dir, "shapes_spec.rb"))
        assert_includes out, "6 examples, #{count} failure#{"s" unless count == 1}", "rspec with #{change}: #{out}#{err}"
        out, err, = Open3.capture3(env, RbConfig.ruby, File.join(dir, "shapes_test.rb"))
        assert_match(/6 runs, \d+ assertions, #{count} failures, 0 errors/, out, "minitest with #{change}: #{out}#{err}")
      end
    end
  end

  # A heredoc's body and terminator keep their columns, so a plain heredoc
  # still parses and a <<- heredoc's text gains no indentation, and a
  # statement over several lines names its context on one line.
  def test_a_before_with_heredocs_runs_as_written_in_both_formats
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "notes.rb"), <<~RUBY)
        module Notes
          @store = []
          def self.store = @store
          def self.count(tag) = store == ["alpha tag\\n  beta\\n", "  gamma tag\\n", "delta tag\\n"] ? tag : store.length
        end
      RUBY
      before = "Notes.store.clear\nNotes.store << <<~TEXT\n  alpha tag\n    beta\nTEXT\nNotes.store << <<-TEXT\n  gamma tag\n  TEXT\n" \
               "Notes.store << <<TEXT\ndelta tag\nTEXT"
      inputs = File.join(dir, "inputs.json")
      File.write(inputs, JSON.generate({ "inputs" => [{ "before" => { "ruby" => before }, "args" => ["tag"] },
                                                      { "before" => { "ruby" => "Notes.store.replace(\n  [1]\n)" }, "args" => ["tag"] }] }))
      %w[notes_spec.rb notes_test.rb].each do |name|
        _out, err, status = run_cli("explore", File.join(dir, "notes.rb"), "Notes.count", "--strategy", "inputs", "--random", "0",
                                    "--inputs", inputs, "--emit-tests", File.join(dir, name))
        assert status.success?, err
      end
      spec = File.read(File.join(dir, "notes_spec.rb"))
      assert_includes spec, "        Notes.store << <<TEXT\ndelta tag\nTEXT\n      end\n"
      assert_includes spec, %(context "after Notes.store.replace( [1] )" do\n)
      out, err, status = Open3.capture3(RbConfig.ruby, "-rrspec/autorun", "-e", "", File.join(dir, "notes_spec.rb"))
      assert status.success?, out + err
      assert_includes out, "2 examples, 0 failures"
      out, err, status = Open3.capture3(RbConfig.ruby, File.join(dir, "notes_test.rb"))
      assert status.success?, out + err
      assert_includes out, "2 runs, 2 assertions, 0 failures"
    end
  end

  # An input's before Ruby is a before of its own context in RSpec.
  def test_an_inputs_before_is_a_before_of_its_context
    stocked = Branchout::Input.new(args: ["bolt"], before: Branchout::Code.parse('create(:part, sku: "bolt")'))
    pins = [[stocked, :stocked], [Branchout::Input.new(args: ["bolt"]), :missing]].map do |input, value|
      Branchout::Engine::Pin.new(input: input, value: value, error: nil, covers: [], thawed: false)
    end
    target = Struct.new(:singleton, :const_name, :method_name, :entry, :display_path, :path, :parameters, :positional)
                   .new(true, "Ticket", :stocked, "Ticket.stocked", "lib/ticket.rb", File.join(ROOT, "lib/ticket.rb"), [], [Struct.new(:name).new(:sku)])
    result = Branchout::Engine::Result.new(pins: pins, requires: [], load_paths: [], private_calls: [])
    spec = Branchout::Emitters.render("rspec", result, target, File.join(ROOT, "spec/ticket_spec.rb"))
    assert_includes spec, <<-RUBY
    context 'after create(:part, sku: "bolt")' do
      before do
        create(:part, sku: "bolt")
      end

      it "returns :stocked" do
        expect(described_class.stocked("bolt")).to eq(:stocked)
      end
    end
    RUBY
    assert_includes spec, %(    it "returns :missing" do\n)
    assert_equal %w[test_bolt_after_create_part_sku_bolt_returns_stocked test_bolt_returns_missing], Branchout::Emitters::Support.test_names(pins)
  end

  # true, false, and nil are pinned as rubocop-rspec's BeEq and BeNil want.
  def test_rspec_pins_true_false_and_nil_with_be
    pins = [[1, true], [2, false], [3, nil]].map do |arg, value|
      Branchout::Engine::Pin.new(input: Branchout::Input.new(args: [arg]), value: value, error: nil, covers: [], thawed: false)
    end
    target = Struct.new(:singleton, :const_name, :method_name, :entry, :display_path, :path, :parameters, :positional)
                   .new(true, "Flag", :of, "Flag.of", "lib/flag.rb", File.join(ROOT, "lib/flag.rb"), [], [Struct.new(:name).new(:n)])
    spec = Branchout::Emitters.render("rspec", Branchout::Engine::Result.new(pins: pins, requires: [], load_paths: [], private_calls: []),
                                      target, File.join(ROOT, "spec/flag_spec.rb"))
    assert_includes spec, "expect(described_class.of(1)).to be(true)\n"
    assert_includes spec, "expect(described_class.of(2)).to be(false)\n"
    assert_includes spec, "expect(described_class.of(3)).to be_nil\n"
  end

  # Examples whose texts are still the same end in a digest, and one that
  # raises keeps its error's class, by its last segment, whole before it.
  def test_a_digest_never_cuts_the_class_of_an_error
    error = Branchout::Runner::ExceptionInfo.new(class_name: "Widget::Parts::PartNotFoundForThisLineOfTheOrderErrorXXXXXXXXXXXXXXXXXXXXXXX")
    pins = %w[a b].map do |tail|
      Branchout::Engine::Pin.new(input: Branchout::Input.new(args: ["#{"x" * 40}#{tail}"]), value: nil, error: error, covers: [], thawed: false)
    end
    target = Struct.new(:singleton, :const_name, :method_name, :entry, :display_path, :path, :parameters, :positional)
                   .new(true, "Widget", :find, "Widget.find", "lib/widget.rb", File.join(ROOT, "lib/widget.rb"), [], [Struct.new(:name).new(:key)])
    texts = Branchout::Emitters.render("rspec", Branchout::Engine::Result.new(pins: pins, requires: [], load_paths: [], private_calls: []),
                                       target, File.join(ROOT, "spec/widget_spec.rb")).scan(/^ *it ['"](.*)['"] do$/).flatten
    texts.each do |text|
      assert_match(/\Araises PartNotFoundForThisLineOfTheOrderErrorX{23} ?\.\.\. \(input \h{6}\)\z/, text)
    end
  end

  # The parts of a Ruby call that name it: the call before its Symbol
  # keywords, and each keyword. A call with a block, with no keyword, or
  # with a key that is not a Symbol stays one leaf.
  def test_the_parts_of_a_ruby_call
    support = Branchout::Emitters::Support
    parts = ->(source) { support.call_parts(Branchout::Code.parse(source)).map { |step, value| [step.class.name.split("::").last, value] } }
    assert_equal [["CallHead", Branchout::Code.new("FactoryBot.build(:fact)")], ["SymbolKey", "Y"], ["SymbolKey", Branchout::Code.new("create(:part)")]],
                 parts.("FactoryBot.build(:fact, b: \"Y\", part: create(:part))")
    assert_equal [["CallHead", Branchout::Code.new("build :fact")], ["SymbolKey", 1]], parts.("build :fact, b: 1")
    assert_equal [["CallHead", Branchout::Code.new("Widget.build")], ["SymbolKey", nil]], parts.("Widget.build(b: nil)")
    ["build(:fact) { |f| f }", "build(:fact, b: 1) { |f| f }", "build(:fact)", "build", "build(:fact, \"b\" => 1)", "a; build(b: 1)", "x"].each do |source|
      assert_equal [], parts.(source), source
    end
    pin = ->(source) { Branchout::Engine::Pin.new(input: Branchout::Input.new(args: [Branchout::Code.parse(source)]), value: 0, error: nil, covers: [], thawed: false) }
    assert_equal %w[test_build_part_b_1_returns_0 test_build_line_b_1_returns_0],
                 support.test_names([pin.("build(:part, b: 1)"), pin.("build(:line, b: 1)")])
  end

  # An input's before names it apart from one without, and the keys a
  # varying Hash pins are the stable ones that --pin-keys names.
  def test_before_and_varying_keys_name_and_pin_an_input
    support = Branchout::Emitters::Support
    code = Branchout::Code.parse("make(:row)")
    pins = [Branchout::Input.new(args: [1], before: code), Branchout::Input.new(args: [1], before: Branchout::Code.parse("make(:other)"))].map do |input|
      Branchout::Engine::Pin.new(input: input, value: 0, error: nil, covers: [], thawed: false)
    end
    assert_equal %w[test_1_after_make_row_returns_0 test_1_after_make_other_returns_0], support.test_names(pins)
    varying = Branchout::Engine::Pin.new(input: Branchout::Input.new(args: [1]), value: { id: "u1", a: 1, b: 2 }, error: nil, covers: [],
                                         thawed: false, varying: %w[id])
    assert_equal %w[a b], support.keys_for(varying, [])
    assert_equal %w[b], support.keys_for(varying, %w[b id])
    assert_equal %w[a b], support.keys_for(varying, %w[id])
    assert_equal %w[x], support.keys_for(Branchout::Engine::Pin.new(input: Branchout::Input.new(args: [1]), value: {}, varying: nil), %w[x])
  end

  # An Array argument is named by its parameter, as a whole when it holds
  # only scalars, and an empty one keeps a word in a minitest name.
  def test_an_array_argument_is_named_by_its_parameter
    pins = [[[]], [[1, 2]], [[3]], [[{ "sku" => "A" }]]].map do |args|
      Branchout::Engine::Pin.new(input: Branchout::Input.new(args: args), value: 0, error: nil, covers: [], thawed: false)
    end
    target = Struct.new(:singleton, :const_name, :method_name, :entry, :display_path, :path, :parameters, :positional)
                   .new(true, "Status", :of, "Status.of", "lib/status.rb", File.join(ROOT, "lib/status.rb"), [], [Struct.new(:name).new(:items)])
    result = Branchout::Engine::Result.new(pins: pins, requires: [], load_paths: [], private_calls: [])
    spec = Branchout::Emitters.render("rspec", result, target, File.join(ROOT, "spec/status_spec.rb"))
    assert_equal ["returns 0 when items is []", "returns 0 when items is [1, 2]", "returns 0 when items is [3]",
                  'returns 0 when items[0]["sku"] is "A"'].sort,
                 spec.scan(/^ *it ['"](.*)['"] do$/).flatten.sort
    keyword = [[1, 2], [3]].map do |tags|
      Branchout::Engine::Pin.new(input: Branchout::Input.new(args: [], kwargs: { "tags" => tags }), value: 0, error: nil, covers: [], thawed: false)
    end
    result = Branchout::Engine::Result.new(pins: keyword, requires: [], load_paths: [], private_calls: [])
    assert_equal ["returns 0 when tags is [1, 2]", "returns 0 when tags is [3]"],
                 Branchout::Emitters.render("rspec", result, target, File.join(ROOT, "spec/status_spec.rb")).scan(/^ *it ['"](.*)['"] do$/).flatten
    names =Branchout::Emitters::Support.test_names(pins.first(3))
    assert_equal %w[test_empty_array_returns_0 test_1_2_returns_0 test_3_returns_0], names
    assert_equal "test_empty_hash_returns_0",
                 Branchout::Emitters::Support.test_names([Branchout::Engine::Pin.new(input: Branchout::Input.new(args: [{}]), value: 0, error: nil, covers: [], thawed: false)]).first
  end

  # A String-keyed Hash, as Rails params are, reads with its keys quoted,
  # and a literal of Symbol keys reads in the same style with its keys bare,
  # so a name says the one fact that tells a params lookup from a Symbol one.
  def test_string_keys_and_symbol_keys_read_apart_in_one_style
    pin = ->(args, value) { Branchout::Engine::Pin.new(input: Branchout::Input.new(args: args), value: value, error: nil, covers: [], thawed: false) }
    symbols = [{ "ruby" => "[{sku: \"B\"}]" }, { "ruby" => "{x: 1}" }]
    strings = [[{ "sku" => "B" }], { "x" => 1 }]
    target = Struct.new(:singleton, :const_name, :method_name, :entry, :display_path, :path, :parameters, :positional)
                   .new(true, "Cart", :first_sku, "Cart.first_sku", "lib/cart.rb", File.join(ROOT, "lib/cart.rb"), [],
                        [Struct.new(:name).new(:items), Struct.new(:name).new(:opts)])
    pins = [pin.(symbols, "B"), pin.(strings, nil)]
    result = Branchout::Engine::Result.new(pins: pins, requires: [], load_paths: [], private_calls: [])
    spec = Branchout::Emitters.render("rspec", result, target, File.join(ROOT, "spec/cart_spec.rb"))
    assert_equal ['returns "B" when items[0].sku is "B" and opts.x is 1', 'returns nil when items[0]["sku"] is "B" and opts["x"] is 1'],
                 spec.scan(/^ *it (?:'(.*)'|"(.*)") do$/).flatten.compact
    assert_equal %w[test_array_of_1_1_returns_b test_array_of_1_1_returns_nil], Branchout::Emitters::Support.test_names(pins)

    same = [pin.(symbols, "B"), pin.(strings, "B")]
    names = Branchout::Emitters::Support.test_names(same)
    assert_equal names.uniq, names
    assert(names.all? { |name| name.match?(/\Atest_[a-z0-9_]+\z/) && !name.include?("__") }, names.inspect)
    refute(names.any? { |name| name.include?("none") }, names.inspect)

    returned = [pin.([1], { "state" => "open", "lines" => [{ "sku" => "A" }] }), pin.([2], { "state" => "shut", "lines" => [{ "sku" => "A" }] })]
    assert_equal ['returns "state" => "open"', 'returns "state" => "shut"'],
                 Branchout::Emitters::Support.outcomes(returned).values
  end

  # Only Ruby that is one plain literal names as its value; a call, a
  # splat, or two statements is named by its source.
  def test_only_a_plain_literal_names_as_its_value
    support = Branchout::Emitters::Support
    assert_equal [{ sku: "B", "n" => -1, f: 1.5 }, nil, true, false, :s], support.written_value(Branchout::Code.parse('[{sku: "B", "n" => -1, f: 1.5}, nil, true, false, :s]'))
    ["Loan.new(3)", "{**opts}", "[1]; [2]", "[1, x]"].each do |source|
      code = Branchout::Code.parse(source)
      assert_same code, support.written_value(code), source
    end
  end

  # --pin-keys keeps the named entries of a Hash, by name, and leaves any
  # other value whole; the outcome then says only those entries.
  def test_pinned_values_and_their_outcomes
    support = Branchout::Emitters::Support
    value = { total: 6, tax: 1, "id" => "r" }
    assert_equal({ total: 6, "id" => "r" }, support.pinned_value(value, %w[total id missing]))
    assert_same value, support.pinned_value(value, [])
    assert_same value, support.pinned_value(value, %w[missing])
    assert_equal 5, support.pinned_value(5, %w[total])
    assert_equal [1], support.pinned_value([1], %w[total])
    pins = [[1, value], [2, { total: 2, tax: 0, "id" => "r" }]].map do |arg, result|
      Branchout::Engine::Pin.new(input: Branchout::Input.new(args: [arg]), value: result, error: nil, covers: [], thawed: false)
    end
    assert_equal ["returns total: 6", "returns total: 2"], support.outcomes(pins).values
    assert_equal ["returns tax: 1", "returns tax: 0"], support.outcomes(pins, %w[tax]).values
    assert_equal %w[test_1_returns_tax_1 test_2_returns_tax_0], support.test_names(pins, %w[tax])
    own = Branchout::Engine::Pin.new(input: Branchout::Input.new(args: [1], pin_keys: %w[id]), value: value, error: nil, covers: [], thawed: false)
    assert_equal ["returns { \"id\" => \"r\" }"], support.outcomes([own], %w[tax]).values
    assert_equal %w[id], support.keys_for(own, %w[tax])
    assert_equal %w[tax], support.keys_for(pins.first, %w[tax])
  end

  # Strings that share their start are named by the words from where they
  # part.
  def test_sibling_strings_are_named_from_where_they_differ
    support = Branchout::Emitters::Support
    diff = ->(old, new) { "--- expected\n+++ actual\n@@ -1 +1 @@\n \"classification\" => \"candidate\",\n-\"status\" => \"#{old}\"\n+\"status\" => \"#{new}\"\n" }
    pins = [%w[fail pass], %w[pass fail], %w[error timeout]].map do |old, new|
      Branchout::Engine::Pin.new(input: Branchout::Input.new(args: [diff.(old, new), 1]), value: :ok, error: nil, covers: [], thawed: false)
    end
    assert_equal %w[test_fail_status_pass_returns_ok test_pass_status_fail_returns_ok test_error_status_timeout_returns_ok],
                 support.test_names(pins)
  end

  # A leaf that is a String in one sibling and not in another keeps all of
  # its words.
  def test_a_string_beside_a_number_keeps_its_start
    pins = [1, "1 a"].map do |value|
      Branchout::Engine::Pin.new(input: Branchout::Input.new(args: [{ "x" => { "v" => value } }]), value: :ok, error: nil, covers: [], thawed: false)
    end
    assert_equal %w[test_v_1_returns_ok test_v_1_a_returns_ok], Branchout::Emitters::Support.test_names(pins)
  end

  def test_requires_by_name_come_from_each_require_directory
    support = Branchout::Emitters::Support
    lines = support.require_lines(["/w/repo/lib/shop.rb"], "/w/repo/lib/shop/cart.rb", "/tmp/out/cart_test.rb", by_name: true)
    assert_equal ["# Load path: -I /w/repo/lib", 'require "shop"', 'require "shop/cart"'], lines
    lines = support.require_lines(["/w/repo/lib/shop.rb"], "/w/other/cart.rb", "/w/repo/test/cart_test.rb", by_name: true)
    assert_equal ["# Load path: -I /w/repo/lib", 'require "shop"', "# Required by path: no -I or --require directory holds ../../other/cart.rb.",
                  'require_relative "../../other/cart.rb"'], lines
    lines = support.require_lines(["/w/repo/lib/shop.rb"], "/w/repo/lib/shop/cart.rb", "/w/repo/test/cart_test.rb")
    assert_equal ['require_relative "../lib/shop.rb"', 'require_relative "../lib/shop/cart.rb"'], lines
    lines = support.require_lines([], "/w/repo/lib/shop/cart.rb", "/w/repo/test/cart_test.rb", by_name: true)
    assert_equal ["# Load path: -I /w/repo/lib", 'require "shop/cart"'], lines
    lines = support.require_lines([], "/w/repo/tools/cart.rb", "/w/repo/test/cart_test.rb", by_name: true)
    assert_equal ["# Load path: -I /w/repo/tools", 'require "cart"'], lines
  end

  # A test that requires a helper by name needs the helper's folder on the
  # load path, so the test names each folder it needs as -I, from the
  # working directory when the folder is under it.
  def test_requires_by_name_say_the_load_path_they_need
    support = Branchout::Emitters::Support
    lines = support.require_lines([File.join(ROOT, "spec/support/factories.rb"), File.join(ROOT, "lib/branchout.rb")],
                                  File.join(ROOT, "lib/branchout/canon.rb"), File.join(ROOT, "spec/canon_spec.rb"), by_name: true, from: ROOT)
    assert_equal ["# Load path: -I spec/support -I lib", 'require "factories"', 'require "branchout"', 'require "branchout/canon"'], lines
  end

  # A Rails model sits outside the library's lib, so only a -I directory
  # can name it; with none, the test says why it requires the file by path.
  def test_a_target_outside_the_require_directories_is_named_from_a_load_path
    support = Branchout::Emitters::Support
    lines = support.require_lines(["/w/repo/lib/shop.rb"], "/w/repo/app/models/cart.rb", "/w/repo/test/cart_test.rb",
                                  by_name: true, load_paths: ["/w/repo/app/models"])
    assert_equal ["# Load path: -I /w/repo/lib -I /w/repo/app/models", 'require "shop"', 'require "cart"'], lines
    lines = support.require_lines(["/w/repo/lib/shop.rb"], "/w/repo/app/models/cart.rb", "/w/repo/test/cart_test.rb", by_name: true)
    assert_equal ["# Load path: -I /w/repo/lib", 'require "shop"', "# Required by path: no -I or --require directory holds ../app/models/cart.rb.",
                  'require_relative "../app/models/cart.rb"'], lines
  end

  # A directory outside the working directory is named from its project's
  # root, and the root itself is ".".
  def test_a_load_path_outside_the_working_directory_is_named_from_its_project
    support = Branchout::Emitters::Support
    Dir.mktmpdir do |dir|
      repo = File.join(dir, "repo")
      FileUtils.mkdir_p(File.join(repo, "lib"))
      File.write(File.join(repo, "Gemfile"), "")
      assert_equal ["lib (in repo)", ". (in repo)", "/"], [File.join(repo, "lib"), repo, "/"].map { |path| support.shown_directory(path, from: ROOT) }
    end
  end

  # A private constant cannot be named bare where a test loads, so both
  # formats reach it as explore resolved it.
  def test_a_private_constant_is_reached_through_const_get
    target = Struct.new(:singleton, :const_name, :method_name, :entry, :display_path, :path, :parameters, :positional)
                   .new(true, "Box::Lid", :put, "Box::Lid.put", "lib/x.rb", File.join(ROOT, "lib/x.rb"), [], [Struct.new(:name).new(:x)])
    pins = [Branchout::Engine::Pin.new(input: Branchout::Input.new(args: [1]), value: 1, error: nil, covers: [], thawed: false)]
    result = Branchout::Engine::Result.new(pins: pins, requires: [], load_paths: [], private_calls: [], const_expression: "Box.const_get(:Lid)")
    spec = Branchout::Emitters.render("rspec", result, target, File.join(ROOT, "spec/x_spec.rb"))
    assert_includes spec, %(RSpec.describe "Box::Lid" do\n)
    assert_includes spec, "expect(Box.const_get(:Lid).put(1)).to eq(1)"
    assert_includes Branchout::Emitters.render("minitest", result, target, File.join(ROOT, "test/x_test.rb")),
                    "assert_equal 1, Box.const_get(:Lid).put(1)"
  end

  # rspec puts the project's spec and lib on the load path itself, as a
  # Rails app's spec files rely on to require "rails_helper".
  def test_an_rspec_file_names_only_the_load_path_rspec_does_not_set
    target = Struct.new(:singleton, :const_name, :method_name, :entry, :display_path, :path, :parameters, :positional)
                   .new(true, "Box", :put, "Box.put", "app/models/box.rb", File.join(ROOT, "app/models/box.rb"), [], [Struct.new(:name).new(:x)])
    pins = [Branchout::Engine::Pin.new(input: Branchout::Input.new(args: [1]), value: 1, error: nil, covers: [], thawed: false)]
    result = Branchout::Engine::Result.new(pins: pins, requires: [File.join(ROOT, "spec/rails_helper.rb")], load_paths: [],
                                           private_calls: [], target_required: true)
    render = ->(format, file) { Branchout::Emitters.render(format, result, target, File.join(ROOT, file), require_by_name: true, from: ROOT) }
    assert_includes render.("rspec", "spec/box_spec.rb"), %(# Generated by branchout #{Branchout::VERSION}. Characterization specs for discovered inputs.\n# target: app/models/box.rb\n# entry: Box.put\n\nrequire "rails_helper"\n\nRSpec.describe Box do\n)
    assert_includes render.("minitest", "test/box_test.rb"), %(# Load path: -I spec\nrequire "rails_helper"\n)
    result.requires = [File.join(ROOT, "spec/support/helper.rb")]
    assert_includes render.("rspec", "spec/box_spec.rb"), %(# Load path: -I spec/support\nrequire "helper"\n)
  end

  # An emitted spec runs as the same kind of example group as the test
  # that explored it, so a Rails model spec keeps type: :model.
  def test_an_rspec_file_keeps_the_type_of_the_exploring_group
    target = Struct.new(:singleton, :const_name, :method_name, :entry, :display_path, :path, :parameters, :positional)
                   .new(true, "Box", :put, "Box.put", "lib/x.rb", File.join(ROOT, "lib/x.rb"), [], [Struct.new(:name).new(:x)])
    pins = [Branchout::Engine::Pin.new(input: Branchout::Input.new(args: [1]), value: 1, error: nil, covers: [], thawed: false)]
    result = Branchout::Engine::Result.new(pins: pins, requires: [], load_paths: [], private_calls: [], spec_type: :model)
    assert_includes Branchout::Emitters.render("rspec", result, target, File.join(ROOT, "spec/x_spec.rb")),
                    "\nRSpec.describe Box, type: :model do\n"
  end

  # A stable message is pinned as it was raised, newlines too; the report
  # keeps the folded text.
  def test_a_stable_message_is_pinned_as_raised
    target = Struct.new(:singleton, :const_name, :method_name, :entry, :display_path, :path, :parameters, :positional)
                   .new(true, "Box", :put, "Box.put", "lib/x.rb", File.join(ROOT, "lib/x.rb"), [], [Struct.new(:name).new(:x)])
    error = Branchout::Runner::ExceptionInfo.new(class_name: "ArgumentError", message: "bad x: 1", stable_message: true,
                                                 exact_message: "bad\n  x: 1")
    pins = [Branchout::Engine::Pin.new(input: Branchout::Input.new(args: [1]), value: nil, error: error, covers: [], thawed: false)]
    result = Branchout::Engine::Result.new(pins: pins, requires: [], load_paths: [], private_calls: [])
    assert_includes Branchout::Emitters.render("minitest", result, target, File.join(ROOT, "test/x_test.rb")),
                    %(    assert_equal "bad\\n  x: 1", error.message\n)
    assert_includes Branchout::Emitters.render("rspec", result, target, File.join(ROOT, "spec/x_spec.rb")),
                    %(raise_error(ArgumentError, "bad\\n  x: 1"))
  end

  # The report prints a message on one line, so only line breaks fold:
  # the blank String a FrozenError quotes keeps both its spaces.
  def test_a_reported_message_keeps_whitespace_that_is_not_a_line_break
    report = lambda do |message|
      raise ArgumentError, message
    rescue ArgumentError => e
      Branchout::Runner::ExceptionInfo.from(e, "lib/x.rb", File.join(ROOT, "lib/x.rb")).message
    end
    frozen = begin
      "  ".freeze << "x"
    rescue FrozenError => e
      Branchout::Runner::ExceptionInfo.from(e, "lib/x.rb", File.join(ROOT, "lib/x.rb"))
    end
    assert_equal %(can't modify frozen String: "  "), frozen.message
    assert frozen.stable_message
    assert_equal "a\tb  c", report.call("a\tb  c")
    assert_equal "  padded  ", report.call("  padded  ")
    assert_equal "first second third", report.call("\nfirst \n\n  second\r\nthird\n")
  end

  # Reading a directory raises Errno::EISDIR with the file descriptor the
  # process happened to get, so the test accepts any descriptor and pins
  # the rest of the message.
  def test_an_errno_message_is_pinned_without_its_file_descriptor
    Dir.mktmpdir do |dir|
      error = begin
        File.open(dir, &:gets)
      rescue Errno::EISDIR => e
        Branchout::Runner::ExceptionInfo.from(e, "lib/x.rb", File.join(ROOT, "lib/x.rb"))
      end
      assert_match(/fd:\d+/, error.message)
      refute error.stable_message
      pattern = Regexp.new(error.message_pattern)
      assert_match pattern, error.message.sub(/fd:\d+/, "fd:123")
      refute_match pattern, error.message.sub(/fd:\d+/, "fd:x")
      refute_match pattern, error.message.sub(dir, "#{dir}x")
    end
  end

  # A message that quotes a backtrace frame names the method as Ruby labels
  # it, and Ruby 3.4 changed labels from `run' to 'Box.run'. The test pins
  # the rest of the message and lets the label be either form, so a test
  # emitted on one Ruby passes on the other.
  def test_a_message_that_quotes_a_frame_is_pinned_without_its_label
    error = begin
      [1].each { raise ArgumentError, "raised in: #{caller_locations(0, 1).first.to_s.delete_prefix("#{ROOT}/")}\nnext" }
    rescue ArgumentError => e
      Branchout::Runner::ExceptionInfo.from(e, "lib/x.rb", File.join(ROOT, "lib/x.rb"))
    end
    refute error.stable_message
    line = __LINE__ - 5
    pattern = Regexp.new(error.message_pattern)
    ["test/test_emitters.rb:#{line}:in 'block in EmitterTest#test_a_message_that_quotes_a_frame_is_pinned_without_its_label'",
     "test/test_emitters.rb:#{line}:in `block in test_a_message_that_quotes_a_frame_is_pinned_without_its_label'"].each do |frame|
      assert_match pattern, "raised in: #{frame}\nnext"
    end
    refute_match pattern, "raised in: test/test_emitters.rb:#{line + 1}:in 'x'\nnext"

    target = Struct.new(:singleton, :const_name, :method_name, :entry, :display_path, :path, :parameters, :positional)
                   .new(true, "Box", :put, "Box.put", "lib/x.rb", File.join(ROOT, "lib/x.rb"), [], [Struct.new(:name).new(:x)])
    pins = [Branchout::Engine::Pin.new(input: Branchout::Input.new(args: [1]), value: nil, error: error, covers: [], thawed: false)]
    result = Branchout::Engine::Result.new(pins: pins, requires: [], load_paths: [], private_calls: [])
    literal = pattern.inspect
    assert_includes Branchout::Emitters.render("minitest", result, target, File.join(ROOT, "test/x_test.rb")),
                    "    assert_match(#{literal}, error.message)\n"
    assert_includes Branchout::Emitters.render("rspec", result, target, File.join(ROOT, "spec/x_spec.rb")),
                    "raise_error(ArgumentError, #{literal})"
  end

  def test_a_long_returned_string_is_cut_before_a_word_it_would_split
    pin = ->(value) { Branchout::Engine::Pin.new(input: Branchout::Input.new(args: [1]), value: value, error: nil, covers: [], thawed: false) }
    assert_equal %(returns "a fairly long string that keeps...), Branchout::Emitters::Support.outcome_text(pin.("a fairly long string that keeps going and going"), [])
    assert_equal %(returns "ab #{"c" * 33}...), Branchout::Emitters::Support.outcome_text(pin.("ab #{"c" * 50}"), [])
    assert_equal %(returns "abcdefghijk...), Branchout::Emitters::Support.outcome_text(pin.("abcdefghijk #{"z" * 40}"), [])
  end

  # A text over the limit cuts its outcome before the facts that tell it
  # from its siblings: a cut there would leave two texts that read alike.
  def test_a_long_text_cuts_its_outcome_before_its_telling_fact
    target = Struct.new(:singleton, :const_name, :method_name, :entry, :display_path, :path, :parameters, :positional)
                   .new(true, "Box", :put, "Box.put", "lib/x.rb", File.join(ROOT, "lib/x.rb"), [],
                        %i[requires target_path].map { |name| Struct.new(:name).new(name) })
    rows = [[[["/w/repo/lib/shop.rb"], "/w/repo/app/models/cart.rb"], ['require "shop"', 'require "cart"']],
            [[["/w/repo/lib/shop.rb"], "/w/repo/lib/shop/cart.rb"], ['require "shop"', 'require "shop/cart"']],
            [[["/w/repo/lib/shop.rb"], "/w/repo/lib/shop/cart.rb", true], ['require_relative "../lib/shop.rb"', "x"]],
            [[[], "/w/repo/lib/shop/cart.rb"], ['require "shop/cart"']]]
    pins = rows.map { |args, value| Branchout::Engine::Pin.new(input: Branchout::Input.new(args: args), value: value, error: nil, covers: [], thawed: false) }
    result = Branchout::Engine::Result.new(pins: pins, requires: [], load_paths: [], private_calls: [])
    texts = Branchout::Emitters.render("rspec", result, target, File.join(ROOT, "spec/x_spec.rb")).scan(/^ *(?:it|context) '(.*)' do$/).flatten
    assert_includes texts, 'returns ["require \"shop\"",... when target_path is "/w/repo/app/models/cart.rb"'
    assert(texts.all? { |text| text.length <= 80 }, texts.inspect)
  end

  # When the telling fact alone leaves too little room for the outcome, the
  # end is cut instead, and a digest tells the two texts apart.
  def test_a_text_whose_fact_leaves_no_room_cuts_its_end
    key = "a_keyword_with_a_name_long_enough_to_fill_a_line"
    target = Struct.new(:singleton, :const_name, :method_name, :entry, :display_path, :path, :parameters, :positional)
                   .new(true, "Box", :put, "Box.put", "lib/x.rb", File.join(ROOT, "lib/x.rb"), [], [])
    pins = %w[first second].map do |word|
      Branchout::Engine::Pin.new(input: Branchout::Input.new(args: [], kwargs: { key => "#{word} #{"z" * 40}" }), value: "v" * 30, error: nil, covers: [], thawed: false)
    end
    result = Branchout::Engine::Result.new(pins: pins, requires: [], load_paths: [], private_calls: [])
    texts = Branchout::Emitters.render("rspec", result, target, File.join(ROOT, "spec/x_spec.rb")).scan(/^ *it '(.*)' do$/).flatten
    assert_equal ["returns \"#{"v" * 30}\" when a_keyword_with_a... (input b9dd46)",
                  "returns \"#{"v" * 30}\" when a_keyword_with_a... (input f54c23)"], texts
  end

  # A returned String that quotes a frame, such as a "raised in:" line, is
  # matched the same way as such a message.
  def test_a_returned_string_that_quotes_a_frame_is_matched
    target = Struct.new(:singleton, :const_name, :method_name, :entry, :display_path, :path, :parameters, :positional)
                   .new(true, "Box", :put, "Box.put", "lib/x.rb", File.join(ROOT, "lib/x.rb"), [], [Struct.new(:name).new(:x)])
    value = "raised in: lib/x.rb:3:in 'block in Box.put'\n"
    pins = [Branchout::Engine::Pin.new(input: Branchout::Input.new(args: [1]), value: value, error: nil, covers: [], thawed: false)]
    result = Branchout::Engine::Result.new(pins: pins, requires: [], load_paths: [], private_calls: [])
    literal = %q(/\Araised in: lib\/x\.rb:3:in [`'][^`'\n]*'\n\z/)
    assert_includes Branchout::Emitters.render("minitest", result, target, File.join(ROOT, "test/x_test.rb")),
                    "    assert_match(#{literal}, Box.put(1))\n"
    assert_includes Branchout::Emitters.render("rspec", result, target, File.join(ROOT, "spec/x_spec.rb")),
                    "expect(described_class.put(1)).to match(#{literal})"
  end

  # A setter or an operator in a setup call has no plain form that keeps
  # its arguments, so it goes through send.
  def test_a_setter_or_an_operator_is_called_through_send
    support = Branchout::Emitters::Support
    assert_equal "cart.send(:limit=)", support.call_text("cart", "limit=", "", [])
    assert_equal "cart.send(:limit=, a: 1)", support.call_text("cart", "limit=", "a: 1", [])
    assert_equal "cart.send(:<<, 1)", support.call_text("cart", "<<", "1", [])
    assert_equal "cart.empty?", support.call_text("cart", "empty?", "", [])
    assert_equal "cart.add(1)", support.call_text("cart", "add", "1", [])
  end

  def test_clip_keeps_a_word_that_fills_the_limit
    support = Branchout::Emitters::Support
    assert_equal "abcd", support.clip(["abcd"], 4)
    assert_equal "abc", support.clip(["abcd"], 3)
    assert_equal "ab_c", support.clip(%w[ab c], 4)
    assert_equal "ab", support.clip(%w[ab cd], 4)
    key = Branchout::Emitters::Support::Key
    assert_equal "returns_due_cents_0", support.clip(["returns", key.new("due_cents"), "0", key.new("discount_cents"), "1000"], 30)
    assert_equal "returns_due_cents_0", support.clip(["returns", key.new("due_cents"), "0", key.new("discount_cents"), "1000"], 36)
    assert_equal "hash_lines_and_discount", support.clip(["hash", key.new("lines"), key.new("discount"), key.new("due_cents")], 25)
    assert_equal "returns_a_1", support.clip(["returns", key.new("a"), "1", key.new("b"), "longvalue"], 21)
  end

  def test_an_emitted_file_creates_its_directory
    Dir.mktmpdir do |dir|
      target = Struct.new(:singleton, :const_name, :method_name, :entry, :display_path, :path, :parameters, :positional)
                     .new(true, "Foo", :bar, "Foo.bar", "lib/foo.rb", File.join(dir, "lib/foo.rb"), [], [])
      destination = File.join(dir, "new/dir/foo_test.rb")
      Branchout::Emitters.write("minitest", Branchout::Engine::Result.new(pins: [], requires: [], load_paths: []), target, destination)
      assert_includes File.read(destination), "def test_no_inputs_discovered"
    end
  end

  def test_explicit_format_overrides_extension
    Dir.mktmpdir do |dir|
      inputs = File.join(dir, "inputs.json")
      File.write(inputs, JSON.generate({ "inputs" => [{ "args" => [0] }] }))
      destination = File.join(dir, "magic_spec.rb")
      _out, err, status = run_cli(
        "explore", "test/fixtures/magic.rb", "FixtureMagic.classify",
        "--inputs", inputs, "--strategy", "inputs", "--random", "0",
        "--emit-tests", destination, "--format", "minitest"
      )
      assert status.success?, err
      source = File.read(destination)
      assert_includes source, "Minitest::Test"
      refute_includes source, "RSpec.describe"
    end
  end

  def test_rspec_render_is_stable
    target = Branchout::Target.parse(File.join(ROOT, "test/fixtures/magic.rb"), "FixtureMagic.classify")
    result = Branchout::Engine.explore(
      target: target.path,
      entry: "FixtureMagic.classify",
      user_inputs: [Branchout::Input.new(args: [0]), Branchout::Input.new(args: [114514])],
      strategies: ["inputs"],
      random: 0
    )
    destination = File.join(ROOT, "spec/generated/magic_value_spec.rb")
    first = Branchout::Emitters.render("rspec", result, target, destination)
    second = Branchout::Emitters.render("rspec", result, target, destination)
    assert_equal first, second
    assert_includes first, "expect(described_class.classify(114514)).to eq(:magic)"
  end

  def run_cli(*args)
    CLIProcess.run(*args, chdir: ROOT)
  end

  module ValueObjects
    Positional = Struct.new(:a, :b, keyword_init: false)
    Keywords = Struct.new(:a, keyword_init: true)
    Doubled = Data.define(:n) do
      def initialize(n:) = super(n: n * 2)
    end
    Once = Data.define(:n) do
      def initialize(n:)
        raise ArgumentError, "made twice" if self.class.instance_variable_get(:@made)

        self.class.instance_variable_set(:@made, true)
        super
      end
    end
    Moved = Data.define(:a)
    MOVED = Moved.new(a: 1)
    remove_const(:Moved)
    Moved = Data.define(:a)
  end

  # A value object has a literal only when its class's new with its
  # members, by position or by keyword as the class takes them, makes an
  # equal value.
  def test_a_value_object_has_a_literal_only_when_new_reads_it_back
    support = Branchout::Emitters::Support
    positional = ValueObjects::Positional.new(1, 2)
    assert support.literal?(positional)
    assert_equal "EmitterTest::ValueObjects::Positional.new(1, 2)", support.ruby_literal(positional)
    assert support.literal?(ValueObjects::Keywords.new(a: 1))
    assert_equal "EmitterTest::ValueObjects::Keywords.new(a: 1)", support.ruby_literal(ValueObjects::Keywords.new(a: 1))
    refute support.literal?(ValueObjects::Doubled.new(n: 1))
    refute support.literal?(ValueObjects::Once.new(n: 1))
    refute support.literal?(ValueObjects::MOVED)
    refute support.literal?(Branchout::Code.parse("1"))
    refute support.literal?(DateTime.new(2026, 1, 1))
    assert_equal [Branchout::Code.parse("a = 1"), Branchout::Code.parse("b(a)")], support.statements(Branchout::Code.parse("a = 1\nb(a)"))
  end

  def test_literal_values_class_pins_and_cover_comments
    support = Branchout::Emitters::Support
    [nil, true, false, 1, "s", :s, [nil], { "a" => false }].each { |value| assert support.literal?(value), value.inspect }
    refute support.literal?({ Object.new => 1 })
    refute support.literal?({ "a" => Object.new })
    assert_equal "Struct", support.class_literal(Struct.new(:a).new(1))
    pin = Branchout::Engine::Pin.new(input: Branchout::Input.new(args: []), value: 1, error: nil, covers: [], thawed: false)
    assert_empty support.cover_comment(pin, "  ")
  end

  # A receiver built in statements appears in both formats, before the
  # entry call, for a returned value and for a raised error.
  def test_setup_statements_come_before_the_entry_in_both_formats
    target = Struct.new(:singleton, :const_name, :method_name, :entry, :display_path, :path, :parameters, :positional)
                   .new(false, "Shop::Cart", :total, "Shop::Cart#total", "lib/cart.rb", File.join(ROOT, "lib/cart.rb"), [], [])
    setup = [Branchout::Input::SetupCall.new("add", Branchout::Input.new(args: ["apple"], kwargs: { "qty" => 2 }))]
    input = Branchout::Input.new(args: [], receiver: Branchout::Input.new(args: ["EUR"]), setup: setup)
    error = Branchout::Runner::ExceptionInfo.new(class_name: "KeyError", message: "m", stable_message: false)
    pins = [nil, error].map { |raised| Branchout::Engine::Pin.new(input: input, value: 7, error: raised, covers: [], thawed: false) }
    arrange = "cart = Shop::Cart.new(\"EUR\")\n"
    pins.each do |pin|
      result = Branchout::Engine::Result.new(pins: [pin], requires: [], load_paths: [], private_calls: [])
      minitest = Branchout::Emitters.render("minitest", result, target, File.join(ROOT, "test/cart_test.rb"))
      rspec = Branchout::Emitters.render("rspec", result, target, File.join(ROOT, "spec/cart_spec.rb"))
      if pin.error
        assert_includes minitest, "    error = assert_raises(KeyError) do\n      #{arrange}      cart.add(\"apple\", qty: 2)\n      cart.total\n    end\n"
        assert_includes rspec, "    let(:cart) { described_class.new(\"EUR\") }\n\n    it 'raises KeyError after add(\"apple\", qty: 2)' do\n" \
                               "      expect {\n        cart.add(\"apple\", qty: 2)\n        total\n      }.to raise_error(KeyError)\n"
      else
        assert_includes minitest, "    #{arrange}    cart.add(\"apple\", qty: 2)\n    assert_equal 7, cart.total\n"
        assert_includes rspec, "    subject(:total) { cart.total }\n\n    let(:cart) { described_class.new(\"EUR\") }\n\n" \
                               "    before do\n      cart.add(\"apple\", qty: 2)\n    end\n\n    it \"returns 7\" do\n      expect(total).to eq(7)\n"
      end
    end
    name = Branchout::Emitters::Support.test_names(pins.take(1)).first
    assert_match(/\Atest_new_eur_add_apple_qty_2_returns_7\z/, name)

    thawed = Branchout::Engine::Pin.new(input: input, value: 7, error: nil, covers: [], thawed: true)
    result = Branchout::Engine::Result.new(pins: [thawed], requires: [], load_paths: [], private_calls: [])
    minitest = Branchout::Emitters.render("minitest", result, target, File.join(ROOT, "test/cart_test.rb"))
    rspec = Branchout::Emitters.render("rspec", result, target, File.join(ROOT, "spec/cart_spec.rb"))
    assert_includes minitest, "#{thawed_comment("    ")}    cart = Shop::Cart.new(+\"EUR\")\n    cart.add(+\"apple\", qty: 2)\n"
    assert_includes rspec, "    let(:cart) { described_class.new(+\"EUR\") }\n\n    before do\n      cart.add(+\"apple\", qty: 2)\n    end\n\n" \
                           "    it \"returns 7\" do\n#{thawed_comment("      ")}      expect(total).to eq(7)\n"
  end

  def test_names_and_outcomes_of_keywords_nil_and_long_values
    pin = ->(value) { Branchout::Engine::Pin.new(input: Branchout::Input.new(args: [1]), value: value, error: nil, covers: [], thawed: false) }
    keywords = Branchout::Engine::Pin.new(input: Branchout::Input.new(args: [1], kwargs: { "k" => 2 }), value: nil, error: nil, covers: [], thawed: false)
    assert_match(/\Atest_1_k_2_returns_nil\z/, Branchout::Emitters::Support.test_names([keywords]).first)
    outcome = ->(value) { Branchout::Emitters::Support.outcomes([pin.(value)]).values.first }
    assert_equal "returns #{("a" * 38).inspect}", outcome.("a" * 38)
    assert_equal "returns #{("a" * 36).inspect[0, 37]}...", outcome.("a" * 39)
    assert_equal "returns [1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, ...", outcome.([1] * 20)
    assert_equal "returns an Array of 2", outcome.([[1] * 20, [2]])
    assert_equal "returns a Hash of #{(1..9).map { |n| "key#{n}" }.join(", ")}", outcome.((1..9).to_h { |n| [:"key#{n}", n] })
    assert_equal "returns Set[1]", outcome.(Set[1])
    assert_equal "returns an Object", outcome.(Object.new)
  end

  # A long Array of Strings says its first words in RSpec, as the minitest
  # name does, rather than only its size.
  def test_a_long_array_of_strings_says_its_start_in_both_formats
    pin = Branchout::Engine::Pin.new(input: Branchout::Input.new(args: ["../lib/shop/cart"]),
                                     value: ["require_relative \"../lib/shop/cart_items\""], error: nil, covers: [], thawed: false)
    assert_equal 'returns ["require_relative \"../lib/shop/cart...', Branchout::Emitters::Support.outcomes([pin]).values.first
    assert_equal "test_lib_shop_cart_returns_array_require_relative", Branchout::Emitters::Support.test_names([pin]).first
  end

  # A collection inside an argument is named by its key and its size, so
  # two inputs that differ only in how many groups they hold read apart.
  def test_a_collection_in_an_argument_is_named_by_its_key_and_size
    pin = lambda do |groups|
      Branchout::Engine::Pin.new(input: Branchout::Input.new(args: [{ "groups" => groups, "tags" => [], "env" => {}, "id" => 7 }]),
                                 value: :ok, error: nil, covers: [], thawed: false)
    end
    assert_equal %w[test_groups_3_tags_empty_env_empty_7_returns_ok test_groups_1_tags_empty_env_empty_7_returns_ok],
                 Branchout::Emitters::Support.test_names([pin.([[1], [2], [3]]), pin.([[1]])])
    assert_equal ["test_array_of_2_returns_ok"], Branchout::Emitters::Support.test_names([
      Branchout::Engine::Pin.new(input: Branchout::Input.new(args: [[[1], [2]]]), value: :ok, error: nil, covers: [], thawed: false)
    ])
  end

  # A leaf is named by its deepest key only when no other leaf ends in that
  # key: id at the top and items[0].id read apart.
  def test_a_key_at_two_depths_is_named_by_the_path_that_tells_them_apart
    pin = lambda do |id, item|
      Branchout::Engine::Pin.new(input: Branchout::Input.new(args: [{ "id" => id, "items" => [{ "id" => item }] }]),
                                 value: :ok, error: nil, covers: [], thawed: false)
    end
    assert_equal %w[test_items_id_k02_returns_ok test_items_id_k03_returns_ok],
                 Branchout::Emitters::Support.test_names([pin.("k01", "k02"), pin.("k01", "k03")])
    value = ->(id, item) { { "id" => id, "items" => [{ "id" => item }] } }
    outcome_pins = [[1, 1], [1, 2], [2, 1]].map { |a, b| Branchout::Engine::Pin.new(input: Branchout::Input.new(args: [a, b]), value: value.(a, b), error: nil, covers: [], thawed: false) }
    assert_equal ['returns "id" => 1, "items" => [{"id" => 1}]', 'returns "id" => 1, "items" => [{"id" => 2}]', 'returns "id" => 2, "items" => [{"id" => 1}]'],
                 Branchout::Emitters::Support.outcomes(outcome_pins, short: true).values
  end

  # Inputs that share their first steps share a context with the let or
  # the before that holds them; a raising input keeps its calls inline; the
  # facts every input shares are left out.
  def test_rspec_groups_inputs_by_the_steps_they_share
    target = Struct.new(:singleton, :const_name, :method_name, :entry, :display_path, :path, :parameters, :positional)
                   .new(false, "Shop::Cart", :total, "Shop::Cart#total", "lib/cart.rb", File.join(ROOT, "lib/cart.rb"),
                        [], [Struct.new(:name).new(:tax), Struct.new(:name).new(:round)])
    call = ->(name, *args) { Branchout::Input::SetupCall.new(name, Branchout::Input.new(args: args)) }
    pin = lambda do |args, value, new: nil, setup: [], error: nil|
      input = Branchout::Input.new(args: args, receiver: new && Branchout::Input.new(args: new), setup: setup)
      Branchout::Engine::Pin.new(input: input, value: value, error: error, covers: [], thawed: false)
    end
    error = Branchout::Runner::ExceptionInfo.new(class_name: "ArgumentError", message: "m", stable_message: true)
    pins = [
      pin.([1, true], 0),
      pin.([1, true], 300, setup: [call.("add", "apple", 3)]),
      pin.([2, true], 600, setup: [call.("add", "apple", 3)]),
      pin.([1, true], 700, setup: [call.("add", "apple", 3), call.("add", "pear", 4)]),
      pin.([1, true], nil, setup: [call.("add", "apple", 0)], error: error),
      pin.([1, true], 5, new: ["EUR"])
    ]
    result = Branchout::Engine::Result.new(pins: pins, requires: [], load_paths: [], private_calls: [])
    rspec = Branchout::Emitters.render("rspec", result, target, File.join(ROOT, "spec/cart_spec.rb"))
    assert_equal <<~'RUBY', rspec.split("\n\n", 4).last
      RSpec.describe Shop::Cart do
        describe "#total" do
          context "with new" do
            let(:cart) { described_class.new }

            it "returns 0 when tax is 1" do
              expect(cart.total(1, true)).to eq(0)
            end

            it 'raises ArgumentError after add("apple", 0) when tax is 1' do
              expect {
                cart.add("apple", 0)
                cart.total(1, true)
              }.to raise_error(ArgumentError, "m")
            end

            context 'after add("apple", 3)' do
              before do
                cart.add("apple", 3)
              end

              it "returns 300 when tax is 1" do
                expect(cart.total(1, true)).to eq(300)
              end

              it "returns 600 when tax is 2" do
                expect(cart.total(2, true)).to eq(600)
              end

              context 'after add("pear", 4)' do
                before do
                  cart.add("pear", 4)
                end

                it "returns 700 when tax is 1" do
                  expect(cart.total(1, true)).to eq(700)
                end
              end
            end
          end

          context 'with new("EUR")' do
            let(:cart) { described_class.new("EUR") }

            it "returns 5 when tax is 1" do
              expect(cart.total(1, true)).to eq(5)
            end
          end
        end
      end
    RUBY
  end

  # A test written outside the target's tree requires it by absolute path,
  # not by a climb to / that breaks once either file moves.
  def test_a_require_shares_a_directory_or_is_absolute
    support = Branchout::Emitters::Support
    assert_equal "../lib/a.rb", support.relative_require("/w/repo/test/a_test.rb", "/w/repo/lib/a.rb")
    assert_equal "./a.rb", support.relative_require("/w/repo/a_test.rb", "/w/repo/a.rb")
    assert_equal "/home/u/repo/lib/a.rb", support.relative_require("/tmp/out/a_test.rb", "/home/u/repo/lib/a.rb")
  end

  # Only a file required by path from out of the test's project is one
  # that ties the test to this machine.
  def test_a_file_required_by_path_from_out_of_the_project_is_listed
    support = Branchout::Emitters::Support
    magic = File.join(ROOT, "test/fixtures/magic.rb")
    Dir.mktmpdir do |dir|
      assert_equal [magic], support.required_outside_project([], magic, File.join(dir, "magic_test.rb"))
      assert_equal [], support.required_outside_project([], magic, File.join(dir, "magic_test.rb"), by_name: true)
      assert_equal [], support.required_outside_project([], File.join(dir, "lib/magic.rb"), File.join(dir, "test/magic_test.rb"))
      %w[app other].each do |name|
        FileUtils.mkdir_p(File.join(dir, name))
        File.write(File.join(dir, name, "Gemfile"), "")
      end
      climbed = File.join(dir, "app/lib/magic.rb")
      assert_equal [climbed], support.required_outside_project([], climbed, File.join(dir, "other/test/magic_test.rb"))
    end
    assert_equal [], support.required_outside_project([], magic, File.join(ROOT, "tmp/magic_test.rb"))
  end

  # A target outside the working directory is named from its project's
  # root, or from the emitted file when no project holds it, so a committed
  # header carries no machine path.
  def test_the_target_header_carries_no_machine_path
    Dir.mktmpdir do |dir|
      project = File.join(dir, "project")
      FileUtils.mkdir_p(File.join(project, "lib"))
      File.write(File.join(project, "Gemfile"), "")
      FileUtils.cp(File.join(ROOT, "test/fixtures/magic.rb"), File.join(project, "lib/magic.rb"))
      loose = File.join(dir, "loose")
      FileUtils.mkdir_p(loose)
      FileUtils.cp(File.join(ROOT, "test/fixtures/magic.rb"), File.join(loose, "magic.rb"))
      inputs = File.join(dir, "inputs.json")
      File.write(inputs, JSON.generate({ "inputs" => [[0]] }))
      [[File.join(project, "lib/magic.rb"), File.join(project, "test/magic_test.rb"), "lib/magic.rb"],
       [File.join(loose, "magic.rb"), File.join(loose, "test/magic_spec.rb"), "../magic.rb"]].each do |target, out, shown|
        _out, err, status = run_cli("explore", target, "FixtureMagic.classify", "--inputs", inputs,
                                    "--strategy", "inputs", "--random", "0", "--emit-tests", out)
        assert status.success?, err
        assert_includes File.read(out), "\n# target: #{shown}\n"
      end
      # Under the working directory the header names the target as the report does.
      out = File.join(project, "lib/magic_test.rb")
      _out, err, status = CLIProcess.run("explore", "magic.rb", "FixtureMagic.classify", "--inputs", inputs,
                                         "--strategy", "inputs", "--random", "0", "--emit-tests", out, chdir: File.join(project, "lib"))
      assert status.success?, err
      assert_includes File.read(out), "\n# target: magic.rb\n"
    end
  end

  # The subject and the receiver keep clear of RSpec's own names, a fact
  # names a keyword or an unnamed argument, a long value is cut, and two
  # examples whose text would be the same get their input's digest.
  def test_rspec_facts_name_a_leaf_by_a_path_a_reader_writes
    target_for = lambda do |*params|
      Struct.new(:singleton, :const_name, :method_name, :entry, :display_path, :path, :parameters, :positional)
            .new(true, "Model", :value, "Model.value", "lib/x.rb", File.join(ROOT, "lib/x.rb"), [], params.map { |name| Struct.new(:name).new(name) })
    end
    render = lambda do |target, args_list|
      pins = args_list.map { |args| Branchout::Engine::Pin.new(input: Branchout::Input.new(args: args), value: 1, error: nil, covers: [], thawed: false) }
      result = Branchout::Engine::Result.new(pins: pins, requires: [], load_paths: [], private_calls: [])
      Branchout::Emitters.render("rspec", result, target, File.join(ROOT, "spec/x_spec.rb")).scan(/^ *(?:it|context) (.*) do$/).flatten
    end
    node = ->(value) { { "kind" => "app", "args" => [{ "kind" => "int", "value" => value }], "a b" => value } }
    labels = render.(target_for.(:node), [[node.(7)], [node.(0)]])
    assert_includes labels, %q('returns 1 when node["args"][0]["value"] is 7 and node["a b"] is 7')
    labels = render.(target_for.(:node, :env), [[node.(7), 1], [node.(0), 1]])
    assert_includes labels, %q('returns 1 when node["args"][0]["value"] is 7 and node["a b"] is 7')
    assert_includes render.(target_for.(:x), [[7], [0]]), '"returns 1 when x is 7"'
    # A destructured parameter has no name: its leaf reads as the argument.
    assert_includes render.(target_for.(nil), [[7], [0]]), '"returns 1 when argument 1 is 7"'
  end

  # A context says only the facts that tell it from its siblings: every
  # modulo node with a 7 has an int second operand, so no context says
  # args[1].kind.
  def test_an_rspec_context_says_only_the_facts_that_tell_it_apart
    target = Struct.new(:singleton, :const_name, :method_name, :entry, :display_path, :path, :parameters, :positional)
                   .new(true, "Model", :value, "Model.value", "lib/x.rb", File.join(ROOT, "lib/x.rb"), [], [Struct.new(:name).new(:node)])
    modulo = ->(a, b) { { "opcode" => "imod", "args" => [{ "kind" => "int", "value" => a }, { "kind" => a.negative? ? "nat" : "int", "value" => b }] } }
    pins = [[7, 0], [-7, 3], [7, 3]].map do |a, b|
      Branchout::Engine::Pin.new(input: Branchout::Input.new(args: [modulo.(a, b)]), value: 1, error: nil, covers: [], thawed: false)
    end
    result = Branchout::Engine::Result.new(pins: pins, requires: [], load_paths: [], private_calls: [])
    texts = Branchout::Emitters.render("rspec", result, target, File.join(ROOT, "spec/x_spec.rb")).scan(/^ *((?:it|context) .*) do$/).flatten
    assert_equal [%q(it 'returns 1 when node["args"][0]["value"] is -7'), %q(context 'when node["args"][0]["value"] is 7'),
                  %q(it 'returns 1 when node["args"][1]["value"] is 0'), %q(it 'returns 1 when node["args"][1]["value"] is 3')], texts
  end

  # A text is quoted so that it needs no escape where one quoting allows it.
  def test_rspec_texts_need_no_escapes
    target = Struct.new(:singleton, :const_name, :method_name, :entry, :display_path, :path, :parameters, :positional)
                   .new(true, "Box", :put, "Box.put", "lib/x.rb", File.join(ROOT, "lib/x.rb"), [], [Struct.new(:name).new(:x)])
    pins = ["it's", "(it's)", "a\\b", "tab\t", 'say "hi"'].map { |arg| Branchout::Engine::Pin.new(input: Branchout::Input.new(args: [arg]), value: 1, error: nil, covers: [], thawed: false) }
    result = Branchout::Engine::Result.new(pins: pins, requires: [], load_paths: [], private_calls: [])
    texts = Branchout::Emitters.render("rspec", result, target, File.join(ROOT, "spec/x_spec.rb")).scan(/^ *it (.*) do$/).flatten
    assert_equal [%q(%q(returns 1 when x is "it's")), %q("returns 1 when x is \"(it's)\""),
                  "returns 1 when x is #{"a\\b".inspect}".inspect, %q('returns 1 when x is "tab\t"'),
                  %q('returns 1 when x is "say \"hi\""')], texts
  end

  # The cuts at their edges: a String parts from its peers 20 characters
  # in, starts at a word up to 12 characters back, and ends with "..."
  # only when something follows; another long value is cut at 27; and a
  # digest goes inside the 80 characters, cutting only past them.
  def test_rspec_texts_are_cut_at_their_limits
    target = Struct.new(:singleton, :const_name, :method_name, :entry, :display_path, :path, :parameters, :positional)
                   .new(true, "Box", :put, "Box.put", "lib/x.rb", File.join(ROOT, "lib/x.rb"), [], [Struct.new(:name).new(:x)])
    pin = ->(arg, value = 1) { Branchout::Engine::Pin.new(input: Branchout::Input.new(args: [arg]), value: value, error: nil, covers: [], thawed: false) }
    texts = lambda do |pins|
      result = Branchout::Engine::Result.new(pins: pins, requires: [], load_paths: [], private_calls: [])
      Branchout::Emitters.render("rspec", result, target, File.join(ROOT, "spec/x_spec.rb")).scan(/^ *it (.*) do$/).flatten
    end
    args = ["#{"a" * 20}X#{"c" * 11}", "#{"a" * 20}Z#{"c" * 11}", "#{"b" * 8} #{"b" * 21}X#{"d" * 15}", "#{"b" * 8} #{"b" * 21}Z#{"d" * 15}", 10**40]
    assert_equal [%q('returns 1 when x is "...aaaaaaaaaaXccccccccccc"'), %q('returns 1 when x is "...aaaaaaaaaaZccccccccccc"'),
                  %q('returns 1 when x is "...bbbbbbbbbbbbbbbbbbbbbX..."'), %q('returns 1 when x is "...bbbbbbbbbbbbbbbbbbbbbZ..."'),
                  %q("returns 1 when x is 100000000000000000000000000...")], texts.(args.map { |arg| pin.(arg) })
    fits = texts.([10**40 + 1, 10**40 + 2].map { |arg| pin.(arg, "w" * 14) })
    assert_equal [%q('returns "wwwwwwwwwwwwww" when x is 100000000000000000000000000... (input 724252)'),
                  %q('returns "wwwwwwwwwwwwww" when x is 100000000000000000000000000... (input 574625)')], fits
    cut = texts.([10**40 + 1, 10**40 + 2].map { |arg| pin.(arg, "w" * 15) })
    assert_equal [%q('returns "wwwwwwwwwwwwwww" when x is 10000000000000000000000000... (input 724252)'),
                  %q('returns "wwwwwwwwwwwwwww" when x is 10000000000000000000000000... (input 574625)')], cut
  end

  # A context after a receiver keeps the facts that tell it apart; one
  # whose every fact its sibling shares keeps its first; and a long
  # example names a deep outcome leaf by its last key.
  def test_rspec_contexts_keep_the_facts_a_reader_needs
    target_for = lambda do |singleton|
      Struct.new(:singleton, :const_name, :method_name, :entry, :display_path, :path, :parameters, :positional)
            .new(singleton, "Box", :put, "Box#put", "lib/x.rb", File.join(ROOT, "lib/x.rb"), [], [Struct.new(:name).new(:x)])
    end
    pin = ->(input, value = 1) { Branchout::Engine::Pin.new(input: input, value: value, error: nil, covers: [], thawed: false) }
    texts = lambda do |target, pins|
      result = Branchout::Engine::Result.new(pins: pins, requires: [], load_paths: [], private_calls: [])
      Branchout::Emitters.render("rspec", result, target, File.join(ROOT, "spec/x_spec.rb")).scan(/^ *((?:it|context) .*) do$/).flatten
    end
    received = [[1, 1, 1, 1], [1, 1, 1, 2], [2, 1, 2, 1], [3, 5, 1, 1]].map do |r, *args|
      pin.(Branchout::Input.new(receiver: Branchout::Input.new(args: [r]), args: args))
    end
    assert_equal ['context "with new(1) when x is 1 and argument 2 is 1"', 'it "returns 1 when argument 3 is 1"',
                  'it "returns 1 when argument 3 is 2"', 'context "with new(2)"',
                  'it "returns 1 when x is 1, argument 2 is 2 and argument 3 is 1"', 'context "with new(3)"',
                  'it "returns 1 when x is 5, argument 2 is 1 and argument 3 is 1"'], texts.(target_for.(false), received)
    shapes = [{ "r" => 1, "q" => 2, "s" => 1 }, { "r" => 1, "q" => 2, "s" => 2 }, { "r" => 1, "p" => 1, "q" => 2, "s" => 1 },
              { "r" => 2, "q" => 3, "s" => 1 }]
    assert_includes texts.(target_for.(true), shapes.map { |arg| pin.(Branchout::Input.new(args: [arg])) }), %q(context 'when x["q"] is 2')
    shapes = [{ "r" => 1, "q" => 2, "t" => 5, "s" => 1 }, { "r" => 1, "q" => 2, "t" => 5, "s" => 2 },
              { "r" => 1, "p" => 1, "q" => 2, "t" => 6, "s" => 1 }, { "r" => 2, "q" => 3, "t" => 5, "s" => 1 }]
    assert_includes texts.(target_for.(true), shapes.map { |arg| pin.(Branchout::Input.new(args: [arg])) }), %q(context 'when x["t"] is 5')
    deep = ->(status) { { "report" => { "summary" => { "last_run" => { "status" => status } } } } }
    long = [["failed", "one"], ["passed", "two"]].map { |status, word| pin.(Branchout::Input.new(args: ["a long piece of text #{word}"]), deep.(status)) }
    assert_equal [%q(it 'returns "status" => "failed" when x is "a long piece of text one"'),
                  %q(it 'returns "status" => "passed" when x is "a long piece of text two"')], texts.(target_for.(true), long)
  end

  # A text over 80 characters keeps only the facts that tell it from its
  # siblings, then names them by their deepest key, so a deep document
  # reads "when status is "timeout"" and not its whole tree.
  def test_a_long_rspec_text_says_only_the_part_that_differs
    target = Struct.new(:singleton, :const_name, :method_name, :entry, :display_path, :path, :parameters, :positional)
                   .new(true, "Assessor", :apply, "Assessor.apply", "lib/x.rb", File.join(ROOT, "lib/x.rb"), [], [Struct.new(:name).new(:doc)])
    doc = lambda do |status|
      { "methods" => [{ "id" => "m01", "bare_name" => "a", "file" => "lib/a.rb", "start_line" => 1, "end_line" => 3 }],
        "tests" => [{ "id" => "t1", "classification" => "candidate", "head" => { "last_run" => { "result" => { "status" => status } } } }] }
    end
    pins = [{ "methods" => [], "tests" => [] }, doc.("failed"), doc.("timed out after 30 seconds")].map do |arg|
      Branchout::Engine::Pin.new(input: Branchout::Input.new(args: [arg]), value: 1, error: nil, covers: [], thawed: false)
    end
    result = Branchout::Engine::Result.new(pins: pins, requires: [], load_paths: [], private_calls: [])
    texts = Branchout::Emitters.render("rspec", result, target, File.join(ROOT, "spec/x_spec.rb")).scan(/^ *((?:it|context) .*) do$/).flatten
    assert_equal [%q(it 'returns 1 when doc["methods"] is [] and doc["tests"] is []'), %q(context 'when doc["methods"][0]["id"] is "m01"'),
                  %q(it 'returns 1 when doc holds "status" => "failed"'),
                  %q(it 'returns 1 when doc holds "status" => "timed out after 30 seconds"')], texts
    # An instance method's receiver is a step too; it names no leaf.
    target.singleton = false
    texts = Branchout::Emitters.render("rspec", result, target, File.join(ROOT, "spec/x_spec.rb")).scan(/^ *((?:it|context) .*) do$/).flatten
    assert_includes texts, %q(it 'returns 1 when doc holds "status" => "timed out after 30 seconds"')
    target.singleton = true

    with_status = pins.drop(1).map { |pin| pin.dup.tap { |copy| copy.input = Branchout::Input.new(args: [{ "status" => "ready", **pin.input.args[0] }]) } }
    result = Branchout::Engine::Result.new(pins: [pins[0], *with_status], requires: [], load_paths: [], private_calls: [])
    texts = Branchout::Emitters.render("rspec", result, target, File.join(ROOT, "spec/x_spec.rb")).scan(/^ *((?:it|context) .*) do$/).flatten
    assert_equal [%q(context 'when doc["status"] is "ready"'), %q(it 'returns 1 when doc holds "result" => {"status" => "timed out after 30 seconds"}')], texts.values_at(1, 3)

    # A short path that is the whole path is the lookup itself.
    pins = [1, 2].map do |id|
      Branchout::Engine::Pin.new(input: Branchout::Input.new(args: [{ "id" => "a fairly long identifier #{id}", "status" => "failed" }]),
                                 value: "a returned text that runs on for a while", error: nil, covers: [], thawed: false)
    end
    result = Branchout::Engine::Result.new(pins: pins, requires: [], load_paths: [], private_calls: [])
    texts = Branchout::Emitters.render("rspec", result, target, File.join(ROOT, "spec/x_spec.rb")).scan(/^ *((?:it|context) .*) do$/).flatten
    assert_equal [%q(it 'returns "a returned text that ... when doc["id"] is "a fairly long identifier 1"'),
                  %q(it 'returns "a returned text that ... when doc["id"] is "a fairly long identifier 2"')], texts
  end

  def test_rspec_names_subjects_receivers_and_facts
    target_for = lambda do |const, method, singleton: false|
      Struct.new(:singleton, :const_name, :method_name, :entry, :display_path, :path, :parameters, :positional)
            .new(singleton, const, method, "#{const}##{method}", "lib/x.rb", File.join(ROOT, "lib/x.rb"),
                 [], [Struct.new(:name).new(:x)])
    end
    pin = ->(input, value = 1, arms = []) { Branchout::Engine::Pin.new(input: input, value: value, error: nil, covers: arms, thawed: false) }
    render = lambda do |target, pins, pin_keys: []|
      result = Branchout::Engine::Result.new(pins: pins, requires: [], load_paths: [], private_calls: [])
      Branchout::Emitters.render("rspec", result, target, File.join(ROOT, "spec/x_spec.rb"), pin_keys: pin_keys)
    end
    bare = pin.(Branchout::Input.new(args: []), 1, [Branchout::Engine::Cover.new(line: 1, column: 0, text: "if x -> then")])
    empty_steps = render.(target_for.("Box", :ping, singleton: true), [bare, bare.dup])
    assert_equal 2, empty_steps.scan("expect(ping).to eq(1)").size
    source = render.(target_for.("Example", :describe), [bare])
    assert_includes source, "    subject { object.describe }\n\n    let(:object) { described_class.new }\n"
    assert_includes source, "      # covers:\n      #   line 1: if x -> then\n      expect(subject).to eq(1)\n"
    assert_includes render.(target_for.("End", :total), [bare]), "    subject(:total) { object.total }\n"
    assert_includes render.(target_for.("Total", :total), [bare]), "    subject { total.total }\n"
    assert_includes render.(target_for.("Box", :limit=), [bare]), "    subject { box.send(:limit=) }\n"
    assert_includes render.(target_for.("Box", :end), [bare]), "    subject { box.end }\n"

    fits = "a" * 28
    long = ->(tail) { pin.(Branchout::Input.new(args: ["#{"a" * 40}#{tail}", 5, 6], kwargs: { "k" => 2 })) }
    pins = [pin.(Branchout::Input.new(args: [fits, 5, 7], kwargs: { "k" => 3 })), long.("x"), long.("y")]
    source = render.(target_for.("Box", :put, singleton: true), pins)
    assert_includes source, "it '#{"returns 1 when x is #{fits.inspect}, argument 3 is 7 and k is 3"}' do"
    # Two long strings that share their start are cut where they part.
    assert_includes source, "it '#{"returns 1 when x is \"...#{"a" * 10}x\", argument 3 is 6 and k is 2"}' do"
    assert_includes source, "it '#{"returns 1 when x is \"...#{"a" * 10}y\", argument 3 is 6 and k is 2"}' do"
    refute_includes source, "(input"
    refute_includes source, "subject"
    sentence = "a fairly long string that keeps going and going"
    texts = render.(target_for.("Box", :put, singleton: true), ["#{sentence} on", "#{sentence} off", "an early part #{sentence}"].map { |arg| pin.(Branchout::Input.new(args: [arg])) })
    assert_includes texts, "it '#{"returns 1 when x is \"...and going on\""}' do"
    assert_includes texts, "it '#{"returns 1 when x is \"...and going off\""}' do"
    assert_includes texts, "it '#{"returns 1 when x is \"an early part a fairly...\""}' do"
    # A path is cut after a separator, keeps an end that "..." would not
    # shorten, and ends where a word does.
    dir = "/srv/scratchpad/r13qd/sp ace/"
    texts = render.(target_for.("Box", :put, singleton: true), ["#{dir}recorded.qnt", "#{dir}missing.qntx", "#{dir}nothing.qntxy"].map { |arg| pin.(Branchout::Input.new(args: [arg])) })
    assert_includes texts, %q(it 'returns 1 when x is "...r13qd/sp ace/recorded.qnt"' do)
    assert_includes texts, %q(it 'returns 1 when x is "...r13qd/sp ace/missing.qntx"' do)
    assert_includes texts, %q(it 'returns 1 when x is "...r13qd/sp ace/nothing..."' do)
    # The directories of a path under the temporary directory differ per
    # machine, so a description names its file alone.
    dir = File.join(Dir.tmpdir, "r13qd/sp ace/")
    texts = render.(target_for.("Box", :put, singleton: true), ["#{dir}recorded.qnt", "#{dir}missing.qntx"].map { |arg| pin.(Branchout::Input.new(args: [arg])) })
    assert_includes texts, %q(it 'returns 1 when x is "recorded.qnt"' do)
    assert_includes texts, %q(it 'returns 1 when x is "missing.qntx"' do)
    # Files that share a long start are cut where they part, as other Strings are.
    texts = render.(target_for.("Box", :put, singleton: true), %w[one two].map { |end_| pin.(Branchout::Input.new(args: ["#{dir}#{"a" * 30}_#{end_}.csv"])) })
    assert_includes texts, %(it 'returns 1 when x is "...#{"a" * 9}_one.csv"' do)

    struct = Struct.new(:a)
    shaped = [pin.(Branchout::Input.new(args: [1]), { total: 1, tax: 0 }), pin.(Branchout::Input.new(args: [2]), [struct.new(1)]),
              pin.(Branchout::Input.new(args: [3]), { "s" => Set[1] }), pin.(Branchout::Input.new(args: [4]), Set[1])]
    source = render.(target_for.("Box", :put, singleton: true), shaped, pin_keys: %w[tax])
    assert_includes source, "expect(described_class.put(1)).to include({ tax: 0 })\n"
    assert_includes source, "expect(described_class.put(2)).to match([a_kind_of(Struct).and(have_attributes(a: 1))])\n"
    assert_includes source, "expect(described_class.put(3)).to eq({ \"s\" => Set[1] })\n"
    assert_includes source, "expect(described_class.put(4)).to eq(Set[1])\n"
    result = Branchout::Engine::Result.new(pins: shaped.first(1), requires: [], load_paths: [], private_calls: [])
    minitest = Branchout::Emitters.render("minitest", result, target_for.("Box", :put, singleton: true),
                                          File.join(ROOT, "test/x_test.rb"), pin_keys: %w[tax])
    assert_includes minitest, "    assert_equal({ tax: 0 }, Box.put(1).slice(:tax))\n"
  end

  def test_an_empty_run_emits_a_skip_and_requires_load_first
    target = Struct.new(:singleton, :const_name, :method_name, :entry, :display_path, :path, :parameters, :positional)
                   .new(true, "Foo", :bar, "Foo.bar", "lib/foo.rb", File.join(ROOT, "lib/foo.rb"), [], [])
    result = Branchout::Engine::Result.new(pins: [], requires: [File.join(ROOT, "lib/all.rb")], load_paths: [])
    destination = File.join(ROOT, "test/foo_test.rb")
    minitest = Branchout::Emitters.render("minitest", result, target, destination)
    assert_includes minitest, "require_relative \"../lib/all.rb\"\nrequire_relative \"../lib/foo.rb\"\n"
    assert_includes minitest, "  def test_no_inputs_discovered\n    skip \"branchout did not discover an input\"\n  end\n"
    rspec = Branchout::Emitters.render("rspec", result, target, destination)
    assert_includes rspec, "require_relative \"../lib/all.rb\"\nrequire_relative \"../lib/foo.rb\"\n"
    assert_includes rspec, "    it \"discovers no inputs\" do\n      skip \"branchout did not discover an input\"\n    end\n"
  end

  def test_a_path_with_no_key_is_named_by_its_whole_path
    support = Branchout::Emitters::Support
    assert_equal [0, 1], support.telling_path([0, 1], [[0, 1], [0, 2]])
    assert_nil support.telling_key([0], [[0], ["status"]])
    assert_equal ["returns", "1", support::Key.new("status"), "2"], support.outcome_entry_words([[[0], 1], [["status"], 2]])
  end
end

class NameFactsTest < Minitest::Test
  def pin(value, args = [1])
    Branchout::Engine::Pin.new(input: Branchout::Input.new(args: args), value: value, error: nil, covers: [], thawed: false)
  end

  def support = Branchout::Emitters::Support

  # A [status, payload] pair says its scalar and the keys of its Hash, not
  # only its size.
  def test_an_array_of_a_scalar_and_a_hash_says_both
    value = [:ok, { "id" => 1, "name" => "a name long enough to pass forty" }]
    assert_equal "returns [:ok, a Hash of id, name]", support.outcomes([pin(value)]).values.first
    assert_equal "test_1_returns_array_ok_hash_id_and_name", support.test_names([pin(value)]).first
    assert_equal "returns an Array of 2", support.outcomes([pin([[1] * 20, [2]])]).values.first
  end

  # An Array that holds a scalar and a collection says array, so
  # ["Done", []] does not read as the String "Done".
  def test_an_array_of_a_scalar_and_a_collection_says_array
    assert_equal %w[test_1_returns_array_done_empty_array test_2_returns_done],
                 support.test_names([pin(["Done", []], [1]), pin("Done", [2])])
  end

  # An Array of scalars is not named as its item, and a Hash outcome's
  # first key follows "returns" with one underscore.
  def test_an_array_holding_nil_is_not_named_nil
    assert_equal %w[test_1_returns_array_nil test_2_returns_nil test_3_returns_k_7 test_4_returns_k_8],
                 support.test_names([pin([nil], [1]), pin(nil, [2]), pin({ "k" => 7 }, [3]),
                                     pin({ "k" => 8, "v" => 1 }, [4])])
  end

  # A Hash key that reads as nil, true, or false says it is a key, so
  # returns_nil_0 never names {"NIL" => 0}.
  def test_a_hash_key_that_reads_as_a_literal_says_key
    assert_equal %w[test_1_returns_key_nil_0 test_2_returns_key_nil_1],
                 support.test_names([pin({ "NIL" => 0 }, [1]), pin({ "NIL" => 1 }, [2])])
  end

  # A Set has a literal, so both formats pin its members.
  def test_a_set_is_pinned_by_its_members
    assert_equal "returns Set[1, 2]", support.outcomes([pin(Set[1, 2])]).values.first
    assert_equal "test_1_returns_set_1_2", support.test_names([pin(Set[1, 2])]).first
    assert_equal "test_1_returns_empty_set", support.test_names([pin(Set[])]).first
    assert_equal "Set[1, \"a\"]", support.ruby_literal(Set[1, "a"])
  end

  # A number too long for a name keeps its leading digits and its size.
  def test_a_long_integer_keeps_its_fact_in_the_name
    big = 1234567890123456789012345678901234567890123456789
    names = support.test_names([pin({ "total" => big }, [{ "n" => big }]), pin({ "total" => big - 1 }, [{ "n" => big - 1 }])])
    names.each { |name| assert_match(/\Atest_n_123e46_returns_total_123e46_\h{6}\z/, name) }
    assert_equal "test_neg123e46_returns_ok", support.test_names([pin(:ok, [-big])]).first
  end

  # An input whose collection holds Hashes where a sibling's holds Arrays
  # has the key: it is named by its own leaves, and a missing key once.
  def test_a_key_that_holds_another_shape_is_not_none
    inputs = [[{ "groups" => [[1], [2]] }], [{ "groups" => [{ "id" => 1 }, { "id" => 2 }] }]]
    names = support.test_names(inputs.map { |args| pin(:ok, args) })
    assert_equal %w[test_groups_1_and_groups_2_and_id_none_returns_ok test_id_1_and_id_2_returns_ok], names

    inputs = [[{ "groups" => [[1]] }], [{ "groups" => { "id" => 1 } }]]
    names = support.test_names(inputs.map { |args| pin(:ok, args) })
    assert_equal %w[test_groups_1_and_id_none_returns_ok test_id_1_returns_ok], names
  end

  # An item missing from an Array of positional arguments is "none", even
  # when another argument holds a Hash at the same depth.
  def test_a_missing_item_of_an_argument_says_none_beside_a_hash_argument
    inputs = [[[1, [2]]], [[3], { "c" => { "d" => 3 } }]].map { |args| Branchout::Input.new(args: args) }
    words = support.differing_words(inputs).map { |list| list.map { |word| word.is_a?(support::Key) ? "#{word.text}:" : word } }
    assert_equal [%w[1 2 d: none], %w[3 none d: 3]], words
  end
end

class BlockInputTest < Minitest::Test
  # Two inputs that differ only in their block are told apart by it.
  def test_an_rspec_example_names_the_block_that_tells_it_apart
    target = Struct.new(:singleton, :const_name, :method_name, :entry, :display_path, :path, :parameters, :positional)
                   .new(true, "Box", :put, "Box.put", "lib/x.rb", File.join(EmitterTest::ROOT, "lib/x.rb"), [], [Struct.new(:name).new(:x)])
    pins = ["{ |n| n > 2 }", "{ |n| n > 9 }"].each_with_index.map do |block, index|
      input = Branchout::Input.new(args: [1], block: Branchout::Code.block(block))
      Branchout::Engine::Pin.new(input: input, value: index, error: nil, covers: [], thawed: false)
    end
    result = Branchout::Engine::Result.new(pins: pins, requires: [], load_paths: [], private_calls: [])
    source = Branchout::Emitters.render("rspec", result, target, File.join(EmitterTest::ROOT, "spec/x_spec.rb"))
    assert_includes source, "    it \"returns 0 when block is { |n| n > 2 }\" do\n      expect(described_class.put(1) { |n| n > 2 }).to eq(0)\n"
    assert_includes source, "    it \"returns 1 when block is { |n| n > 9 }\" do\n"
  end
end

class RenderTest < Minitest::Test
  def box_all
    Struct.new(:singleton, :const_name, :method_name, :entry, :display_path, :path, :parameters, :positional)
          .new(true, "Box", :all, "Box.all", "lib/x.rb", File.join(EmitterTest::ROOT, "lib/x.rb"), [], [])
  end

  # An entry with no arguments has no input words, so its name is the
  # outcome alone. An Array of objects with no literal is described by
  # its size in both formats.
  def test_an_array_of_objects_from_no_arguments
    pin = Branchout::Engine::Pin.new(input: Branchout::Input.new(args: []), value: [Object.new, Object.new], error: nil, covers: [], thawed: false)
    result = Branchout::Engine::Result.new(pins: [pin], requires: [], load_paths: [], private_calls: [])
    assert_includes Branchout::Emitters.render("minitest", result, box_all, File.join(EmitterTest::ROOT, "test/x_test.rb")),
                    "  def test_returns_array_of_2\n    value = Box.all\n    assert_kind_of Object, value[0]\n    assert_kind_of Object, value[1]\n" \
                    "    assert_equal([value[0], value[1]], value)\n"
    assert_includes Branchout::Emitters.render("rspec", result, box_all, File.join(EmitterTest::ROOT, "spec/x_spec.rb")),
                    "    it \"returns an Array of 2\" do\n"
  end

  # A Hash in an Array is matched key by key, an object in it by its class.
  def test_a_hash_with_an_object_in_an_array_is_matched_by_shape
    pin = Branchout::Engine::Pin.new(input: Branchout::Input.new(args: []), value: [{ id: 1, box: Object.new }], error: nil, covers: [], thawed: false)
    result = Branchout::Engine::Result.new(pins: [pin], requires: [], load_paths: [], private_calls: [])
    assert_includes Branchout::Emitters.render("rspec", result, box_all, File.join(EmitterTest::ROOT, "spec/x_spec.rb")),
                    "expect(all).to match([{ id: 1, box: a_kind_of(Object) }])\n"
  end

  # A receiver the input's Ruby builds is written as that Ruby, under the
  # name the input's arguments read it by.
  def test_a_built_receiver_is_written_as_its_ruby
    target = Struct.new(:singleton, :const_name, :method_name, :entry, :display_path, :path, :parameters, :positional)
                   .new(false, "Loan", :approve, "Loan#approve", "app/models/loan.rb", File.join(EmitterTest::ROOT, "app/models/loan.rb"), [], [])
    input = Branchout::Input.new(args: [], receiver: Branchout::Code.parse("create(:loan)"))
    result = Branchout::Engine::Result.new(pins: [Branchout::Engine::Pin.new(input: input, value: :ok, error: nil, covers: [], thawed: false)],
                                           requires: [], load_paths: [], private_calls: [])
    minitest = Branchout::Emitters.render("minitest", result, target, File.join(EmitterTest::ROOT, "test/x_test.rb"))
    assert_includes minitest, "    loan = create(:loan)\n    assert_equal :ok, loan.approve\n"
    rspec = Branchout::Emitters.render("rspec", result, target, File.join(EmitterTest::ROOT, "spec/x_spec.rb"))
    assert_includes rspec, "    let(:loan) { create(:loan) }\n"
  end
end

class NameEdgeTest < Minitest::Test
  def support = Branchout::Emitters::Support

  def test_project_root_ignores_an_empty_git_directory_but_keeps_worktrees
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "Gemfile"), "")
      child = File.join(dir, "child")
      git = File.join(child, ".git")
      FileUtils.mkdir_p(git)
      assert_equal dir, support.project_root(child)
      File.write(File.join(git, "HEAD"), "ref: refs/heads/main\n")
      assert_equal child, support.project_root(child)
      worktree = File.join(dir, "worktree")
      Dir.mkdir(worktree)
      File.write(File.join(worktree, ".git"), "gitdir: ../child/.git/worktrees/worktree\n")
      assert_equal worktree, support.project_root(worktree)
    end
  end

  def pin(value, args: [1], block: nil)
    input = Branchout::Input.new(args: args, block: block && Branchout::Code.block(block))
    Branchout::Engine::Pin.new(input: input, value: value, error: nil, covers: [], thawed: false)
  end

  def test_unnamed_requires_are_the_files_no_directory_holds
    assert_equal ["/w/app/cart.rb"], support.unnamed_requires(["/w/lib/shop.rb"], "/w/app/cart.rb")
    assert_empty support.unnamed_requires(["/w/lib/shop.rb"], "/w/app/cart.rb", load_paths: ["/w/app"])
    assert_empty support.unnamed_requires([], "/w/app/cart.rb")
  end

  def test_a_missing_key_says_none_once_and_other_words_stay
    key = support::Key.new("a")
    assert_equal [key, "none", "1"], support.without_repeated_none([key, "none", "1", key, "none"])
    assert_equal %w[1 none 1 none], support.without_repeated_none(%w[1 none 1 none])
    assert_equal ["x", key], support.without_repeated_none(["x", key])
  end

  # An item of an Array has no key to say "none" after, so an input that
  # holds a Hash where a sibling's Array has items is named by the Hash,
  # and the missing items of a shorter Array say "none" once.
  def test_a_missing_array_item_is_not_a_run_of_none
    inputs = [[["ok", [1, 2]]], [["ok", { "id" => 1, "name" => "x" }]], [[{ "a" => 1 }, { "b" => 2 }]]]
    names = support.test_names(inputs.map { |args| pin(:ok, args: args) })
    assert_equal %w[test_ok_1_2_id_none_and_name_none_and_b_none_returns_ok test_ok_id_1_and_name_x_and_b_none_returns_ok
                    test_id_none_and_name_none_and_a_1_and_b_2_returns_ok], names
    assert_equal %w[1 none], support.without_repeated_none(%w[1 none none none])
  end

  # A leaf whose value is nil or false is a leaf too.
  def test_siblings_that_differ_by_a_nil_leaf_are_named
    names = support.test_names([[{ "a" => nil }], [{ "b" => nil }]].map { |args| pin(:ok, args: args) })
    assert_equal %w[test_a_nil_and_b_none_returns_ok test_a_none_and_b_nil_returns_ok], names
  end

  def test_a_block_and_an_empty_collection_beside_a_scalar_are_named
    assert_equal "test_1_with_block_returns_1", support.test_names([pin(1, block: "{ |a| a }")]).first
    assert_equal "test_1_returns_array_ok_empty_hash", support.test_names([pin([:ok, {}])]).first
  end

  def test_siblings_that_differ_in_their_block_are_named_by_it
    names = support.test_names([pin(1, block: "{ |n| n > 2 }"), pin(1, block: "{ |n| n > 9 }")])
    assert_equal %w[test_n_2_returns_1 test_n_9_returns_1], names
  end

  # An input names the receiver its Ruby builds, so inputs that differ
  # only in it get names of their own. Two long receivers whose names
  # would be cut to the same text are named from where their source parts.
  def test_siblings_that_differ_in_a_built_receiver_are_named_by_it
    pins = ["create(:loan)", "create(:loan, :approved)"].map do |source|
      input = Branchout::Input.new(args: [1], receiver: Branchout::Code.parse(source))
      Branchout::Engine::Pin.new(input: input, value: :ok, error: nil, covers: [], thawed: false)
    end
    assert_equal %w[test_1_receiver_create_loan_returns_ok test_1_receiver_create_loan_approved_returns_ok], support.test_names(pins)
    long = [100, 200].map do |limit|
      input = Branchout::Input.new(args: [1], receiver: Branchout::Code.parse("build(:loan, amount: 500, borrower: create(:borrower, limit: #{limit}))"))
      Branchout::Engine::Pin.new(input: input, value: :ok, error: nil, covers: [], thawed: false)
    end
    assert_equal %w[test_limit_100_returns_ok test_limit_200_returns_ok], support.test_names(long)
  end

  def test_a_number_of_fifteen_digits_is_named_whole
    assert_equal "100000000000000", support.number_word(10**14)
    assert_equal "100e13", support.number_word(10**15)
  end

  # Every String an input passes is written from the test file when it
  # names a path under the test's project, in a Hash, an Array, new, or a
  # setup call too. One that File.expand_path would not give back as
  # written stays a literal.
  def test_paths_under_the_project_are_written_from_the_test_file
    Dir.mktmpdir do |dir|
      root = File.realpath(dir)
      File.write(File.join(root, "Gemfile"), "")
      at = ->(path) { File.join(root, path) }
      input = Branchout::Input.new(
        args: [at.("a.csv"), [at.("lib/b.rb")], { "c" => at.("c") }, "#{at.("d")}/", root, "#{root}x/e", "f", "~0", at.("spec/~x")],
        kwargs: { "g" => at.("g") }, receiver: Branchout::Input.new(args: [at.("h")]),
        setup: [Branchout::Input::SetupCall.new("i", Branchout::Input.new(args: [at.("i")]))]
      )
      written = Branchout::Emitters::Support.project_paths(input, at.("spec/x_spec.rb"))
      expand = ->(path) { "File.expand_path(#{path.inspect}, __dir__)" }
      assert_equal [expand.("../a.csv"), "[#{expand.("../lib/b.rb")}]", "{ \"c\" => #{expand.("../c")} }", "#{at.("d")}/".inspect,
                    root.inspect, "#{root}x/e".inspect, "f".inspect, "~0".inspect, expand.("./~x"), "g: #{expand.("../g")}"].join(", "),
                   Branchout::Emitters::Support.argument_list(written)
      assert_equal expand.("../h"), Branchout::Emitters::Support.argument_list(written.receiver)
      assert_equal expand.("../i"), Branchout::Emitters::Support.argument_list(written.setup.first.arguments)
      assert_equal ["a.csv", "lib/b.rb"], [written.args[0], written.args[1][0]].map(&:to_s)
      assert_same input, Branchout::Emitters::Support.project_paths(input, "/x_spec.rb")
    end
  end

  # Only an absolute path under the temporary or the home directory is
  # this machine's alone, whether it exists or not.
  def test_machine_paths_are_paths_under_tmp_or_home
    Dir.mktmpdir do |dir|
      file = File.join(dir, "a.csv")
      File.write(file, "")
      project = Branchout::ProjectPath.new("b.csv", "../b.csv")
      input = Branchout::Input.new(args: [file, [file], { "k" => file }, File.join(dir, "none.csv"), "/dev/null", Dir.tmpdir, project, "a.csv", false, nil],
                                   receiver: Branchout::Input.new(args: [], kwargs: { "k" => "#{file}" }),
                                   setup: [Branchout::Input::SetupCall.new("s", Branchout::Input.new(args: [dir]))])
      assert_equal [file, file, file, File.join(dir, "none.csv"), file, dir], Branchout::Emitters::Support.machine_paths(input)
      pin = Branchout::Engine::Pin.new(input: Branchout::Input.new(args: [file]), value: 1, error: nil, covers: [], thawed: false)
      result = Branchout::Engine::Result.new(pins: [pin, pin], requires: [], load_paths: [], private_calls: [])
      target = Struct.new(:singleton, :const_name, :method_name, :entry, :display_path, :path, :parameters, :positional)
                     .new(true, "Box", :put, "Box.put", "lib/x.rb", File.join(dir, "lib/x.rb"), [], [Struct.new(:name).new(:x)])
      warnings = Branchout::Emitters.write("minitest", result, target, File.join(dir, "out/x_test.rb"))
      assert_equal ["branchout: the emitted test passes #{file}, a file of this machine outside the test's project, so the test " \
                    "passes only here. Put the file under the project, and the test names it from its own directory."], warnings
      assert_includes File.read(File.join(dir, "out/x_test.rb")), "Box.put(#{file.inspect})"
    end
  end
end

class ProjectValueTest < Minitest::Test
  Target = Struct.new(:singleton, :const_name, :method_name, :entry, :display_path, :path, :parameters, :positional)

  def target(dir)
    Target.new(true, "Box", :put, "Box.put", "lib/x.rb", File.join(dir, "lib/x.rb"), [], [Struct.new(:name).new(:x)])
  end

  def pin(value, error = nil)
    Branchout::Engine::Pin.new(input: Branchout::Input.new(args: [1]), value: value, error: error, covers: [], thawed: false)
  end

  def result(*pins) = Branchout::Engine::Result.new(pins: pins, requires: [], load_paths: [], private_calls: [])

  # A path inside a longer text keeps the rest of the text in the test's
  # name, and an error message with no exact form is written the same way.
  def test_a_text_that_holds_a_project_path_names_the_root_from_the_test
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "Gemfile"), "")
      error = Branchout::Runner::ExceptionInfo.new(class_name: "IOError", message: "lost #{dir}/data/a.csv", stable_message: true)
      source = Branchout::Emitters.render("minitest", result(pin("saved #{dir}/out/b.csv"), pin(2, error)), target(dir),
                                          File.join(dir, "test/x_test.rb"))
      root = '#{File.expand_path("..", __dir__)}'
      assert_includes source, %(  def test_1_returns_saved_out_b_csv\n)
      assert_includes source, %(assert_equal "saved #{root}/out/b.csv", Box.put(1))
      assert_includes source, %(assert_equal "lost #{root}/data/a.csv", error.message)
      refute_includes source, dir
    end
  end

  def test_a_message_with_no_exact_form_that_holds_a_machine_path_is_named
    Dir.mktmpdir do |dir|
      project = File.join(dir, "app")
      FileUtils.mkdir_p(project)
      File.write(File.join(project, "Gemfile"), "")
      error = Branchout::Runner::ExceptionInfo.new(class_name: "IOError", message: "lost #{dir}/a.csv", stable_message: true)
      warnings = Branchout::Emitters.write("minitest", result(pin(2, error)), target(project), File.join(project, "test/x_test.rb"))
      assert_equal ["branchout: the emitted test pins #{dir}/a.csv, a path of this machine outside the test's project, in a returned " \
                    "value, an error message, or what an after read, so the test passes only here. Give Box.put a path under the project."], warnings
    end
  end

  # With no Gemfile, gemspec, or .git above the test, nothing is a project
  # path, so an absolute path stays as written.
  def test_a_test_outside_any_project_keeps_absolute_values
    Dir.mktmpdir do |dir|
      source = Branchout::Emitters.render("minitest", result(pin("/srv/out/b.csv")), target(dir), File.join(dir, "test/x_test.rb"))
      assert_includes source, %(assert_equal "/srv/out/b.csv", Box.put(1))
    end
  end

  def after_pin(read)
    input = Branchout::Input.new(args: [1], after: Branchout::Code.parse("Box.last"))
    Branchout::Engine::Pin.new(input: input, value: 2, covers: [], thawed: false, observed: Branchout::Runner::Observation.new(value: read))
  end

  # What an after read is pinned as a returned value is: a path under the
  # project is written from the test, and one of this machine outside it is
  # named on stderr.
  def test_what_an_after_read_is_written_from_the_test_or_named
    Dir.mktmpdir do |dir|
      project = File.join(dir, "app")
      FileUtils.mkdir_p(project)
      File.write(File.join(project, "Gemfile"), "")
      source = Branchout::Emitters.render("minitest", result(after_pin("#{project}/out/b.csv")), target(project), File.join(project, "test/x_test.rb"))
      assert_includes source, %(    assert_equal 2, Box.put(1)\n    assert_equal File.expand_path("../out/b.csv", __dir__), Box.last\n)
      refute_includes source, dir

      warnings = Branchout::Emitters.write("minitest", result(after_pin("lost #{dir}/a.csv")), target(project), File.join(project, "test/x_test.rb"))
      assert_equal ["branchout: the emitted test pins #{dir}/a.csv, a path of this machine outside the test's project, in a returned " \
                    "value, an error message, or what an after read, so the test passes only here. Give Box.put a path under the project."], warnings
    end
  end
end
