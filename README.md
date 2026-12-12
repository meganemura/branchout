# branchout

branchout runs a Ruby method on many inputs, shows the branch arms that no input took, and writes RSpec or minitest examples that pin what the method does now.

- [Commands and input files](docs/cli/README.md)
- [Test suites and frontier construction](docs/exploration/README.md)

## Quick start in your Rails app

These steps add branchout to a Rails app that tests with RSpec and factories, and explore one model method inside the suite, with the app booted and the test database.

Pick a first target: a model method with two to five `if`, `unless`, or `case` arms that returns a value, on a model that has a factory. A method that a recent commit changed is a good start. `git log -5 --oneline -- app/models` lists those commits.

1. Add the gem to the test group of your Gemfile, and install it:

```ruby
group :test do
  gem "branchout", require: false
end
```

```sh
bundle install
```

2. Write one spec file that explores the method. Replace `Loan`, `approve`, the factory call, the argument, and the two file names with yours. The receiver and each argument are Ruby source in a String:

```ruby
# spec/models/loan_explore_spec.rb
require "branchout/coverage" if ENV["BRANCHOUT"]
require "rails_helper"
require "branchout"

RSpec.describe Loan, type: :model do
  it "explores approve", if: ENV["BRANCHOUT"] do
    clerk = {ruby: "{name: 'Grace', senior: false}"}
    puts Branchout.explore("Loan#approve", within: self, emit_tests: "spec/models/loan_approve_spec.rb", inputs: [
      {receiver: {ruby: "create(:loan)"}, args: [clerk]}
    ])
  end
end
```

The first line starts coverage before `rails_helper` boots the app, so that branchout can count the arms of the model's file. A helper that starts SimpleCov can stay as it is: branchout takes over coverage for this run. Without `BRANCHOUT` the example is skipped, so the file can stay in the suite. Each input runs in a savepoint that is rolled back, so no input sees the rows of another. A bare `create` or `build` needs `FactoryBot::Syntax::Methods` included in the suite's configuration; without it, write `FactoryBot.create(:loan)`. An input whose own Ruby raises, before the method runs, stops explore with a message that names the input, so its error is never pinned as the method's.

3. Run it:

```sh
BRANCHOUT=1 bundle exec rspec spec/models/loan_explore_spec.rb
```

### What you will see

This output is from a small sample app, where the method is:

```ruby
  def approve(officer)
    return :already if state == "approved"
    return :over_limit if borrower.approved_cents + amount_cents > borrower.limit_cents
    return :needs_senior if amount_cents > 10_000 && !officer.fetch(:senior)

    update!(state: "approved", approved_by: officer.fetch(:name))
    :approved
  end
```

```text
branchout explore app/models/loan.rb Loan#approve
covered: 3 of 6 arms by 1 input
raised: none
tests: spec/models/loan_approve_spec.rb

FRONTIER (add an input like the nearest above each arm, changed as the arm says)
nearest: {"args":[{"ruby":"{name: 'Grace', senior: false}"}],"receiver":{"ruby":"create(:loan)"}}
app/models/loan.rb:7:4 makes `state == "approved"` true
app/models/loan.rb:8:4 makes `borrower.approved_cents + amount_cents > borrower.limit_cents` true
app/models/loan.rb:9:4 makes `amount_cents > 10_000 && !officer.fetch(:senior)` true

RETURNED (coverage does not check a value; compare each with what the method should return)
returns :approved for inputs[0]

OPERATORS (coverage does not see which side ran; vary each left side)
app/models/loan.rb:9:50 && in `amount_cents > 10_000 && !officer.fetch(:senior)`

BOUNDARIES (each comparison in the counted code, listed whether or not an input made both sides equal; coverage does not see which did)
app/models/loan.rb:8:65 > in `borrower.approved_cents + amount_cents > borrower.limit_cents`
app/models/loan.rb:9:41 > in `amount_cents > 10_000`

Pass verbose: true for every covered arm and the run settings.
.

Finished in 0.28375 seconds (files took 2.14 seconds to load)
1 example, 0 failures
```

