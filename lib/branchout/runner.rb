# frozen_string_literal: true
# rbs_inline: enabled

require "rbconfig"
require_relative "coverage_session"

module Branchout
  # Loads the target under Coverage and runs one input at a time.
  # Branch counters are cleared between calls. Load-time execution is discarded.
  class Runner
    # A branch or an arm of Coverage's branch result is
    # [type, id, first line, first column, last line, last column].
    # @rbs!
    #   type branch_key = [Symbol, Integer, Integer, Integer, Integer, Integer]
    #   type branches = Hash[branch_key, Hash[branch_key, Integer]]
    #   type varying = :whole | Array[String] | nil
    #   # The part of Coverage's result for one file that CoverageSession
    #   # measures, which Coverage's own signature does not say.
    #   type file_coverage = { lines: Array[Integer?], branches: branches }

    # +thawed+ is true when the input ran with unfrozen Strings, because
    # with frozen ones, as literals in an emitted test are, it raised
    # FrozenError.
    # +varying+ is nil when a second run gave the same value, :whole when
    # the value differed as a whole, or the keys of a returned Hash whose
    # values differed.
    # +observed+ is the Observation of what the input's after read, or nil.
    # +timed_out+ is true when explore's own timeout stopped the call, which
    # then has no value, no error, and no arm an emitted test could take.
    Execution = Struct.new(
      :input, #: Input
      :value, #: untyped
      :error, #: ExceptionInfo?
      :lines, #: Array[Integer?]
      :branches, #: branches
      :path_ids, #: Array[String]?
      :origin, #: Symbol?
      :thawed, #: bool
      :varying, #: varying
      :observed, #: Observation?
      :timed_out, #: bool
      keyword_init: true
    )
    # What an input's after read once the call returned or raised. +varying+
    # is as Execution's is for the returned value.
    Observation = Struct.new(
      :value, #: untyped
      :varying, #: varying
      keyword_init: true
    )
    # +name+ is the missing name of a NameError, which is stable where its
    # message is not: Ruby 3.4 reworded both NameError and NoMethodError.
    # +message+ has its line breaks folded for reports; a test pins
    # +exact_message+, the message as raised, when that is stable.
    # +message_pattern+ is the source of a Regexp for a message that quotes
    # a backtrace frame: Ruby 3.4 labels a frame 'Box.run' where 3.3 wrote
    # `run', so the pattern keeps the rest and accepts either label. It
    # accepts any file descriptor (fd:\d+) where the message names one.
    ExceptionInfo = Struct.new(
      :class_name, #: String
      :message, #: String
      :loc, #: String?
      :stable_message, #: bool
      :name, #: Symbol?
      :exact_message, #: String?
      :message_pattern, #: String?
      keyword_init: true
    )
    # What explore's own timeout raises in the call. It is not a
    # Timeout::Error, so it is told from one the method raises itself, such
    # as Net::ReadTimeout, and not a StandardError, so a bare rescue in the
    # method does not swallow it.
    class TimedOut < Exception; end # rubocop:disable Lint/InheritException

    # Where a value reaches an Array, a Hash, a Set, a Struct, or a Data it
    # is already inside, such as an Array appended to itself or a node
    # whose parent is itself. It stands for that object as a part with no
    # literal does, by its class, since a walk of the value would not end.
    class Cycle
      attr_reader :of #: Class

      #: (Class) -> void
      def initialize(of)
        @of = of
      end
    end

    # +arms+ is nil when the callee's file holds no coverage to count from.
    Callee = Struct.new(
      :name, #: String
      :loc, #: String
      :arms, #: Integer?
      keyword_init: true
    )

    # +private_calls+ names the entry and new when they are private or
    # protected, so a test has to call them through send.
    # +const_expression+ names the target class as a test can write it:
    # a private constant has to be reached through const_get.
    # +target_required+ is true when a --require file already loads the
    # target, so a test needs no require of its own for it.
    # +not_counted+ lists the methods in other files that the counted code
    # calls on self, such as a parent class's helper. Their arms are not in
    # the report, so a check moved into one makes arms_total smaller.
    attr_reader :template #: file_coverage
    attr_reader :private_calls #: Array[Symbol]
    attr_reader :target_required #: bool
    attr_reader :const_expression #: String
    attr_reader :not_counted #: Array[Callee]

    # @rbs @target: Target
    # @rbs @timeout: Integer | Float | nil
    # @rbs @requires: Array[String]
    # @rbs @load_paths: Array[String]
    # @rbs @host: Host?
    # @rbs @rolled_back: bool
    # @rbs @observed: Observation?
    # @rbs @owner: Module
    # @rbs @const: Class
    # A Method for a class method, an UnboundMethod for an instance method.
    # @rbs @method: Method | UnboundMethod
    # @rbs @required_new: [String, Integer]?
    # @rbs @installed_dirs: Array[String]
    # @rbs @listed: Hash[String, Integer]

    # +requires+ are files the target needs loaded first, such as its
    # library's entry file. They load after coverage starts, so the target
    # is measured even when one of them requires it. Each one's directory
    # joins the end of the load path, after the gems, because a Rails app's
    # config/environment.rb sits beside config/puma.rb. Each +load_paths+
    # directory (-I) goes first, as ruby -I puts it.
    # +host+ is the test that runs explore from inside a suite, which loaded
    # the target and the requires already. +listed+ gives each input of the
    # inputs file its place there, which an error names it by.
    #: (Target, timeout: Integer | Float | nil, ?requires: Array[String], ?load_paths: Array[String], ?host: Host?, ?listed: Hash[String, Integer]) -> void
    def initialize(target, timeout:, requires: [], load_paths: [], host: nil, listed: {})
      @target = target
      @listed = listed
      @timeout = timeout
      @requires = requires
      @load_paths = load_paths
      @host = host
      @host ? attach : boot
    end

    # An input runs with frozen Strings, as an emitted test's literals are.
    # Only when that raises FrozenError and unfrozen Strings do not does
    # it keep the unfrozen run, which the emitted test then writes as +"".
    # In a suite, an around that did not run the input in ROLL_BACK, such as
    # RUN_ONLY, keeps what the first run wrote, which a second run would see
    # and no emitted test would, so there the FrozenError stays.
    #: (Input) -> Execution
    def execute(input)
      check_receiver(input)
      run = attempt(input, false)
      if run.error&.class_name == "FrozenError" && repeatable?
        thawed = attempt(input, true)
        run = thawed unless thawed.error&.class_name == "FrozenError"
      end
      compare_with_second_run(run) if repeatable?
      run
    end

    private

    # A second run starts from the rows the first saw only when the first
    # was rolled back.
    #: () -> bool
    def repeatable?
      !@host || @rolled_back
    end

    # A value made anew on each run, such as a generated id, a factory
    # sequence, or a SecureRandom token, would fail the emitted test on its
    # first run, so the input runs once more and what differs is not pinned.
    # An error whose message differs is pinned by its class alone.
    # An input that timed out is not run again: a second wait would double
    # the run and its error has no message to compare.
    #: (Execution) -> void
    def compare_with_second_run(run)
      return if run.timed_out

      again = attempt(run.input, run.thawed)
      run.observed.varying = again.observed ? Runner.differing(run.observed.value, again.observed.value) : :whole if run.observed
      first = run.error
      second = again.error
      if first && second&.class_name == first.class_name
        unless second&.message == first.message && second&.exact_message == first.exact_message
          run.error = first.dup.tap do |error|
            error.stable_message = false
            error.exact_message = nil
            error.message_pattern = nil
          end
        end
      elsif run.error || again.error
        run.varying = :whole
      else
        run.varying = Runner.differing(run.value, again.value)
      end
    end

    # nil when +first+ and +second+ would be pinned the same, the String
    # keys of a Hash whose values differ when only some do, else :whole.
    # A stable value with no literal, such as a Date or a record, is pinned
    # by its class, as same_pin? compares it.
    #: (untyped, untyped) -> varying
    def self.differing(first, second)
      return nil if same_pin?(first, second)
      return :whole unless first.is_a?(Hash) && second.is_a?(Hash) && first.keys == second.keys &&
                           first.keys.all? { |key| Emitters::Support.literal?(key) }

      keys = first.keys.reject { |key| same_pin?(first[key], second[key]) }
      keys.length == first.length ? :whole : keys.map(&:to_s)
    end

    class << self
      private

      # A literal is pinned by its value, anything else by its class and the
      # literals inside it.
      #: (untyped, untyped) -> bool
      def same_pin?(first, second)
        return first.eql?(second) if Emitters::Support.literal?(first) || Emitters::Support.literal?(second)
        return false unless first.class == second.class

        case first
        when Array then first.length == second.length && first.zip(second).all? { |a, b| same_pin?(a, b) }
        when Hash then first.keys == second.keys && first.all? { |key, item| same_pin?(item, second[key]) }
        when Struct, Data then same_pin?(first.to_h, second.to_h)
        else true
        end
      end
    end

    #: (Input, bool) -> Execution
    def attempt(input, thawed)
      @observed = nil
      host = @host
      value, error, timed_out = host ? refusing_lets(host, input) { outcome(input, thawed) } : outcome(input, thawed)
      counted = extract(Coverage.result(stop: false, clear: true))
      # A call that did not end took arms no emitted test can take, so it
      # counts none, as the table from loading, which holds every arm at 0.
      data = timed_out ? @template : counted
      observed = @observed
      observed.value = Runner.without_cycles(observed.value) if observed
      Execution.new(input: input, value: Runner.without_cycles(value), error: error, lines: data[:lines], branches: data[:branches],
                    thawed: thawed, observed: observed, timed_out: timed_out)
    end

    # +value+ as it is, or, when it holds itself, a copy with a Cycle at
    # each place it reaches an object it is already inside. The report and
    # the emitters walk a value into its parts, and none of those walks
    # would end on a cycle.
    #: (untyped) -> untyped
    def self.without_cycles(value)
      seen = {} #: Hash[untyped, bool]
      inside = {} #: Hash[untyped, bool]
      cyclic?(value, seen.compare_by_identity) ? acyclic(value, inside.compare_by_identity) : value
    end

    class << self
      private

      #: (untyped) -> bool
      def container?(value)
        value.is_a?(Array) || value.is_a?(Hash) || value.is_a?(Set) || value.is_a?(Struct) || value.is_a?(Data)
      end

      #: (untyped) -> Array[untyped]
      def parts(value)
        case value
        when Hash then value.values
        when Struct, Data then value.to_h.values
        else value.to_a
        end
      end

      # +inside+ holds the containers on the way from the top to +value+.
      #: (untyped, Hash[untyped, bool]) -> bool
      def cyclic?(value, inside)
        return false unless container?(value)
        return true if inside.key?(value)

        inside[value] = true
        found = parts(value).any? { |part| cyclic?(part, inside) }
        inside.delete(value)
        found
      end

      #: (untyped, Hash[untyped, bool]) -> untyped
      def acyclic(value, inside)
        return value unless container?(value)
        return Cycle.new(value.class) if inside.key?(value)

        inside[value] = true
        copy = ->(part) { acyclic(part, inside) }
        result = case value
          when Array then value.map(&copy)
          when Hash then value.transform_values(&copy)
          when Set then Set.new(value.map(&copy))
          when Data then value.with(**value.to_h.transform_values(&copy))
          else value.dup.tap { |dup| value.each_pair { |key, part| dup[key] = copy.(part) } }
        end
        inside.delete(value)
        result
      end
    end

    # [the value, the error the method raised, whether explore's timeout stopped it]
    #: (Input, bool) -> [untyped, ExceptionInfo?, bool]
    def outcome(input, thawed)
      [invoke(input, thawed), nil, false]
    rescue Error
      raise
    rescue TimedOut
      [nil, nil, true]
    rescue Exception => e # rubocop:disable Lint/RescueException
      [nil, ExceptionInfo.from(e, @target.display_path, @target.path), false]
    end

    # Only a run inside a suite, which has a host, refuses lets.
    #: [T] (Host, Input) { () -> T } -> T
    def refusing_lets(host, input, &call)
      read, made, result = host.lets_read_by(&call)
      return result if read.empty?

      savepoint = " A let an input reads first is made in that input's rolled-back savepoint and kept for the next input." unless made.empty?
      raise Error, "#{named(input)} reads #{read.map { |name| "let(:#{name})" }.join(", ")} " \
                   "of the exploring test, which the emitted test does not have.#{savepoint} Build it in the input's Ruby."
    end

    # A loader can add a whole boot log. The CLI shows its first line,
    # while input and after failures retain the full text on one line.
    #: (Exception, ?first_line: bool) -> String
    def diagnostic_message(error, first_line: false)
      raw = ExceptionInfo.message_of(error)
      text = first_line ? raw.lines.first.to_s.strip : ExceptionInfo.one_line(raw)
      text.empty? ? "(no message)" : text
    end

    #: () -> void
    def boot
      CoverageSession.install
      load_file = loader_refusing_another_branchout
      loaded_with_tool = target_loaded?
      loading = @target.path
      begin
        quietly do
          measure do
            @load_paths.reverse_each { |dir| $LOAD_PATH.unshift(dir) unless $LOAD_PATH.include?(dir) }
            @requires.each do |path|
              $LOAD_PATH.push(File.dirname(path)) unless $LOAD_PATH.include?(File.dirname(path))
              loading = path
              load_file.(path)
            end
            loading = @target.path
            loaded = target_loaded?
            @target_required = !loaded_with_tool && loaded
            # Loading the file again would define its classes a second
            # time, so an object built from the first ones is not one of them.
            load_file.(@target.path) unless loaded
          end
        end
      rescue Error
        raise
      rescue LoadError, SyntaxError => e
        raise Error, "failed to load #{Target.display_path(loading)}: #{e.message}"
      rescue NameError => e
        name = e.name.to_s
        hint = e.is_a?(NoMethodError) || name.empty? ? "" : " Pass the file that defines #{name} with --require."
        raise Error, "failed to load #{Target.display_path(loading)}: #{diagnostic_message(e, first_line: true)} (#{ExceptionInfo.class_name_of(e)}).#{hint}"
      rescue StandardError => e
        raised = e.backtrace_locations&.first
        path = raised&.path
        at = raised && path ? " at #{Target.display_path(path)}:#{raised.lineno}" : ""
        raise Error, "failed to load #{Target.display_path(loading)}: #{diagnostic_message(e, first_line: true)} (#{ExceptionInfo.class_name_of(e)}#{at})"
      end
      unless target_measured?
        raise Error, "#{@target.display_path} loaded before explore set up coverage, so Coverage has no arms for it, " \
                     "and loading it again would define its classes a second time."
      end
      resolve
      @not_counted = callees_in_other_files(Coverage.result(stop: false, clear: true))
      @template = extract(Coverage.peek_result)
    end

    # Loading the target again would run its class body twice, and a
    # Rails model declares validations and callbacks there, so the target
    # is measured only when it loaded after branchout/coverage.
    #: () -> void
    def attach
      unless Coverage.state == :suspended
        raise Error, "Coverage is #{Coverage.state}, so explore cannot measure #{@target.display_path}. " \
                     "Require \"branchout/coverage\" first in the test file that explores, before its helper."
      end
      unless Coverage.peek_result[File.expand_path(@target.path)]&.key?(:branches)
        raise Error, "#{@target.display_path} loaded before branchout/coverage, so Coverage has no arms for it. " \
                     "Require \"branchout/coverage\" first in the test file that explores, before its helper, " \
                     "and run that file alone.#{rspec_required_first}"
      end
      @target_required = true
      resolve
      @not_counted = callees_in_other_files(Coverage.result(stop: false, clear: true))
      @template = extract(Coverage.peek_result)
    end

    # rspec requires each file .rspec or -r names before the spec files,
    # so a model those files load is loaded before the explore file's first
    # line, and -r branchout/coverage comes after them too. bundle exec
    # reads RUBYOPT before Bundler sets the load path, so the command names
    # bundler/setup first, or a path or git gem would not be found.
    #: () -> String?
    def rspec_required_first
      # RSpec is the suite's; sig-deps/app.rbs declares what this calls.
      return unless defined?(::RSpec) && ::RSpec.respond_to?(:configuration)

      helpers = ::RSpec.configuration.requires.reject { |name| name.start_with?("branchout") }
      return if helpers.empty?

      harmless = helpers_done_before_target(helpers)
      " rspec required #{helpers.join(", ")} before the explore file and before any -r branchout/coverage. " \
        "Start Coverage before rspec loads: RUBYOPT=\"-rbundler/setup -rbranchout/coverage\" bundle exec rspec <the explore file>" +
        (harmless.empty? ? "." : ", or rspec --options /dev/null -r #{harmless.join(" -r ")} <the explore file>, " \
                                 "which leaves out the helpers that loaded it.")
    end

    # Ruby adds a file to $LOADED_FEATURES when its load ends, so a helper
    # listed before the target finished without loading it. A helper listed
    # after it, such as a rails_helper that booted the app, may be the one
    # that did, and so may every helper rspec required after that one.
    #: (Array[String]) -> Array[String]
    def helpers_done_before_target(helpers)
      target_at = $LOADED_FEATURES.index(File.realpath(@target.path))
      return [] unless target_at

      helpers.take_while do |name|
        _kind, path = $LOAD_PATH.resolve_feature_path(name)
        at = path && $LOADED_FEATURES.index(path)
        at && at < target_at
      end
    end

    # Kernel#load, as Rails uses for an initializer, leaves the file out of
    # $LOADED_FEATURES, but coverage holds every file loaded after setup.
    #: () -> bool
    def target_loaded?
      $LOADED_FEATURES.include?(File.realpath(@target.path)) || target_measured?
    end

    #: () -> bool
    def target_measured?
      wanted = File.expand_path(@target.path)
      Coverage.peek_result.any? { |file, _data| File.expand_path(file) == wanted }
    end

    # Another checkout's lib/branchout reopens the running tool's classes,
    # so the run would mix two versions. A copy is a file that opens the
    # Branchout namespace; a project file that only shares a file name with
    # one of branchout's is not. The running lib is loaded already, so
    # require never opens its classes again. The check is a closure built
    # before anything loads, because the copy can redefine every method and
    # constant.
    #: () -> ^(String) -> void
    def loader_refusing_another_branchout
      lambda do |path|
        copy = false
        opened = TracePoint.new(:class) do |event|
          name = Module.instance_method(:name).bind_call(event.self).to_s
          copy ||= name == "Branchout" || name.start_with?("Branchout::")
        end
        opened.enable { require path }
        next unless copy

        raise Error, "#{Target.display_path(path)} loads another copy of branchout, which replaces the running one's classes. " \
                     "Run that copy's own bin/branchout instead."
      end
    end

    #: () -> void
    def resolve
      expression = nil #: String?
      const = @target.const_name.split("::").inject(Object) do |mod, name|
        # Each name is one its lexical parent defines, so a name that
        # Module#constants leaves out is a private constant.
        hidden = !mod.constants.include?(name.to_sym)
        expression = if hidden
                       "#{expression || "Object"}.const_get(:#{name})"
                     else
                       [expression, name].compact.join("::")
                     end
        mod.const_get(name)
      end
      @const_expression = expression
      @owner = const
      if @target.singleton
        @method = const.method(@target.method_name)
        @private_calls = const.singleton_class.public_method_defined?(@target.method_name) ? [] : [@target.method_name]
      else
        unless const.is_a?(Class)
          raise Error, "#{@target.const_name} is a module, so its methods have no receiver; " \
                       "target #{@target.const_name}.#{@target.method_name}"
        end

        @const = const
        @method = const.instance_method(@target.method_name)
        @required_new = required_text(const.instance_method(:initialize).parameters)
        calls = [[const.singleton_class, :new], [const, @target.method_name]] #: Array[[Module, Symbol]]
        @private_calls = calls.reject { |owner, name| owner.public_method_defined?(name) }.map(&:last)
      end
    rescue NameError => e
      raise Error, "cannot resolve #{@target.entry}: #{e.message}"
    end

    # +loaded+ is the coverage of everything loaded, which holds the arms of
    # each file loaded after coverage started. A method defined in C, in
    # Ruby's own prelude, or by a file loaded before that has no arms to
    # count here.
    #: (Hash[String, file_coverage]) -> Array[Callee]
    def callees_in_other_files(loaded)
      # CoverageSession measures lines and branches, so every file's data
      # is a Hash that holds both.
      branches = loaded.to_h { |file, data| [File.expand_path(file), data[:branches]] }
      # Each lookup gives [singleton, the class the call is made on, the method].
      # @type var on_self: Array[^() -> [bool, Module, Method | UnboundMethod]]
      on_self = @target.outside_calls.map do |singleton, name|
        -> { [singleton, @owner, singleton ? @owner.method(name) : @owner.instance_method(name)] }
      end
      # @type var on_built: Array[^() -> [bool, Module, Method | UnboundMethod]]
      on_built = @target.typed_calls.map do |namespace, const, name|
        -> { built_class(namespace, const).then { |built| [false, built, built.instance_method(name)] } }
      end
      found = (on_self + on_built).filter_map do |lookup|
        singleton, holder, method = lookup.call
        # An attribute reader or writer has no instructions, so no arms.
        next if RubyVM::InstructionSequence.of(method).nil?

        # require, require_relative, and the runner load files by absolute
        # path, so the location is already absolute, as coverage keys are.
        # A method with instructions has one.
        file, line = method.source_location
        next unless file && line
        next if file.start_with?("<internal:")
        next if file == File.expand_path(@target.path)
        next if installed_dirs.any? { |dir| file.start_with?(dir) }

        lines = Target.def_lines(file, line)
        arms = lines && branches[file]&.sum { |branch_key, arms_of| lines.cover?(branch_key[2]) ? arms_of.length : 0 }
        # A method with no arms hides none.
        next if arms&.zero?

        callee = Callee.new(name: callee_name(method.owner, holder, singleton, method.name), loc: "#{Target.display_path(file)}:#{line}", arms: arms)
        [file, line, callee] #: [String, Integer, Callee]
      rescue NameError
        nil
      end
      found.uniq { |file, line, _callee| [file, line] }.sort_by { |file, line, _callee| [file, line] }.map(&:last)
    end

    # Where installed gems and Ruby's own library live. An app cannot move
    # a check into one, so its methods hide none of the app's arms.
    #: () -> Array[String]
    def installed_dirs
      @installed_dirs ||= begin
        gem_dirs = defined?(Gem) ? Gem.path : [] #: Array[String]
        [*gem_dirs, RbConfig::CONFIG["rubylibdir"]].map { |dir| File.join(File.expand_path(dir), "") }
      end
    end

    # The class +const+ names where it is written, inside +namespace+, as
    # Ruby's lexical lookup finds it.
    #: (String, String) -> Module
    def built_class(namespace, const)
      scopes = namespace.split("::")
      scopes.length.downto(0).each do |depth|
        name = [*scopes.first(depth), const].join("::")
        return Object.const_get(name) if Object.const_defined?(name)
      end
      Object.const_get(const)
    end

    # +holder+ is the class the call is made on. A module with no name has
    # only an inspect that carries its address, so it is named by +holder+.
    #: (Module, Module, bool, Symbol) -> String
    def callee_name(owner, holder, singleton, name)
      # A singleton class is a Class, which has attached_object.
      return "#{owner.attached_object.name}.#{name}" if owner.is_a?(Class) && owner.singleton_class?

      "#{owner.name || "#{holder.name} (an anonymous module)"}#{singleton ? "." : "#"}#{name}"
    end

    # What an input has to give in "new": the required positional
    # arguments and the required keywords of initialize, with their count,
    # or nil when it needs neither.
    #: (Method::param_types) -> [String, Integer]?
    def required_text(parameters)
      count = parameters.count { |kind, _name| kind == :req }
      keywords = parameters.filter_map { |kind, name| "#{name}:" if kind == :keyreq }
      parts = [] #: Array[String]
      parts << "#{count} argument#{"s" unless count == 1}" if count.positive?
      parts << "the keyword#{"s" if keywords.size > 1} #{keywords.join(", ")}" unless keywords.empty?
      [parts.join(" and "), count + keywords.size] unless parts.empty?
    end

    #: (Input) -> void
    def check_receiver(input)
      if @target.singleton
        raise Error, "#{@target.entry} is not an instance method, so its inputs take no \"new\" or \"receiver\"" if input.receiver
        raise Error, "#{@target.entry} is not an instance method, so its inputs take no \"setup\"" unless input.setup.empty?
      elsif input.receiver.nil? && @required_new
        text, count = @required_new
        private_new = " #{@target.const_name}.new is private, so explore and the emitted tests call it through send." if @private_calls.include?(:new)
        raise Error, "#{@target.const_name}#initialize requires #{text}; " \
                     "give #{count == 1 ? "it" : "them"} in \"new\" on each input.#{private_new} " \
                     "mutate and random fill \"new\" only when #{@target.display_path} defines initialize"
      end
    end

    # The target's own output is discarded, at load time too, so stdout
    # stays the report.
    #: [T] () { () -> T } -> T
    def quietly
      previous_out = $stdout
      previous_err = $stderr
      $stdout = StringIO.new
      $stderr = StringIO.new
      yield
    ensure
      $stdout = previous_out
      $stderr = previous_err
    end

    # The value the entry returned, which can be any object.
    #: (Input, bool) -> untyped
    def invoke(input, thawed)
      host = @host
      return quietly { run_entry(input, thawed) } unless host

      value = nil
      Thread.current[:branchout_rolled_back] = false
      begin
        quietly { host.around.call { value = run_entry(input, thawed) } }
      ensure
        @rolled_back = Thread.current[:branchout_rolled_back]
      end
      value
    end

    # An input with an after reads it once the entry returned or raised,
    # in the input's scope, so it reads the receiver by the name the
    # emitted test gives it, and in a suite before the input's savepoint
    # is rolled back.
    #: (Input, bool) -> untyped
    def run_entry(input, thawed)
      scope = new_scope
      entered = false
      # A proc, not a lambda: Timeout.timeout passes it the seconds.
      # @type var run: ^() -> untyped
      run = proc do
        receiver, args, kwargs, block = built_by_input(input) do
          before = input.before
          scope.eval(before.source, "(input)") if before
          receiver = prepared_receiver(input, scope, thawed) unless @target.singleton
          args, kwargs = fresh_arguments(input, scope, thawed)
          given = input.block
          made = [receiver, args, kwargs, (scope.eval("proc #{given.source}", "(input)") if given)] #: [untyped, Array[untyped], Hash[Symbol, untyped], Proc?]
          made
        end
        entered = true
        # A class method's entry is a Method, an instance method's an UnboundMethod.
        method = @method
        if method.is_a?(Method)
          measure { method.call(*args, **kwargs, &block) }
        else
          measure { method.bind_call(receiver, *args, **kwargs, &block) }
        end
      end
      begin
        value = timed(&run)
      rescue Error, TimedOut
        raise
      rescue Exception # rubocop:disable Lint/RescueException
        read_after(input, scope, entered)
        raise
      end
      read_after(input, scope, entered)
      value
    end

    #: [T] () { () -> T } -> T
    def timed(&run)
      @timeout ? Timeout.timeout(@timeout, TimedOut) { run.call } : run.call
    end

    # When new or a setup call raised, no call left a state to read, and
    # the error is pinned as it is without an after; the report says the
    # after read nothing. An after that raises reads nothing an emitted
    # test could pin, so explore stops and says which input to fix.
    #: (Input, Binding, bool) -> void
    def read_after(input, scope, entered)
      after = input.after
      return unless after && entered

      begin
        @observed = Observation.new(value: timed { scope.eval(after.source, "(input)") })
      rescue Error
        raise
      rescue TimedOut
        raise Error, "the after #{after.source.inspect} of #{named(input)} did not end within the timeout. Fix the after."
      rescue Exception => e # rubocop:disable Lint/RescueException
        raise Error, "the after #{after.source.inspect} of #{named(input)} raised #{ExceptionInfo.class_name_of(e)}: " \
                     "#{diagnostic_message(e)}. Fix the after."
      end
    end

    # An input as an error names it, as the report does.
    #: (Input) -> String
    def named(input)
      shown = input.shown(@listed[input.canonical])
      shown == input.text ? "the input #{shown}" : shown
    end

    # FactoryBot's methods that a suite reaches bare only when it includes
    # FactoryBot::Syntax::Methods.
    FACTORY_METHODS = %i[create build build_stubbed attributes_for create_list build_list].freeze #: Array[Symbol]

    # An error raised in the input's own Ruby, before the entry runs and
    # outside the target's file, says nothing about the entry, and a test
    # that pinned it would keep it, so explore stops. An error raised by new
    # or a setup call is the class's own and is pinned.
    #: [T] (Input) { () -> T } -> T
    def built_by_input(input)
      yield
    rescue Error, TimedOut
      raise
    rescue Exception => e # rubocop:disable Lint/RescueException
      frames = e.backtrace_locations.to_a
      raise unless frames.any? { |frame| frame.path == "(input)" } &&
                   frames.take_while { |frame| frame.path != "(input)" }.none? { |frame| own_file?(frame.path.to_s) }

      method = e.name if e.is_a?(NoMethodError)
      if method && FACTORY_METHODS.include?(method)
        factory = " a bare #{method} or build needs FactoryBot::Syntax::Methods in the suite; without it write FactoryBot.#{method}."
      end
      raise Error, "#{named(input)} raised #{ExceptionInfo.class_name_of(e)} in its own Ruby before #{@target.entry} ran: " \
                   "#{diagnostic_message(e)}. Fix the input#{factory ? ":#{factory}" : "."}"
    end

    #: (String) -> bool
    def own_file?(path)
      File.expand_path(path) == File.expand_path(@target.path)
    end

    # Each input gets a new receiver, as an emitted test does, so one input
    # cannot change the state the next input sees. new and the setup calls
    # run outside coverage: the arms they take are not the entry's.
    # A receiver the input's Ruby builds gets the name the emitted test
    # gives it, so the arguments can be read from it, as in
    # "room.participants.first".
    # The receiver, which can be any object the class or the input's Ruby builds.
    #: (Input, Binding, bool) -> untyped
    def prepared_receiver(input, scope, thawed)
      built = input.receiver
      if built.is_a?(Code)
        receiver = scope.eval(built.source, "(input)")
        scope.local_variable_set(Emitters::Support.built_receiver_name(@target), receiver)
      else
        new_args, new_kwargs = built ? fresh_arguments(built, scope, thawed) : [[], {}] #: [Array[untyped], Hash[Symbol, untyped]]
        receiver = @const.send(:new, *new_args, **new_kwargs)
        # With setup calls or an after the emitted test names the receiver
        # too, so a setup block, an argument, or the after can read it.
        scope.local_variable_set(Emitters::Support.built_receiver_name(@target), receiver) unless input.setup.empty? && input.after.nil?
      end
      input.setup.each do |call|
        call_args, call_kwargs = fresh_arguments(call.arguments, scope, thawed)
        given = call.arguments.block
        block = scope.eval("proc #{given.source}", "(input)") if given
        receiver.public_send(call.method_name, *call_args, **call_kwargs, &block)
      end
      receiver
    end

    # Each call gets its own copy, so the target cannot rewrite the input.
    # Its Strings are frozen, as literals in an emitted test are, unless
    # +thawed+. Code is evaluated here, as an emitted test does, so each
    # call gets its own object.
    #: (Input, Binding, bool) -> [Array[untyped], Hash[Symbol, untyped]]
    def fresh_arguments(input, scope, thawed)
      [built(Marshal.load(Marshal.dump(input.args)), scope, thawed),
       built(Marshal.load(Marshal.dump(input.kwargs)), scope, thawed).transform_keys(&:to_sym)]
    end

    # +value+ is a copy of an input's value, and what its Code builds can be
    # any object.
    #: (Input::value, Binding, bool) -> untyped
    def built(value, scope, thawed)
      case value
      when Code then scope.eval(value.source, "(input)")
      when String then thawed ? value : value.freeze
      when Array then value.map! { |item| built(item, scope, thawed) }
      when Hash then value.transform_values! { |item| built(item, scope, thawed) }
      else value
      end
    end

    # Where one input's Ruby runs: the top level, as in an emitted test, or
    # in a suite the test itself, so it reaches the test's factories,
    # fixtures, and helpers. A string eval keeps this method's locals out.
    #: () -> Binding
    def new_scope
      host = @host
      host ? host.test.instance_eval("binding", __FILE__, __LINE__) : TOPLEVEL_BINDING.eval("binding", __FILE__, __LINE__)
    end

    #: [T] () { () -> T } -> T
    def measure
      Coverage.resume
      yield
    ensure
      Coverage.suspend if Coverage.state == :running
    end

    # The target loaded under CoverageSession, which measures lines and
    # branches, so the result holds both for its file.
    #: (Hash[String, file_coverage]) -> file_coverage
    def extract(raw)
      wanted = File.expand_path(@target.path)
      data = raw.find { |file, _data| File.expand_path(file) == wanted }&.last #: file_coverage
      branches = data[:branches].select { |branch_key, _arms| @target.covers_line?(branch_key[2]) }
      {lines: data[:lines].dup, branches: branches.to_h { |branch_key, arms| [branch_key.dup, arms.transform_keys(&:dup)] }}
    end
  end

  class Runner::ExceptionInfo
    #: (Exception, String, String) -> Runner::ExceptionInfo
    def self.from(exception, display_path, real_path)
      raw = message_of(exception)
      # A cut from 0 is a String, empty when the message is.
      clean = one_line(raw.gsub(/#<[^>]*>/, "#<obj>").gsub(/0x[0-9a-f]+/i, "0xID"))[0, 180] #: String
      pattern = frame_pattern(raw)
      whole = one_line(raw) == clean
      stable = pattern.nil? && whole
      loc = locate(exception, display_path, real_path)
      # RBS gives NameError#name as a String, but Ruby gives the Symbol.
      named_error = (exception.name if exception.is_a?(NameError)) #: (String | Symbol)?
      missing = named_error if named_error.is_a?(Symbol)
      new(class_name: class_name_of(exception), message: clean, loc: loc, stable_message: stable, name: missing, exact_message: (raw if stable),
          message_pattern: (pattern if whole))
    end

    # Exception#message delegates to the target's #to_s, which can
    # return nil despite the core signature. Keep the original error.
    #: (Exception) -> String
    def self.message_of(exception)
      message = exception.message #: String?
      message.to_s
    end

    # An anonymous class has no name to pin, and interpolating the class
    # would put a different object address in each run's diagnostics.
    #: (Exception) -> String
    def self.class_name_of(exception)
      exception.class.ancestors.find { |mod| mod.is_a?(Class) && mod.name }&.name || "Exception"
    end

    # A report line holds the whole message, so each line break, with the
    # blanks around it, becomes one space. Other whitespace is part of
    # what the message says, such as the blank String a FrozenError quotes.
    #: (String) -> String
    def self.one_line(text)
      text.gsub(/\A\s*\R|\R\s*\z/, "").gsub(/\s*\R\s*/, " ")
    end

    FRAME_LABEL = /(:\d+:in )[`'][^`'\n]*'/ #: Regexp
    # An Errno message from an IO names its file descriptor (fd:5), whose
    # number depends on what the process opened before, so a test that ran
    # after other files were opened would see another one.
    FILE_DESCRIPTOR = /\bfd:\d+/ #: Regexp

    #: (String) -> String?
    def self.frame_pattern(raw)
      varying = Regexp.union(FRAME_LABEL, FILE_DESCRIPTOR)
      return nil unless varying.match?(raw)

      source = +""
      at = 0
      raw.to_enum(:scan, varying).map { Regexp.last_match }.each do |match|
        # @type var match: MatchData
        # Each match lies inside raw, so the text before it is a String.
        before = raw[at...match.begin(0)] #: String
        source << Regexp.escape(before)
        source << (match[1] ? "#{Regexp.escape(match[1])}[`'][^`'\\n]*'" : "fd:\\d+")
        at = match.end(0)
      end
      # at is at most raw's length, so the rest is a String too.
      rest = raw[at..] #: String
      source << Regexp.escape(rest)
      "\\A#{source.gsub("\\ ", " ")}\\z"
    end

    #: (Exception, String, String) -> String?
    def self.locate(exception, display_path, real_path)
      Array(exception.backtrace).each do |frame|
        next unless frame =~ /\A(.+):(\d+):/

        file = Regexp.last_match(1) #: String
        line = Regexp.last_match(2).to_i
        candidate = File.expand_path(file)
        return "#{display_path}:#{line}" if candidate == File.expand_path(real_path)
      end
      nil
    end
  end
end
