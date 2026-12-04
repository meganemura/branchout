# frozen_string_literal: true
# rbs_inline: enabled

require "fileutils"

module Branchout
  module CLI
    HELP = <<~TEXT #: String
      branchout #{VERSION}

      Usage:
        branchout explore TARGET ENTRY [options]
        branchout baselines TARGET ENTRY [options]

      ENTRY is Const.method or Const#method. --entry ENTRY is accepted too.

      The tool does not call an LLM. It executes the inputs you pass, plus
      optional literal mutation and seeded random samples, and prints the
      branch arms that are still uncovered.

      Options:
        --inputs PATH       JSON file of candidate inputs
        --require PATH      load PATH, or a feature on -I or the load path, before TARGET (repeatable)
        -I DIR              put DIR on the load path (repeatable)
        --seed N            RNG seed (default 0)
        --random N          random samples (default 16)
        --mutate-cap N      literal-mutation budget (default 256)
        --strategy LIST     comma list: inputs,mutate,random (default all)
        --timeout SEC       per-input timeout (default 1)
        --verbose           print the run settings and every arm in the text report
        --json              print JSON on stdout instead of text
        --json-out PATH     write JSON to a file
        --md-out PATH       write the text report as Markdown
        --emit-tests PATH   write characterization tests (explore only)
        --format NAME       minitest or rspec (default minitest; _spec.rb infers rspec)
        --pin-keys LIST     comma list of keys: a returned Hash pins only these keys
        --require-by-name   emitted tests require the --require files and the target
                            through the load path, named from the first -I directory or
                            --require file's directory that holds each (with neither, the
                            nearest lib directory above the target); a file none holds is
                            required by path, and the test and stderr say so; on by
                            default for a test under a .jitcatch directory
        --help
        --version

      Exit status: 0 when the command finished, whatever the report holds;
      1 for a usage or input error, printed as "branchout: ..." on stderr.
    TEXT

    # @rbs!
    #   type options = {
    #     seed: Integer, random: Integer, mutate_cap: Integer, timeout: Integer | Float,
    #     strategies: Array[String], json: bool, verbose: bool, inputs: String?, entry: String?,
    #     json_out: String?, md_out: String?, emit_tests: String?, format: String?,
    #     require_by_name: bool, pin_keys: Array[String], requires: Array[String],
    #     load_paths: Array[String], ?after: Code?
    #   }

    module_function

    # The exit status.
    #: (Array[String]) -> Integer
    def start(argv)
      run(argv)
    rescue Error => e
      $stderr.puts "branchout: #{e.message}"
      1
    end

    #: (Array[String]) -> Integer
    def run(argv)
      args = argv.map(&:dup)
      if args.empty? || args == ["--help"] || args == ["-h"]
        puts HELP
        return 0
      end
      if args == ["--version"] || args == ["-v"]
        puts "branchout #{VERSION}"
        return 0
      end

      command = args.shift
      raise Error, "unknown command #{command.inspect}" unless %w[explore baselines].include?(command)

      opts = {
        seed: 0,
        random: 16,
        mutate_cap: 256,
        timeout: 1,
        strategies: Engine::STRATEGY_ORDER.dup,
        json: false,
        verbose: false,
        inputs: nil,
        entry: nil,
        json_out: nil,
        md_out: nil,
        emit_tests: nil,
        format: nil,
        require_by_name: false,
        pin_keys: [],
        requires: [],
        load_paths: []
      } #: options
      positionals = [] #: Array[String]
      until args.empty?
        arg = args.shift
        case arg
        when "--inputs" then opts[:inputs] = take(args, arg)
        when "--require" then opts[:requires] << take(args, arg)
        when "-I" then opts[:load_paths] << take(args, arg)
        # The pattern matched, so its group holds a String.
        when /\A-I(.+)/ then opts[:load_paths] << Regexp.last_match(1).to_s
        when "--seed" then opts[:seed] = parse_int(take(args, arg), "seed")
        when "--random" then opts[:random] = parse_int(take(args, arg), "random")
        when "--mutate-cap" then opts[:mutate_cap] = parse_int(take(args, arg), "mutate-cap")
        when "--timeout" then opts[:timeout] = parse_timeout(take(args, arg))
        when "--strategy" then opts[:strategies] = parse_strategies(take(args, arg))
        when "--entry" then opts[:entry] = take(args, arg)
        when "--json" then opts[:json] = true
        when "--verbose" then opts[:verbose] = true
        when "--json-out" then opts[:json_out] = take(args, arg)
        when "--md-out" then opts[:md_out] = take(args, arg)
        when "--emit-tests" then opts[:emit_tests] = take(args, arg)
        when "--format" then opts[:format] = take(args, arg)
        when "--require-by-name" then opts[:require_by_name] = true
        when "--pin-keys" then opts[:pin_keys] = parse_keys(take(args, arg))
        when "--help", "-h"
          puts HELP
          return 0
        else
          raise Error, "unknown option #{arg}" if arg.start_with?("-")

          positionals << arg
        end
      end

      target = positionals.shift
      entry = opts[:entry] || positionals.shift
      raise Error, "missing TARGET" unless target
      raise Error, "missing ENTRY" unless entry
      raise Error, "unexpected arguments: #{positionals.join(" ")}" unless positionals.empty?
      raise Error, "seed must be >= 0" if opts[:seed].negative?
      raise Error, "random count must be >= 0" if opts[:random].negative?
      raise Error, "mutate-cap must be >= 0" if opts[:mutate_cap].negative?
      if opts[:emit_tests] && command != "explore"
        raise Error, "--emit-tests is only valid with explore"
      end
      raise Error, "--verbose is only valid with explore" if opts[:verbose] && command != "explore"
      if opts[:verbose] && opts[:json]
        raise Error, "--verbose is only valid with the text report; --json holds every arm and the run settings"
      end
      if opts[:require_by_name]
        raise Error, "--require-by-name requires --emit-tests" unless opts[:emit_tests]
      end
      raise Error, "--pin-keys requires --emit-tests" if !opts[:pin_keys].empty? && !opts[:emit_tests]
      if opts[:format] && !opts[:emit_tests]
        raise Error, "--format requires --emit-tests"
      end
      emit_tests = opts[:emit_tests]
      if emit_tests
        opts[:format] = Emitters.resolve(opts[:format], emit_tests)
        # jitcatch copies a test under .jitcatch/ to the root of each
        # checkout, and its rerun line loads the test where it was written.
        # A require_relative names a different file from each place.
        opts[:require_by_name] ||= File.expand_path(emit_tests).split("/").include?(".jitcatch")
      end

      user_inputs = [] #: Array[Input]
      type_overrides = nil #: Array[String]?
      if opts[:inputs]
        user_inputs, type_overrides, opts[:after] = InputFile.load(opts[:inputs])
        InputFile.quoted_strings(user_inputs).each { |line| $stderr.puts "branchout: #{line}" }
      end

      case command
      when "explore"
        result = Engine.explore(
          target: target,
          entry: entry,
          user_inputs: user_inputs,
          type_overrides: type_overrides,
          seed: opts[:seed],
          strategies: opts[:strategies],
          random: opts[:random],
          mutate_cap: opts[:mutate_cap],
          timeout: opts[:timeout],
          requires: opts[:requires],
          load_paths: opts[:load_paths],
          after: opts[:after]
        )
        if result.repeated_inputs.positive?
          $stderr.puts "branchout: #{result.repeated_inputs} of #{user_inputs.length} inputs repeat an earlier input, " \
                       "so they did not run again."
        end
        if result.covered.empty? && result.frontier.empty? && !result.operators.empty?
          $stderr.puts "branchout: #{entry} and the methods it calls in #{result.target} have no arm that branch coverage counts, " \
                       "but it branches at the operators OPERATORS lists, and coverage does not see which side of " \
                       "||, &&, ||=, or &&= ran. Give inputs that make each left side truthy and falsy. " \
                       "--emit-tests still pins the return value or error of each input."
        elsif result.covered.empty? && result.frontier.empty? && !Array(result.memos).empty?
          memos = result.memos.map { |found| "`#{found.text}` at #{found.loc}" }
          $stderr.puts "branchout: #{entry} and the methods it calls in #{result.target} have no arm that branch coverage counts, " \
                       "and their only #{memos.one? ? "branch is the memo" : "branches are the memos"} #{memos.join(", ")}. " \
                       "#{memos.one? ? "Its cached side runs" : "The cached side of each runs"} only on a second call on the same object, " \
                       "which no input makes. Explore the methods #{memos.one? ? "its right side calls" : "their right sides call"} " \
                       "(NOT COUNTED lists those in other files), and test #{memos.one? ? "the memo" : "each memo"} by hand: call the method twice on one object and check that the second call returns " \
                       "the first value without running the right side again. " \
                       "--emit-tests still pins the return value or error of each input."
        elsif result.covered.empty? && result.frontier.empty?
          $stderr.puts "branchout: #{entry} and the methods it calls in #{result.target} have no branches. " \
                       "Only a bare call, a self. call, and a call on new are followed; target the method that branches. " \
                       "--emit-tests still pins the return value or error of each input."
        end
        Array(result.defined_memos).each do |found|
          $stderr.puts "branchout: `#{found.text}` at #{found.loc} is a memo. Its cached arm runs only on a second call on the same object, " \
                       "and returns what the first call stored, so the value an input that covers it pins is the same with the memo or without it. " \
                       "Test the memo by hand: call the method twice on one object and check that the second call does not compute the value again, " \
                       "such as with a counter in what it calls."
        end
        write_optional(opts[:json_out], Report.json(result, pin_keys: opts[:pin_keys]))
        write_optional(opts[:md_out], Report.markdown(result))
        if opts[:emit_tests]
          parsed = Target.parse(target, entry, type_overrides: type_overrides)
          format = Emitters.resolve(opts[:format], opts[:emit_tests])
          warnings = Emitters.write(format, result, parsed, opts[:emit_tests], require_by_name: opts[:require_by_name],
                                                                                pin_keys: opts[:pin_keys])
          warnings.each { |line| $stderr.puts line }
          warn_unnamed(result, target, opts[:emit_tests]) if opts[:require_by_name]
        end
        $stdout.write(opts[:json] ? Report.json(result, pin_keys: opts[:pin_keys]) : Report.text(result, tests: opts[:emit_tests], verbose: opts[:verbose], pin_keys: opts[:pin_keys]))
      when "baselines"
        info = {
          target: Target.display_path(File.expand_path(target)),
          entry: entry,
          seed: opts[:seed],
          random: opts[:random],
          mutate_cap: opts[:mutate_cap],
          timeout: opts[:timeout]
        } #: Report::baselines_info
        rows = [
          ["random", run_strategy(target, entry, user_inputs, type_overrides, opts, ["random"])],
          ["mutate", run_strategy(target, entry, user_inputs, type_overrides, opts, ["mutate"])],
          ["agent", run_strategy(target, entry, user_inputs, type_overrides, opts, ["inputs"])]
        ] #: Array[[String, Engine::Result]]
        stdout = opts[:json] ? Report.baselines_json(info, rows) : Report.baselines_text(info, rows)
        $stdout.write(stdout)
        write_optional(opts[:json_out], Report.baselines_json(info, rows))
        write_optional(opts[:md_out], Report.baselines_markdown(info, rows))
      end
      0
    end

    #: (String, String, Array[Input], Array[String]?, options, Array[String]) -> Engine::Result
    def run_strategy(target, entry, user_inputs, type_overrides, opts, strategies)
      Engine.explore(
        target: target,
        entry: entry,
        user_inputs: user_inputs,
        type_overrides: type_overrides,
        seed: opts[:seed],
        strategies: strategies,
        random: opts[:random],
        mutate_cap: opts[:mutate_cap],
        timeout: opts[:timeout],
        command: "baselines",
        requires: opts[:requires],
        load_paths: opts[:load_paths],
        after: opts[:after]
      )
    end

    # A file outside the test's project has had its warning from
    # Emitters.write already.
    #: (Engine::Result, String, String) -> void
    def warn_unnamed(result, target, destination)
      required = (target unless result.target_required)
      unnamed = Emitters::Support.unnamed_requires(result.requires, required, load_paths: result.load_paths).map { |path| File.expand_path(path) } -
                Emitters::Support.required_outside_project(result.requires, required, destination)
      unnamed.each do |path|
        $stderr.puts "branchout: #{Target.display_path(path)} is under no -I or --require directory, so the emitted test requires it by path. " \
                     "Pass -I with a directory that holds it to require it by name."
      end
    end

    #: (String?, String) -> void
    def write_optional(path, content)
      return unless path

      FileUtils.mkdir_p(File.dirname(File.expand_path(path)))
      File.write(path, content)
    end

    #: (Array[String], String) -> String
    def take(args, flag)
      value = args.shift
      raise Error, "#{flag} needs a value" unless value

      value
    end

    #: (String, String) -> Integer
    def parse_int(text, label)
      Integer(text)
    rescue ArgumentError
      raise Error, "#{label} must be an integer"
    end

    #: (String) -> (Integer | Float)
    def parse_timeout(text)
      value = Float(text)
      raise Error, "timeout must be > 0" unless value.positive?

      value == value.to_i ? value.to_i : value
    rescue ArgumentError
      raise Error, "timeout must be a number"
    end

    #: (String) -> Array[String]
    def parse_keys(text)
      keys = text.split(",").map(&:strip).reject(&:empty?)
      raise Error, "--pin-keys list is empty" if keys.empty?

      keys
    end

    #: (String) -> Array[String]
    def parse_strategies(text)
      names = text.split(",").map(&:strip).reject(&:empty?)
      unknown = names - Engine::STRATEGY_ORDER
      raise Error, "unknown strategy #{unknown.join(", ")}" unless unknown.empty?
      raise Error, "strategy list is empty" if names.empty?

      Engine::STRATEGY_ORDER.select { |name| names.include?(name) }
    end
  end
end