The one input took 3 of the 6 arms. Each line under `FRONTIER` is an arm that no input took, at its file, line, and column, and says what an input must do to take it. `nearest` is the input that came closest, so copy it and change it as the line says. `OPERATORS` names an `&&` whose sides coverage does not count, so give inputs that make its left side true and false. `BOUNDARIES` names each `<`, `<=`, `>`, and `>=`: every arm can be taken while no input makes the two sides equal, the one value that tells `>` from `>=`, so give an input that does. The list comes from the source, so a comparison stays on it after an input made its sides equal. The run also wrote `spec/models/loan_approve_spec.rb`, which pins what each input returned.

### Next: close the frontier

Add one input for each `FRONTIER` entry, and run step 3 again. In the sample app a borrower's limit is 20,000 cents:

```ruby
# spec/models/loan_explore_spec.rb
require "branchout/coverage" if ENV["BRANCHOUT"]
require "rails_helper"
require "branchout"

RSpec.describe Loan, type: :model do
  it "explores approve", if: ENV["BRANCHOUT"] do
    clerk = {ruby: "{name: 'Grace', senior: false}"}
    puts Branchout.explore("Loan#approve", within: self, emit_tests: "spec/models/loan_approve_spec.rb", inputs: [
      {receiver: {ruby: "create(:loan)"}, args: [clerk]},
      {receiver: {ruby: "create(:loan, :approved)"}, args: [clerk]},
      {receiver: {ruby: "create(:loan, amount_cents: 25_000)"}, args: [clerk]},
      {receiver: {ruby: "create(:loan, amount_cents: 15_000)"}, args: [clerk]}
    ])
  end
end
```

```sh
BRANCHOUT=1 bundle exec rspec spec/models/loan_explore_spec.rb
```

```text
branchout explore app/models/loan.rb Loan#approve
covered: 6 of 6 arms by 4 inputs
raised: none
tests: spec/models/loan_approve_spec.rb

FRONTIER
(none: every arm ran, which does not mean each value is right; check RETURNED)

RETURNED (coverage does not check a value; compare each with what the method should return)
returns :approved for inputs[0]
returns :already for inputs[1]
returns :needs_senior for inputs[3]
returns :over_limit for inputs[2]

OPERATORS (coverage does not see which side ran; vary each left side)
app/models/loan.rb:9:50 && in `amount_cents > 10_000 && !officer.fetch(:senior)`

BOUNDARIES (each comparison in the counted code, listed whether or not an input made both sides equal; coverage does not see which did)
app/models/loan.rb:8:65 > in `borrower.approved_cents + amount_cents > borrower.limit_cents`
app/models/loan.rb:9:41 > in `amount_cents > 10_000`

Pass verbose: true for every covered arm and the run settings.
.

Finished in 0.35302 seconds (files took 0.98271 seconds to load)
1 example, 0 failures
```

Every arm is covered. That says only that each arm ran, so read each `RETURNED` line against what the method should do: here each loan gets the answer its state and amount call for. The emitted spec runs as any other spec, without `BRANCHOUT`:

```sh
bundle exec rspec spec/models/loan_approve_spec.rb --format documentation
```

```text
Loan
  #approve
    with create(:loan)
      returns :approved
    with create(:loan, :approved)
      returns :already
    with create(:loan, amount_cents: 15_000)
      returns :needs_senior
    with create(:loan, amount_cents: 25_000)
      returns :over_limit

Finished in 0.04388 seconds (files took 0.93715 seconds to load)
4 examples, 0 failures
```

