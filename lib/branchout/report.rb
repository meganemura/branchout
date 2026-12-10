# frozen_string_literal: true
# rbs_inline: enabled

module Branchout
  module Report
    # @rbs!
    #   # What a group of inputs returned: [shown, Ruby literal or nil, pins].
    #   type returned_row = [String, String?, Array[Engine::Pin]]
    #   # What a group of afters read: [source, shown, Ruby literal or nil, pins].
    #   type after_row = [String, String, String?, Array[Engine::Pin]]
    #   # What the baselines command reports on.
    #   type baselines_info = { target: String, entry: String, seed: Integer, random: Integer, mutate_cap: Integer, timeout: Integer | Float }

    module_function

    # What a sense asks of an input that reaches the decision.
    WANTS = {
      "cond-true" => "makes `%s` true",
      "cond-false" => "makes `%s` false",
      "arm-matched" => "matches `%s`",
      "arm-else" => "matches no branch of `%s`",
      "body-entered" => "enters the loop at `%s`",
      "receiver-present" => "gives `%s` a receiver that is not nil",
      "receiver-nil" => "gives `%s` a nil receiver"
    }.freeze #: Hash[String, String]
    SHOWN_INPUTS = 3 #: Integer

    # The default leads with what to act on: the counts, then each arm an
    # input reached but did not take. The run settings and the covered arms
    # are in +verbose+ and in the JSON.
    #: (Engine::Result, ?tests: String?, ?verbose: bool, ?verbose_flag: String, ?timeout_flag: String, ?pin_keys: Array[String]) -> String
    def text(result, tests: nil, verbose: false, verbose_flag: "--verbose", timeout_flag: "--timeout", pin_keys: [])
      return full_text(result, pin_keys) if verbose

      total = result.covered.length + result.frontier.length
      raised = result.exceptions.length
      lines = [
        "branchout #{result.command} #{result.target} #{result.entry}",
        "covered: #{result.covered.length} of #{total} arms by #{count(result.executions, "input")}#{timed_out_count(result)}",
        "raised: #{raised.zero? ? "none" : count(raised, "input")}"
      ]
      lines << "tests: #{Target.display_path(tests)}" if tests
      frontier_brief(lines, result.frontier)
      returned_brief(lines, returned(Array(result.pins), pin_keys))
      exceptions_brief(lines, result.exceptions, listed(result.pins))
      timed_out_brief(lines, result.timed_out, result.timeout, timeout_flag)
      after_brief(lines, after(Array(result.pins)), after_unread(Array(result.pins)))
      not_pinned_brief(lines, result.covered.reject(&:pinned))
      pinned_by_class_brief(lines, result.pins, pin_keys) if tests
      not_counted_brief(lines, Array(result.not_counted))
      operators_brief(lines, Array(result.operators))
      boundaries_brief(lines, Array(result.boundaries))
      lines << "" << "Pass #{verbose_flag} for every covered arm and the run settings."
      "#{lines.join("\n")}\n"
    end

    #: (Array[String], Array[Engine::Arm]) -> void
    def frontier_brief(lines, frontier)
      reached, waiting = frontier.partition { |arm| arm.parent == "reached" }
      lines << "" << (reached.any? ? "FRONTIER (add an input like the nearest above each arm, changed as the arm says)" : "FRONTIER")
      lines << "(none: every arm ran, which does not mean each value is right; check RETURNED)" if frontier.empty?
      # Consecutive arms share one nearest line, so a first run's single
      # input is printed once, not once for each arm it reached.
      nearest = ->(arm) { arm.nearest ? arm.nearest.text : "null" }
      reached.sort_by { |arm| [arm.line, arm.column, arm.id] }.chunk_while { |a, b| nearest.(a) == nearest.(b) }.each do |arms|
        lines << "nearest: #{nearest.(arms.first)}"
        arms.each { |arm| lines << "#{arm.loc} #{WANTS.fetch(arm.sense, "takes the arm at `%s`") % arm.cond}" }
      end
      return if waiting.empty?

      lines << "" if reached.any?
      lines << (reached.any? ? "not reached yet; take the arms above first:" : "no input reached these decisions:")
      # An id is "kind@line:column/arm@line:column"; its first half names the decision.
      decisions = waiting.group_by do |arm|
        decision = arm.id.split("/").first #: String
        found = decision.match(/\A(.+)@(\d+):(\d+)\z/) #: MatchData
        found.captures
      end
      decisions.sort_by { |(_, line, column), _| [line.to_i, column.to_i] }.each do |(kind, line, _), arms|
        file = arms.first.loc.sub(/:\d+:\d+\z/, "")
        conds = arms.map(&:cond).uniq
        lines << "#{file}:#{line} #{conds.one? ? conds.first : kind} (#{count(arms.length, "arm")})"
      end
    end

    #: (Integer, String) -> String
    def count(number, noun)
      "#{number} #{noun}#{"s" unless number == 1}"
    end

    # Coverage counts the arms an input took, never what it returned, so a
    # wrong value in code with no branch of its own shows only here. Each
    # input of the inputs file and each arm's input, grouped by what an
    # emitted test pins of what it returned, as [shown, value, pins]:
    # +value+ is the whole of that as Ruby, each part with no literal
    # written as its class, and +shown+ fits a line. Both mark a path of
    # this machine (Support.marked) and do not drop it, so neither reads as
    # a value the method did not return.
    #: (Array[Engine::Pin], Array[String]) -> Array[returned_row]
    def returned(pins, pin_keys)
      groups = pins.reject(&:error).group_by do |pin|
        next [:shown, "a value that differed between two runs"] if pin.varying == :whole

        [:value, pinned_shape(Emitters::Support.pinned_pin(pin, pin_keys).value)]
      end #: Hash[[Symbol, untyped], Array[Engine::Pin]]
      values = groups.keys.select { |kind, _| kind == :value }.map(&:last)
      rows = groups.map do |(kind, value), group|
        next [value, nil, group] if kind == :shown

        whole = value_text(value)
        next [whole, whole, group] if whole.length <= SHOWN_WIDTH

        shown = value.is_a?(String) ? string_text(value, values, SHOWN_WIDTH) : shown_composite(value, values)
        [shown || "#{whole[0, SHOWN_WIDTH - 3]}...", whole, group]
      end #: Array[returned_row]
      # Two values that differ only in the directories a mark stands for
      # would read as one value returned twice.
      alike = rows.filter_map { |_, whole, _| whole }.tally
      rows.map { |shown, whole, group| whole && alike[whole] > 1 ? ["#{shown} (another value differs from it in a path of this machine)", whole, group] : [shown, whole, group] }
    end

    SHOWN_WIDTH = 72 #: Integer
    # The fewest characters a cut String keeps after the start it shares.
    SHOWN_PART = 16 #: Integer

    # A part of a returned value with no Ruby literal, which an emitted
    # test checks by its class alone.
    OfClass = Data.define(
      :name #: String
    )
    # A Struct or a Data that holds such a part, which an emitted test
    # checks by its class and its members.
    WithMembers = Data.define(
      :name, #: String
      :parts #: Hash[Symbol, untyped]
    )

    # What an emitted test pins of +value+: a literal as it is, and a part
    # with no literal by its class, inside an Array, a Hash, a Struct, or a
    # Data, so two values that tests pin alike group as one.
    #: (untyped) -> untyped
    def pinned_shape(value)
      return value if Emitters::Support.literal?(value)

      case value
      when Array then value.map { |item| pinned_shape(item) }
      when Hash
        return OfClass.new(name: Emitters::Support.class_literal(value)) unless Emitters::Support.keyed?(value)

        value.transform_values { |item| pinned_shape(item) }
      when Struct, Data
        members = value.to_h
        WithMembers.new(name: Emitters::Support.class_literal(value), parts: members.transform_values { |item| pinned_shape(item) })
      else OfClass.new(name: Emitters::Support.class_literal(value))
      end
    end

    # A shape as Ruby, with each part that has no literal as its class.
    # Support.literal? holds for a marker, which is a Data of plain members,
    # so an Array or a Hash is written item by item.
    #: (untyped) -> String
    def value_text(shape)
      case shape
      when OfClass then Emitters::Support.article(shape.name)
      when WithMembers then "#{shape.name}.new(#{shape.parts.map { |key, item| "#{Emitters::Support.keyword_literal(key)}: #{value_text(item)}" }.join(", ")})"
      when Array then "[#{shape.map { |item| value_text(item) }.join(", ")}]"
      when Hash
        return "{}" if shape.empty?

        "{ #{shape.map { |key, item| "#{Emitters::Support.hash_key_literal(key)} #{value_text(item)}" }.join(", ")} }"
      else literal_text(shape)
      end
    end

    # The last part of a class's name leaves room for the leaves, and the
    # value names the class whole. A last part of a letter or two, such as
    # the S of A::S, keeps its namespace: alone it reads as a word ("a S").
    #: (String) -> String
    def line_class_name(name)
      last = name.split("::").last.to_s
      last.length > 2 ? last : name
    end

    #: (untyped) -> String
    def literal_text(value)
      Emitters::Support.ruby_literal(Emitters::Support.marked(value))
    end

    # A shape too long for a line says its size or its class, then the
    # leaves that tell it from the other values of that size or class,
    # since those start the same way, then the rest of its leaves that fit,
    # or nil when it has no leaf. A telling String too long for its room
    # shows where it parts from the same leaf of the others. Values of
    # another size or class are told apart by the start.
    #: (untyped, Array[untyped]) -> String?
    def shown_composite(value, values)
      leaves = composite_leaves(value)
      return if leaves.empty?

      head = case value
        when Array then "an Array of #{value.length}"
        when Hash then "a Hash"
        when WithMembers then Emitters::Support.article(line_class_name(value.name))
        else Emitters::Support.article(line_class_name(Emitters::Support.class_literal(value)))
      end
      others = values.reject { |other| other.eql?(value) }.select { |other| same_shape?(other, value) }.map { |other| composite_leaves(other) }
      differs = ->(peer, path) { !peer.key?(path) || !peer[path].eql?(leaves[path]) }
      paths = leaves.keys
      told = [] #: Array[Array[untyped]]
      peers = others.dup
      until peers.empty? || told.length == 3
        # A value with leaves has a path, so max_by finds one.
        pick = paths.each_with_index.max_by { |path, index| [peers.count { |peer| differs.(peer, path) }, -index] } #: [Array[untyped], Integer]
        best = pick.first
        break if peers.none? { |peer| differs.(peer, best) }

        told << best
        peers.reject! { |peer| differs.(peer, best) }
      end
      told = paths.select { |path| told.include?(path) }
      entry = ->(path, room) { "#{Emitters::Support.path_text(path)}: #{leaf_text(leaves[path], others.filter_map { |peer| peer[path] }, room)}" }
      text = lambda do |entries, count|
        "#{head} with #{entries.join(", ")}#{", ..." if count < paths.length}"
      end
      # Each telling String gets an even share of what the line leaves.
      fixed = text.(told.map { |path| leaves[path].is_a?(String) ? "#{Emitters::Support.path_text(path)}: " : entry.(path, 0) }, told.length).length
      strings = told.count { |path| leaves[path].is_a?(String) }
      room = strings.zero? ? SHOWN_WIDTH : (SHOWN_WIDTH - fixed) / strings
      kept = told.map { |path| entry.(path, room) }
      rest = [] #: Array[String]
      paths.each do |path|
        next if told.include?(path)

        candidate = entry.(path, SHOWN_WIDTH)
        rest << candidate if text.(kept + rest + [candidate], told.length + rest.length + 1).length <= SHOWN_WIDTH
      end
      line = text.(kept + rest, told.length + rest.length)
      line.length <= SHOWN_WIDTH ? line : "#{line[0, SHOWN_WIDTH - 3]}..."
    end

    #: (untyped, untyped) -> bool
    def same_shape?(other, value)
      return other.is_a?(Array) && other.length == value.length if value.is_a?(Array)
      return other.is_a?(WithMembers) && other.name == value.name if value.is_a?(WithMembers)

      other.instance_of?(value.class)
    end

    # path => leaf under an Array, a Hash, a Struct, or a Data, with a
    # member as a Symbol key, so a path reads as a reader writes it:
    # [0].kind.
    #: (untyped, ?Array[untyped], ?Hash[Array[untyped], untyped]) -> Hash[Array[untyped], untyped]
    def composite_leaves(value, path = [], out = {})
      children = case value
        when Array then value.each_with_index.map { |item, index| [index, item] }
        when Hash then value.map { |key, item| [key.is_a?(Symbol) ? Emitters::Support::SymbolKey.new(key.to_s) : key, item] }
        when WithMembers then value.parts.map { |key, item| [Emitters::Support::SymbolKey.new(key.to_s), item] }
        when OfClass then []
        when Struct, Data then value.to_h.map { |key, item| [Emitters::Support::SymbolKey.new(key.to_s), item] }
        else []
      end #: Array[[untyped, untyped]]
      if children.empty?
        out[path] = value unless path.empty?
        return out
      end

      children.each { |step, item| composite_leaves(item, path + [step], out) }
      out
    end

    # A leaf in at most +room+ characters when it is a String that the
    # same leaf of +peers+ tells apart.
    #: (untyped, Array[untyped], Integer) -> String
    def leaf_text(item, peers, room)
      return string_text(item, peers, room) if item.is_a?(String)

      value_text(item)
    end

    # A String that does not fit in +room+ characters keeps its start, then
    # shows the part where it parts from the String of +peers+ that shares
    # the most of its start, since a cut at its end would read as that one;
    # in a small room it keeps only that part.
    #: (String, Array[untyped], Integer) -> String
    def string_text(string, peers, room)
      whole = literal_text(string)
      return whole if whole.length <= room

      marked = Emitters::Support.marked(string) #: String
      piece = ->(text) { text.inspect[1...-1] || "" }
      shared = peers.grep(String).reject { |peer| peer == string }.map { |peer| shared_length(Emitters::Support.marked(peer), marked) }.max || 0
      # The part starts at the word where it parts from that String.
      space = marked.rindex(/\s/, [shared - 1, 0].max)
      parted = space && space < shared ? space + 1 : shared
      # A cut from the start that shows the part already tells it apart.
      return "#{whole[0, [room, SHOWN_PART].max - 3]}..." if parted + SHOWN_PART <= room - 4

      # A short start names the String, when the room holds it too.
      start = room >= 3 * SHOWN_PART ? Emitters::Support.word_end(marked, 0, room / 3) : 0
      tail = piece.(marked[parted..] || "")
      head = "\"#{piece.((marked[0, start] || "").rstrip)}..."
      return "#{head}#{tail}\"" if head.length + tail.length + 1 <= room

      "#{head}#{tail[0, [room - head.length - 3, SHOWN_PART].max]}..."
    end

    #: (String, String) -> Integer
    def shared_length(a, b)
      length = 0
      length += 1 while length < a.length && length < b.length && a[length] == b[length]
      length
    end

    #: (Engine::Pin) -> String
    def shown_input(pin)
      pin.input.shown(pin.listed_at)
    end

    # Each pinned input's place in the inputs file, by its canonical JSON,
    # for a line that names an input with no pin at hand.
    #: (Array[Engine::Pin]) -> Hash[String, Integer?]
    def listed(pins)
      pins.to_h { |pin| [pin.input.canonical, pin.listed_at] }
    end

    # An input as the JSON report writes it: the call, and the note of the
    # inputs file, so an entry pasted back keeps its reason.
    #: (Input) -> Hash[String, plain]
    def input_hash(input)
      input.note ? input.to_h.merge("note" => input.note) : input.to_h
    end

    #: (Array[String], Array[returned_row]) -> void
    def returned_brief(lines, groups)
      return if groups.empty?

      lines << "" << "RETURNED (coverage does not check a value; compare each with what the method should return)"
      groups.each { |shown, _, group| lines << "returns #{shown} for #{group.map { |pin| shown_input(pin) }.join(", ")}" }
    end

    #: (Array[String], Array[Engine::Finding], Hash[String, Integer?]) -> void
    def exceptions_brief(lines, findings, listed)
      return if findings.empty?

      lines << "" << "EXCEPTIONS"
      # A message often quotes its own input, so one raise grouped by
      # message would print once for each input that reached it.
      findings.group_by { |finding| [finding.class_name, finding.loc] }.each do |(name, loc), group|
        first = group.first
        shown = first.input.shown(listed[first.input.canonical])
        by = group.one? ? shown : "#{count(group.length, "input")}, such as #{shown}"
        lines << "#{name}#{" at #{loc}" if loc} raised by #{by}: #{first.message}"
      end
    end

    # The inputs the summary counts include the calls that timed out, which
    # took no arm, so it says how many of them did.
    #: (Engine::Result) -> String
    def timed_out_count(result)
      result.timed_out.empty? ? "" : " (#{result.timed_out.length} timed out)"
    end

    # explore's own timeout stopped these calls, which raised nothing, so
    # they are not under EXCEPTIONS: a slow call needs a longer timeout, and
    # one that never ends is a finding of its own.
    # +timeout_flag+ is the name the reader sets the timeout by: the CLI's
    # flag, or explore's keyword inside a suite.
    #: (Array[String], Array[Engine::Pin], Integer | Float | nil, String) -> void
    def timed_out_brief(lines, pins, timeout, timeout_flag)
      return if pins.empty?

      lines << "" << "TIMED OUT (each call ran past the #{format_timeout(timeout)} s timeout, so explore counted no arm it took and no test pins it; " \
                     "raise #{timeout_flag} for a slow call)"
      pins.each { |pin| lines << shown_input(pin) }
    end

    # What each after read, once its call returned or raised, as
    # [source, shown, value, pins], grouped as RETURNED groups what the
    # calls returned. A call's value and its after are told apart, so a
    # raise that left the receiver changed reads as both.
    #: (Array[Engine::Pin]) -> Array[after_row]
    def after(pins)
      # Only an input with an after has what it observed.
      observed = pins.select(&:observed)
      observed.group_by { |pin| after_source(pin) }.sort_by(&:first).flat_map do |source, group|
        reads = group.map do |pin|
          # A pin that observed has an after pin.
          read = Emitters::Support.after_pin(pin) #: Engine::Pin
          read
        end
        returned(reads, []).map do |shown, whole, read|
          row = [source, shown, whole, read] #: after_row
          row
        end
      end
    end

    # The source of the after of +pin+'s input, which has one.
    #: (Engine::Pin) -> String
    def after_source(pin)
      after = pin.input.after #: Code
      after.source
    end

    # The inputs whose after read nothing, as [source, reason, pins]. A
    # call that timed out has no pin, so only new or a setup call raising
    # leaves an after unread.
    #: (Array[Engine::Pin]) -> Array[[String, String, Array[Engine::Pin]]]
    def after_unread(pins)
      unread = pins.select { |pin| pin.input.after && !pin.observed }
      unread.group_by { |pin| after_source(pin) }.sort_by(&:first).map do |source, group|
        [source, "new or a setup call raised before the call", group]
      end
    end

    #: (Array[String], Array[after_row], Array[[String, String, Array[Engine::Pin]]]) -> void
    def after_brief(lines, groups, unread)
      return if groups.empty? && unread.empty?

      lines << "" << "AFTER (what each after read once its call returned or raised; compare each with the state the call should leave)"
      groups.each { |source, shown, _, group| lines << "#{source} is #{shown} for #{group.map { |pin| shown_input(pin) }.join(", ")}" }
      unread.each { |source, reason, group| lines << "#{source} read nothing for #{group.map { |pin| shown_input(pin) }.join(", ")}: #{reason}" }
    end

    #: (Array[String], Array[Engine::Arm]) -> void
    def not_pinned_brief(lines, arms)
      return if arms.empty?

      lines << "" << "NOT PINNED (each input that took these arms returned a value that differed between two runs, so no emitted test checks them)"
      arms.group_by { |arm| arm_input(arm).text }.each do |input, group|
        lines << "input: #{input}"
        group.each { |arm| lines << "#{arm.loc} #{WANTS.fetch(arm.sense, "takes the arm at `%s`") % arm.cond}" }
      end
    end

    # Each part of a returned value that an emitted test can check only by
    # its class, as "value[:at]" => [class name, inputs that returned it].
    #: (Array[Engine::Pin], Array[String]) -> Array[[String, String, Array[Input]]]
    def pinned_by_class(pins, pin_keys)
      by_class = lambda do |pin, keys, root|
        Emitters::Support.class_pins(Emitters::Support.pinned_value(pin.value, Emitters::Support.keys_for(pin, keys))).map { |path, name| [["#{root}#{path}", name], pin.input] }
      end
      parts = pins.reject { |pin| pin.error || pin.varying == :whole }.flat_map { |pin| by_class.(pin, pin_keys, "value") }
      # An after's value is pinned as a returned one is, so its parts with
      # no literal are checked by their class too.
      parts += pins.filter_map { |pin| Emitters::Support.after_pin(pin) }.reject { |pin| pin.varying == :whole }
                   .flat_map { |pin| by_class.(pin, [], after_source(pin)) }
      parts.group_by(&:first).map do |(path, name), group|
        [path, name, group.map(&:last).uniq(&:canonical)]
      end
    end

    #: (Array[String], Array[Engine::Pin], Array[String]) -> void
    def pinned_by_class_brief(lines, pins, pin_keys)
      parts = pinned_by_class(pins, pin_keys)
      return if parts.empty?

      places = listed(pins)

      lines << "" << "PINNED BY CLASS (the emitted tests check only the class of these returned values, which have no Ruby literal; " \
                     "assert what matters in each by hand)"
      parts.each do |path, name, inputs|
        more = inputs.length - SHOWN_INPUTS
        lines << "#{path} is #{Emitters::Support.article(name)}: #{inputs.first(SHOWN_INPUTS).map { |input| input.shown(places[input.canonical]) }.join(", ")}#{" and #{more} more" if more.positive?}"
      end
    end

    #: (Array[String], Array[Runner::Callee]) -> void
    def not_counted_brief(lines, callees)
      return if callees.empty?

      lines << "" << "NOT COUNTED (arms in other files; explore each as its own entry)"
      callees.each do |callee|
        lines << "#{callee.name} at #{callee.loc} (#{callee.arms.nil? ? "arms unknown" : count(callee.arms, "arm")})"
      end
    end

    #: (Array[String], Array[Target::Operator]) -> void
    def operators_brief(lines, operators)
      return if operators.empty?

      lines << "" << "OPERATORS (coverage does not see which side ran; vary each left side)"
      operators.each { |found| lines << "#{found.loc} #{found.op} in `#{found.text}`" }
    end

    #: (Array[String], Array[Target::Operator]) -> void
    def boundaries_brief(lines, boundaries)
      return if boundaries.empty?

      lines << "" << "BOUNDARIES (each comparison in the counted code, listed whether or not an input made both sides equal; coverage does not see which did)"
      boundaries.each { |found| lines << "#{found.loc} #{found.op} in `#{found.text}`" }
    end

    #: (Engine::Result, ?Array[String]) -> String
    def full_text(result, pin_keys = [])
      lines = header_lines(result)
      section(lines, "COVERED", result.covered) { |arm| covered_lines(arm) }
      section(lines, "FRONTIER", result.frontier) { |arm| [*frontier_lines(arm), "path: #{format_path(arm.path)}"] }
      section(lines, "RETURNED", returned(Array(result.pins), pin_keys)) { |shown, whole, group| ["returns: #{whole || shown}", *group.map { |pin| "input: #{pin.input.text}" }] }
      section(lines, "EXCEPTIONS", result.exceptions) { |finding| finding_lines(finding) }
      timed_out = result.timed_out
      section(lines, "TIMED OUT", timed_out) { |pin| ["input: #{pin.input.text}"] } unless timed_out.empty?
      read = after(Array(result.pins)).map { |source, shown, whole, group| ["after: #{source}", "is: #{whole || shown}", group] } +
             after_unread(Array(result.pins)).map { |source, reason, group| ["after: #{source}", "read nothing: #{reason}", group] }
      unless read.empty?
        section(lines, "AFTER", read) { |source, outcome, group| [source, outcome, *group.map { |pin| "input: #{pin.input.text}" }] }
      end
      section(lines, "NOT COUNTED", Array(result.not_counted)) { |callee| callee_lines(callee) }
      section(lines, "OPERATORS", Array(result.operators)) { |found| operator_lines(found) }
      section(lines, "BOUNDARIES", Array(result.boundaries)) { |found| operator_lines(found) }
      "#{lines.join("\n")}\n"
    end

    #: (Engine::Result, ?pin_keys: Array[String]) -> String
    def json(result, pin_keys: [])
      body = {
        "version" => 1,
        "command" => result.command,
        "target" => result.target,
        "entry" => result.entry,
        "seed" => result.seed,
        "strategies" => result.strategies,
        "random" => result.random,
        "mutate_cap" => result.mutate_cap,
        "timeout" => result.timeout,
        "inputs_ran" => result.inputs_ran,
        "mutate_ran" => result.mutate_ran,
        "random_ran" => result.random_ran,
        "executions" => result.executions,
        "arms_covered" => result.covered.length,
        "arms_total" => result.covered.length + result.frontier.length,
        "covered" => result.covered.map { |arm| covered_hash(arm) },
        "arms_not_pinned" => result.covered.reject(&:pinned).map { |arm| covered_hash(arm) },
        "frontier" => result.frontier.map { |arm| frontier_hash(arm) },
        "returned" => returned(Array(result.pins), pin_keys).map { |shown, whole, group|
          {"returns" => shown, "value" => whole, "inputs" => group.map { |pin| input_hash(pin.input) }}.compact
        },
        "exceptions" => result.exceptions.map { |finding| finding_hash(finding) },
        "timed_out" => result.timed_out.map { |pin| input_hash(pin.input) },
        "after" => after(Array(result.pins)).map { |source, shown, whole, group|
          {"after" => source, "is" => shown, "value" => whole, "inputs" => group.map { |pin| input_hash(pin.input) }}.compact
        } + after_unread(Array(result.pins)).map { |source, reason, group|
          {"after" => source, "read_nothing" => reason, "inputs" => group.map { |pin| input_hash(pin.input) }}
        },
        "not_counted" => Array(result.not_counted).map { |callee| callee_hash(callee) },
        "operators_not_counted" => Array(result.operators).map { |found| operator_hash(found) },
        "boundaries_not_counted" => Array(result.boundaries).map { |found| operator_hash(found) },
        "pinned_by_class" => pinned_by_class(Array(result.pins), pin_keys).map do |path, name, inputs|
          {"path" => path, "class" => name, "inputs" => inputs.map { |input| input_hash(input) }}
        end
      }
      "#{Canon.pretty(body)}\n"
    end

    #: (Engine::Result) -> String
    def markdown(result)
      "# branchout #{result.command}\n\n#{full_text(result)}"
    end

    #: (baselines_info, Array[[String, Engine::Result]]) -> String
    def baselines_text(info, rows)
      lines = [
        "branchout baselines",
        "target: #{info[:target]}",
        "entry: #{info[:entry]}",
        "seed: #{info[:seed]}",
        "random: #{info[:random]}",
        "mutate_cap: #{info[:mutate_cap]}",
        "timeout: #{format_timeout(info[:timeout])}",
        format("%-10s %11s %8s %6s %11s", "strategy", "executions", "covered", "total", "exceptions")
      ]
      rows.each do |name, result|
        total = result.covered.length + result.frontier.length
        lines << format(
          "%-10s %11d %8d %6d %11d",
          name, result.executions, result.covered.length, total, result.exceptions.length
        )
      end
      lines << ""
      rows.each do |name, result|
        ids = result.covered.map(&:id)
        lines << "#{name}_covered: #{ids.empty? ? "(none)" : ids.join(", ")}"
        classes = result.exceptions.map(&:class_name)
        lines << "#{name}_exceptions: #{classes.empty? ? "(none)" : classes.join(", ")}"
      end
      "#{lines.join("\n")}\n"
    end

    #: (baselines_info, Array[[String, Engine::Result]]) -> String
    def baselines_json(info, rows)
      body = {
        "version" => 1,
        "command" => "baselines",
        "target" => info[:target],
        "entry" => info[:entry],
        "seed" => info[:seed],
        "random" => info[:random],
        "mutate_cap" => info[:mutate_cap],
        "timeout" => info[:timeout],
        "rows" => rows.map { |name, result|
          {
            "strategy" => name,
            "executions" => result.executions,
            "covered" => result.covered.length,
            "total" => result.covered.length + result.frontier.length,
            "exceptions" => result.exceptions.length,
            "covered_ids" => result.covered.map(&:id),
            "exception_classes" => result.exceptions.map(&:class_name)
          }
        }
      }
      "#{Canon.pretty(body)}\n"
    end

    #: (baselines_info, Array[[String, Engine::Result]]) -> String
    def baselines_markdown(info, rows)
      "# branchout baselines\n\n#{baselines_text(info, rows)}"
    end

    # A setting of a strategy that did not run is left out, so it does not
    # read as active. The JSON report holds every setting.
    #: (Engine::Result) -> Array[String]
    def header_lines(result)
      ran = ->(strategy) { result.strategies.include?(strategy) }
      [
        "branchout #{result.command}",
        "target: #{result.target}",
        "entry: #{result.entry}",
        *("seed: #{result.seed}" if ran.("random")),
        "strategies: #{result.strategies.join(",")}",
        *("random: #{result.random}" if ran.("random")),
        *("mutate_cap: #{result.mutate_cap}" if ran.("mutate")),
        "timeout: #{format_timeout(result.timeout)}",
        *("inputs_ran: #{result.inputs_ran}" if ran.("inputs")),
        *("mutate_ran: #{result.mutate_ran}" if ran.("mutate")),
        *("random_ran: #{result.random_ran}" if ran.("random")),
        "executions: #{result.executions}",
        "arms_covered: #{result.covered.length}",
        "arms_total: #{result.covered.length + result.frontier.length}",
        "exceptions: #{result.exceptions.length}",
        "callees_not_counted: #{Array(result.not_counted).length}",
        "operators_not_counted: #{Array(result.operators).length}",
        "boundaries_not_counted: #{Array(result.boundaries).length}"
      ] #: Array[String]
    end

    # Its records are of any kind the caller lists; as a type parameter,
    # steep 2.1 does not destructure a tuple record into the block's
    # parameters.
    #: (Array[String], String, Array[untyped]) { (untyped) -> Array[String] } -> void
    def section(lines, title, records)
      lines << ""
      lines << title
      if records.empty?
        lines << "(none)"
        return
      end
      records.each_with_index do |record, index|
        lines << "" if index.positive?
        lines.concat(yield(record))
      end
    end

    #: (Engine::Arm) -> Array[String]
    def covered_lines(arm)
      [
        "id: #{arm.id}",
        "loc: #{arm.loc}",
        "cond: #{arm.cond}",
        "sense: #{arm.sense}",
        "input: #{arm_input(arm).text}",
        *("pinned: no, the input differed between two runs" unless arm.pinned)
      ] #: Array[String]
    end

    #: (Engine::Arm) -> Array[String]
    def frontier_lines(arm)
      [
        "id: #{arm.id}",
        "loc: #{arm.loc}",
        "cond: #{arm.cond}",
        "sense: #{arm.sense}",
        "parent: #{arm.parent}",
        "nearest: #{arm.nearest ? arm.nearest.text : "null"}"
      ]
    end

    #: (Engine::Finding) -> Array[String]
    def finding_lines(finding)
      [
        "class: #{finding.class_name}",
        "loc: #{finding.loc || "null"}",
        "input: #{finding.input.text}",
        "message: #{finding.message}"
      ]
    end

    #: (Runner::Callee) -> Array[String]
    def callee_lines(callee)
      ["callee: #{callee.name}", "loc: #{callee.loc}", "arms: #{callee.arms.nil? ? "unknown" : callee.arms}"]
    end

    #: (Target::Operator) -> Array[String]
    def operator_lines(found)
      ["loc: #{found.loc}", "op: #{found.op}", "text: #{found.text}"]
    end

    #: (Target::Operator) -> Hash[String, plain]
    def operator_hash(found)
      {"loc" => found.loc, "line" => found.line, "column" => found.column, "op" => found.op, "text" => found.text}
    end

    #: (Runner::Callee) -> Hash[String, plain]
    def callee_hash(callee)
      {"callee" => callee.name, "loc" => callee.loc, "arms" => callee.arms}
    end

    #: (Array[String]?) -> String
    def format_path(path)
      return "null" if path.nil?
      return "(none)" if path.empty?

      path.join(", ")
    end

    #: (Engine::Arm) -> Hash[String, plain]
    def covered_hash(arm)
      {
        "id" => arm.id,
        "loc" => arm.loc,
        "line" => arm.line,
        "column" => arm.column,
        "cond" => arm.cond,
        "sense" => arm.sense,
        "input" => input_hash(arm_input(arm))
      }
    end

    # The input that took +arm+, which a covered arm has.
    #: (Engine::Arm) -> Input
    def arm_input(arm)
      input = arm.input #: Input
      input
    end

    #: (Engine::Arm) -> Hash[String, plain]
    def frontier_hash(arm)
      {
        "id" => arm.id,
        "loc" => arm.loc,
        "line" => arm.line,
        "column" => arm.column,
        "cond" => arm.cond,
        "sense" => arm.sense,
        "parent" => arm.parent,
        "nearest" => (input_hash(arm.nearest) if arm.nearest),
        "path" => arm.path
      }
    end

    #: (Engine::Finding) -> Hash[String, plain]
    def finding_hash(finding)
      {
        "class" => finding.class_name,
        "loc" => finding.loc,
        "input" => input_hash(finding.input),
        "message" => finding.message
      }
    end

    #: (Integer | Float | nil) -> String
    def format_timeout(value)
      return "none" if value.nil?

      return value.to_i.to_s if value == value.to_i

      Canon.format_float(value.to_f)
    end
  end
end