Commit the emitted spec: it fails when what the method returns changes. Keep the explore spec for the next round, or delete it. A coding agent runs the same loop: it reads `FRONTIER`, appends an input, and reruns. [skills/branchout/SKILL.md](skills/branchout/SKILL.md) is that procedure, and [Inside a test suite](docs/exploration/README.md#inside-a-test-suite) has every option of `Branchout.explore`.

## Try it without an app

The CLI explores a method that loads without an app, such as a module under `lib/`, from its file.

Install the gem, and RSpec to run what it writes:

```sh
gem install branchout rspec
```

In an empty folder, write a method with a few branches:

```sh
cat > shipping.rb <<'RUBY'
module Shipping
  def self.fee(weight, express: false)
    raise ArgumentError, "weight must be positive" unless weight.positive?

    base = weight <= 2 ? 5 : 5 + (weight - 2) * 2
    express ? base * 2 : base
  end
end
RUBY
```

Explore it and write the specs:

```sh
branchout explore shipping.rb Shipping.fee --emit-tests shipping_spec.rb
```

```text
branchout explore shipping.rb Shipping.fee
covered: 5 of 6 arms by 13 inputs
raised: 3 inputs
tests: shipping_spec.rb

FRONTIER (add an input like the nearest above each arm, changed as the arm says)
nearest: [1]
shipping.rb:6:14 makes `express` true

RETURNED (coverage does not check a value; compare each with what the method should return)
returns 5 for [1]
returns 7 for [3]

EXCEPTIONS
ArgumentError at shipping.rb:3 raised by 3 inputs, such as [-1]: weight must be positive

BOUNDARIES (each comparison in the counted code, listed whether or not an input made both sides equal; coverage does not see which did)
shipping.rb:5:18 <= in `weight <= 2`

Pass --verbose for every covered arm and the run settings.
```

branchout ran 13 inputs that it made from the method's own literals and from a seeded sample. They took 5 of the 6 arms. `FRONTIER` is the arm that no input took: `express` was never true, so add an input like `nearest` that makes it true. `RETURNED` shows what each input returned, grouped by value: coverage counts the arms an input took and never checks a value, so read each line against what the method should return. A Hash, an Array, a Struct, or a Data longer than a line shows its size or the last part of its class (the whole name when that part is a letter or two, `an A::S`), then the leaves, nested ones too, that tell it from the other values of that size or class (`returns a Hash with items[0].name: "apple", items[0].cents: 100, count: 2, ...`). A String that does not fit, whole or as such a leaf, keeps its start, then shows where it parts from the String that shares the most of its start (`returns "step \"make-user\"...no item is known to have equaled the expected v...`). A part with no Ruby literal, such as a `Time` or a record, shows as its class, and values are grouped by what the emitted tests pin of them (`returns Plans::Plan.new(edits: [[an Object, "def a = 1"]], names: ["a"])`). An input from the inputs file longer than a line shows its place there (`inputs[3]`). `--json` gives each whole value as Ruby (`value`), with each part that has no literal written as its class, and each whole input. A path under the temporary or the home directory shows as `<tmp>/` or `<home>/` with `.../` for its directories (`"No hit under <tmp>/.../app."`), in `value` too, so the report is the same on every machine. `EXCEPTIONS` gives one line for each error and the place that raised it, with how many inputs raised it and one of them. `--verbose` also prints the input that took each covered arm.

The emitted spec pins each return value and each error:

```sh
cat shipping_spec.rb
```

```ruby
# frozen_string_literal: true

# Generated by branchout 0.2.0. Characterization specs for discovered inputs.
# target: shipping.rb
# entry: Shipping.fee

require_relative "./shipping.rb"

RSpec.describe Shipping do
  describe ".fee" do
    it "raises ArgumentError when weight is -1" do
      # covers:
      #   line 3: unless weight.positive? -> then
      expect { described_class.fee(-1) }.to raise_error(ArgumentError, "weight must be positive")
    end

    it "raises ArgumentError when weight is -2" do
      # covers:
      #   line 3: unless weight.positive? -> then
      expect { described_class.fee(-2) }.to raise_error(ArgumentError, "weight must be positive")
    end

    it "raises ArgumentError when weight is 0" do
      # covers:
      #   line 3: unless weight.positive? -> then
      expect { described_class.fee(0) }.to raise_error(ArgumentError, "weight must be positive")
    end

    it "returns 5 when weight is 1" do
      # covers:
      #   line 3: unless weight.positive? -> else
      #   line 5: weight <= 2 ? 5 : 5 + (weight - 2) * 2 -> then
      #   line 6: express ? base * 2 : base -> else
      expect(described_class.fee(1)).to eq(5)
    end

    it "returns 7 when weight is 3" do
      # covers:
      #   line 3: unless weight.positive? -> else
      #   line 5: weight <= 2 ? 5 : 5 + (weight - 2) * 2 -> else
      #   line 6: express ? base * 2 : base -> else
      expect(described_class.fee(3)).to eq(7)
    end
  end
end
```

```sh
rspec shipping_spec.rb
```

```text
.....

Finished in 0.00334 seconds (files took 0.07131 seconds to load)
5 examples, 0 failures

```

Next, close the frontier. Write an input that takes the missing arm into an inputs file, and run the same command with `--inputs`:

```sh
cat > inputs.json <<'JSON'
{"inputs": [{"args": [3], "kwargs": {"express": true}}]}
JSON
branchout explore shipping.rb Shipping.fee --inputs inputs.json --emit-tests shipping_spec.rb
```

```text
branchout explore shipping.rb Shipping.fee
covered: 6 of 6 arms by 14 inputs
raised: 3 inputs
tests: shipping_spec.rb

FRONTIER
(none: every arm ran, which does not mean each value is right; check RETURNED)

RETURNED (coverage does not check a value; compare each with what the method should return)
returns 5 for [1]
returns 14 for {"args":[3],"kwargs":{"express":true}}

EXCEPTIONS
ArgumentError at shipping.rb:3 raised by 3 inputs, such as [-1]: weight must be positive

BOUNDARIES (each comparison in the counted code, listed whether or not an input made both sides equal; coverage does not see which did)
shipping.rb:5:18 <= in `weight <= 2`

Pass --verbose for every covered arm and the run settings.
```

```sh
rspec shipping_spec.rb --format documentation
```

```text
Shipping
  .fee
    raises ArgumentError when weight is -1
    raises ArgumentError when weight is -2
    raises ArgumentError when weight is 0
    returns 5 when weight is 1
    returns 14 when weight is 3 and express is true

Finished in 0.00228 seconds (files took 0.07051 seconds to load)
5 examples, 0 failures
```

Every arm is covered now. The emitted spec keeps each input of the inputs file, and one input for each other arm and each error. If none of these selects an input, it keeps one completed call from the search, preferring a repeatable result. Keep the spec beside the code: it fails when the method's behavior changes. A coding agent runs the same loop: it reads `FRONTIER`, appends an input, and reruns. [skills/branchout/SKILL.md](skills/branchout/SKILL.md) is that procedure.

## Install

Ruby 3.3 or newer. Exploring uses Coverage, Prism, and json from the standard library. `gem install branchout` installs the `branchout` command. In a project with a Gemfile, add `gem "branchout", group: :test, require: false` instead and run `bundle exec branchout`. A checkout of this repository works too: run `ruby bin/branchout`, or put `bin` on `PATH`. Emitted minitest files run under `ruby`. Emitted RSpec files need the `rspec` gem. Outside a bundle, `bin/branchout` activates the newest installed prism that every installed gem accepts, so a target that requires minitest 6 (prism ~> 1.5) still loads when a newer prism is installed.

Install the [branchout skill](skills/branchout/SKILL.md) with the [`skills`](https://github.com/vercel-labs/skills) CLI (Node.js 22.20 or later). This repository is private, so these commands need GitHub access.

```sh
npx skills add meganemura/branchout
```

```sh
npx skills add meganemura/branchout --skill branchout
```

```sh
npx skills add meganemura/branchout -g
```

```sh
npx skills add meganemura/branchout -a cursor
```

`--skill` selects this skill, `-g` installs it for every project, and `-a` targets one agent.

To copy or symlink it instead:

```sh
mkdir -p .agents/skills
ln -s /path/to/branchout/skills/branchout .agents/skills/branchout
```

`.claude/skills/` and `.cursor/skills/` work the same way.

**branchout 0.3.0 and later** bundle the skill and offer [Rails Hyperdrive](https://github.com/rails-hyperdrive/rails-hyperdrive) companion installation. For Rails apps bundling branchout, `bin/rails hyperdrive:init` installs it to `.claude/skills/branchout/SKILL.md`.

## Limits

- The target runs. Its stdout and stderr, at load time and in each call, are discarded. Files, globals, and the network are not sandboxed.
- An input that raised `FrozenError` and ran again with unfrozen Strings ran in the same process as its first run, after it. A global, a class variable, or a file that the first run changed is not undone.
- The target loads into branchout's own process. A target or `--require` file that loads another checkout of branchout is refused, because it would replace the tool's classes. To explore branchout's own code, run that checkout's `bin/branchout`. When an argument names one of its own files, it sets coverage up before it loads itself, so that coverage measures the file without loading it again. A file that loaded before coverage was set up, such as one of Ruby's own library, is refused: loading it again would define its classes a second time, and an object built from the first ones would no longer be one of them.
- The entry must be defined in the target file, under its constant or under a superclass declared in the same file. An inherited entry follows the subclass's overrides, as Ruby does.
- A method that depends on time, randomness, or I/O will not produce a stable report.
- A value that holds itself, such as a node whose parent is itself, is checked by its class at each place where it reaches itself again (`returns [1, an Array]`).
- A value the method reads from `ENV`, such as `DATABASE_URL`, is pinned as this shell's value, and the emitted test fails where the variable is set otherwise. Give every input that reads it the same `before` that sets or deletes it, which each emitted test repeats: a `before` on one input also changes the variable for the later inputs of the run. Restore the variable after each emitted test (`around` in RSpec, `teardown` in minitest), so the rest of the suite does not see the change.
- A path is a set of arms, not an order. `&&`, `||`, `||=`, and `&&=` are not arms; `OPERATORS` lists them. `while` and `until` record a body arm; a condition that ran but did not enter the body is recovered from the line count.
- A modifier `unless` can put `then` and `else` at the same location. The arm name in the id distinguishes them.
- Only a bare call, a `self.` call, and a call on a bare `new(...)` in the same file are followed. An Enumerable method called that way, such as `select(&:ok?)` in a class that includes `Enumerable`, reaches the `each` the file defines. A call on another receiver, such as `Other.new.check(x)`, is not. When the entry reaches no arm, `explore` warns on stderr; target the method that branches instead. `--emit-tests` still pins each input's return value or error.
- `--timeout` uses `Timeout.timeout`, which does not stop every block, such as a C call that never checks for interrupts.
- An unsatisfiable condition stays on the frontier. In `examples/arithmetic.rb`, `x == 114514 && x == 0` is one.
- The [random and mutation domains](docs/cli/README.md) are narrow on purpose.
- Coverage is process-global. Run the CLI in its own process.

## Development

These commands are for a source checkout.

```sh
bundle install
ruby test/run_all.rb
bundle exec rspec spec/generated
```

`test/run_all.rb` loads `test/test_*.rb` and `test/generated/*_test.rb`. The property tests use hegeltest, which needs Ruby 3.4 or newer. On Ruby 3.3, run `BUNDLE_WITHOUT=property bundle install`, and they report one skip. `spec/generated/` is the emitted RSpec for `examples/`. Coverage is process-global, so each CLI test runs branchout in a process of its own, forked from a preloaded server where fork exists.

The gem ships RBS signatures in `sig/`. They are written from the type comments in `lib/`:

```sh
bundle exec rbs-inline --output=sig/generated lib
bundle exec steep check
```

## License

MIT

---

[Japanese](README.ja.md)
