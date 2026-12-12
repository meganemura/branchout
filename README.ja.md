# branchout

English: [README.md](README.md).

branchout はさまざまな入力で Ruby のメソッドを実行し、一度も通らなかった分岐を示す。
さらに、現在の振る舞いをテストで確認できるように、RSpec または minitest のテスト例を生成する。

- [コマンドと入力ファイル](docs/cli/README.ja.md)
- [テストスイートへの組み込みと探索候補の決め方](docs/exploration/README.ja.md)

## Rails アプリでのクイックスタート

この手順では、RSpec とファクトリでテストしている Rails アプリに branchout を足し、モデルのメソッドを 1 つ探索する。
探索はスイートの中で、アプリを起動し、テスト用のデータベースを使って動く。

最初の対象には、`if`、`unless`、`case` の腕が 2 個から 5 個あり、値を返すモデルのメソッドを選ぶ。
そのモデルにはファクトリがあるとよい。
最近のコミットが変えたメソッドから始めるのもよい。
`git log -5 --oneline -- app/models` がそのコミットを並べる。

1. Gemfile の test グループに gem を足し、インストールする。

```ruby
group :test do
  gem "branchout", require: false
end
```

```sh
bundle install
```

2. メソッドを探索するスペックファイルを 1 つ書く。
`Loan`、`approve`、ファクトリの呼び出し、引数、2 つのファイル名を自分のものに置き換える。
レシーバと各引数は、文字列に入れた Ruby のソースである。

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

1 行目は、`rails_helper` がアプリを起動する前にカバレッジを始める。
そのため branchout はモデルのファイルの腕を数えられる。
ヘルパーが SimpleCov を始めていても、そのままでよい。
この実行では branchout がカバレッジを引き継ぐ。
`BRANCHOUT` がなければこの例は飛ばされるので、ファイルはスイートに置いたままにできる。
各入力はロールバックされるセーブポイントの中で動くので、ほかの入力が書いた行は見えない。
素の `create` や `build` は、スイートの設定に `FactoryBot::Syntax::Methods` が含まれていることを前提にする。
含まれていなければ `FactoryBot.create(:loan)` と書く。
メソッドが動く前に入力自身の Ruby が例外を出すと、explore はその入力を示して止まる。
そのため入力の例外がメソッドの振る舞いとして固定されることはない。

3. 実行する。

```sh
BRANCHOUT=1 bundle exec rspec spec/models/loan_explore_spec.rb
```

### 出力の例

次の出力は小さなサンプルアプリのものである。
メソッドは次のとおり。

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

1 件の入力が 6 個の腕のうち 3 個を通った。
`FRONTIER` の下の各行は、どの入力も通らなかった腕で、そのファイル、行、列と、腕を通るために入力がすべきことを言う。
`nearest` は最も近づいた入力なので、それを写して行の言うとおりに変える。
`OPERATORS` は、カバレッジが両辺を数えない `&&` を示す。
その左辺を真にする入力と偽にする入力を与える。
`BOUNDARIES` は `<`、`<=`、`>`、`>=` を 1 つずつ示す。
両辺を等しくする入力がなくてもすべての腕は通れるが、`>` と `>=` を見分けるのはその値だけなので、そうした入力を与える。
この一覧はソースから作るので、入力が両辺を等しくしたあとも比較は一覧に残る。
この実行は `spec/models/loan_approve_spec.rb` も書いた。
これは各入力が返した値を固定する。

### 次に、フロンティアを閉じる

`FRONTIER` のエントリごとに入力を 1 件足し、手順 3 をもう一度実行する。
サンプルアプリでは、借り手の限度額は 20,000 セントである。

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

これですべての腕を通った。
これは各腕が動いたことしか言わないので、`RETURNED` の各行を、メソッドがすべきことと見比べる。
ここでは、各ローンが状態と金額に合った答えを得ている。
書き出したスペックは、`BRANCHOUT` なしで、ほかのスペックと同じように動く。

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

書き出したスペックをコミットする。
メソッドが返す値が変わると、このスペックは失敗する。
探索のスペックは次の回のために残しても、消してもよい。
コーディングエージェントも同じループを回す。
`FRONTIER` を読み、入力を足し、再実行する。
その手順は [skills/branchout/SKILL.md](skills/branchout/SKILL.md)（英語）にある。
`Branchout.explore` のすべてのオプションは [テストスイートの中で使う](docs/exploration/README.ja.md#テストスイートの中で使う) にある。

## アプリなしで試す

CLI は、アプリなしで読み込めるメソッド（`lib/` の下のモジュールなど）を、そのファイルから探索する。

gem と、それが書くスペックを実行する RSpec を入れる。

```sh
gem install branchout rspec
```

空のフォルダに、分岐がいくつかあるメソッドを書く。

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

探索して、スペックを書き出す。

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

branchout は、メソッド自身のリテラルとシード付きの標本から 13 件の入力を作って実行した。
それらは 6 本の腕のうち 5 本を通った。
`FRONTIER` は、どの入力も通らなかった腕である。
ここでは `express` が一度も真にならなかった。
`nearest` のような入力で、`express` を真にするものを足す。
`RETURNED` は、各入力が返した値を、値ごとにまとめて示す。
カバレッジは入力が通った腕を数えるだけで、値は確かめない。
それぞれの行を、メソッドが返すべき値と見比べる。
1 行に収まらない Hash、Array、Struct、Data は、要素数かクラス名の最後の部分を示す（その部分が 1、2 文字なら名前全体で、`an A::S`）。
続けて、同じ要素数やクラスのほかの値と見分けられる葉を、入れ子の葉も含めて示す（`returns a Hash with items[0].name: "apple", items[0].cents: 100, count: 2, ...`）。
収まらない String は、それだけでも葉としても、先頭を残し、先頭をいちばん長く共有する String と分かれるところを示す（`returns "step \"make-user\"...no item is known to have equaled the expected v...`）。
Ruby リテラルの無い部分は、`Time` やレコードなど、そのクラスで示す。
値は、書き出すテストが固定する形でまとめる（`returns Plans::Plan.new(edits: [[an Object, "def a = 1"]], names: ["a"])`）。
入力ファイルの入力が 1 行に収まらないときは、そのファイルでの位置で示す（`inputs[3]`）。
`--json` は、値全体を Ruby（`value`）で示し、リテラルの無い部分はそのクラスで書く。
入力全体もそのまま示す。
一時ディレクトリやホームディレクトリの下のパスは、`<tmp>/` や `<home>/` で始め、その下のディレクトリを `.../` で示す（`"No hit under <tmp>/.../app."`）。
`value` でも同じなので、レポートはどのマシンでも同じになる。
`EXCEPTIONS` は、例外とそれを出した場所ごとに 1 行で、出した入力の件数とその 1 件を示す。
`--verbose` を付けると、通った各腕の入力も表示する。

書き出したスペックは、各戻り値と各例外を固定する。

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

次に、フロンティアを閉じる。
足りない腕を通る入力を入力ファイルに書き、同じコマンドを `--inputs` 付きで実行する。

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

これですべての腕を通った。
書き出したスペックは、入力ファイルの入力をすべて残し、それ以外は腕ごと、例外ごとに 1 件の入力を残す。
どれにも該当しないときは、探索で完了した呼び出しから、結果が再現するものを優先して 1 件を残す。
スペックはコードの横に置いておく。
メソッドのふるまいが変わると失敗する。
コーディングエージェントも同じループを回す。
`FRONTIER` を読み、入力を足し、再実行する。
その手順は [skills/branchout/SKILL.md](skills/branchout/SKILL.md)（英語）にある。

## インストール

Ruby 3.3 以降。探索に使うのは標準ライブラリの Coverage、Prism、json である。`gem install branchout` で `branchout` コマンドが入る。Gemfile のあるプロジェクトでは、代わりに Gemfile に `gem "branchout", group: :test, require: false` を書いて `bundle exec branchout` を実行する。このリポジトリのチェックアウトでも動く。その場合は `ruby bin/branchout` を実行するか、`bin` を `PATH` に置く。出した minitest は `ruby` で実行する。出した RSpec には `rspec` gem が要る。バンドルの外では、`bin/branchout` は入っているどの gem も受け入れる prism のうち最も新しいものを有効にする。そのため、より新しい prism が入っていても、minitest 6 (prism ~> 1.5) を require するターゲットは読み込める。

[branchout スキル](skills/branchout/SKILL.md)（英語）は [`skills` CLI](https://github.com/vercel-labs/skills)（Node.js 22.20 以降）で入れる。このリポジトリは private なので、GitHub へのアクセスが要る。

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

`--skill` はこのスキルだけ、`-g` は全プロジェクト向け、`-a` は対象エージェントを指定する。

コピーまたはシンボリックリンクでも入れられる。

```sh
mkdir -p .agents/skills
ln -s /path/to/branchout/skills/branchout .agents/skills/branchout
```

`.claude/skills/` と `.cursor/skills/` でも同じ。

**branchout 0.3.0 以降**の gem はスキルを同梱し、[Rails Hyperdrive](https://github.com/rails-hyperdrive/rails-hyperdrive) の companion としての導入に対応する。
branchout を bundle している Rails アプリでは、`bin/rails hyperdrive:init` がスキルを `.claude/skills/branchout/SKILL.md` に入れる。

## 限界

- 対象は実際に実行される。対象の標準出力と標準エラーは、ロード時も呼び出しごとにも捨てる。ファイル、グローバル、ネットワークはサンドボックスしない。
- `FrozenError` を起こして凍結していない String でもう一度実行した入力は、1 回目の後に同じプロセスで動く。1 回目の実行が変えたグローバル、クラス変数、ファイルは元に戻らない。
- 対象は branchout と同じプロセスに読み込まれる。
  別のチェックアウトの branchout を読み込む対象や `--require` のファイルは、ツール自身のクラスを置き換えるので拒否する。
  branchout 自身のコードを調べるときは、そのチェックアウトの `bin/branchout` を使う。
  引数がツール自身のファイルを指すとき、ツールは自分を読み込む前に coverage を準備する。
  そのため、そのファイルを読み込み直さずに coverage が測れる。
  coverage の準備より前に読み込まれたファイル、たとえば Ruby 自身のライブラリは拒否する。
  読み込み直すとクラスが二度定義され、最初のクラスで作ったオブジェクトがそのクラスのものでなくなるからである。
- 入口は対象ファイルの中で、その定数か、同じファイルで宣言したスーパークラスの下に定義されていなければならない。
  継承した入口は、Ruby と同じくサブクラスの上書きを追う。
- 時刻、乱数、I/O に依存するメソッドは、同じ入力でもレポートが揃わない。
- 親が自分自身であるノードのように自分を含む値は、自分にまた行き着く各箇所をクラスで確かめる（`returns [1, an Array]`）。
- メソッドが `ENV` から読む値は、`DATABASE_URL` など、このシェルの値で固定する。
  その変数を別の値にした場所では、書き出したテストが落ちる。
  その変数を読む入力すべてに、変数を設定するか消す同じ `before` を付ける。
  書き出した各テストも同じことをする。
  1 件の入力の `before` は、その実行で後に続く入力の変数も変える。
  書き出した各テストのあとで変数を元に戻す（RSpec では `around`、minitest では `teardown`）。
  戻さないと、スイートの残りが変わった値を見る。
- 経路は腕の集合であり、順序ではない。`&&`、`||`、`||=`、`&&=` は腕にならず、`OPERATORS` に挙がる。`while` と `until` が記録するのは本体の腕で、条件は実行されたが本体に入らなかったことは行カウントで補う。
- 修飾子の `unless` は then と else が同じ位置になることがある。id の腕名で区別する。
- 追うのは同じファイルの裸呼び出し、`self.` 呼び出し、裸の `new(...)` に対する呼び出しだけである。
  `Enumerable` を include したクラスの `select(&:ok?)` のように、そうして呼んだ Enumerable のメソッドは、そのファイルが定義する `each` まで追う。
  `Other.new.check(x)` のような別のレシーバーへの呼び出しは追わない。
  入口がどの腕にも届かないとき、`explore` は stderr に警告を出す。
  この場合は分岐するメソッドを対象にする。
  それでも `--emit-tests` は入力ごとの戻り値または例外を固定する。
- `--timeout` は `Timeout.timeout` を使うので、割り込みを確かめない C の呼び出しのように、止められないブロックがある。
- 充足できない条件はフロンティアに残る。`examples/arithmetic.rb` の `x == 114514 && x == 0` がそれである。
- [ランダム生成と変異の範囲](docs/cli/README.ja.md)は意図的に絞っています。
- Coverage はプロセス全体で 1 系統である。CLI は別プロセスで実行する。

## 開発

次のコマンドはソースのチェックアウト用である。

```sh
bundle install
ruby test/run_all.rb
bundle exec rspec spec/generated
```

`test/run_all.rb` は `test/test_*.rb` と `test/generated/*_test.rb` を読み込む。
プロパティテストは hegeltest を使うので、Ruby 3.4 以上が要る。
Ruby 3.3 では `BUNDLE_WITHOUT=property bundle install` とし、プロパティテストはスキップ 1 件になる。
`spec/generated/` は `examples/` から出した RSpec である。Coverage はプロセス全体で 1 系統なので、CLI のテストは branchout をそれぞれ別のプロセスで動かす。
fork が使えるときは、branchout を読み込み済みのサーバーから fork する。

gem は `sig/` に RBS のシグネチャを含む。
シグネチャは `lib/` の型コメントから書き出す。

```sh
bundle exec rbs-inline --output=sig/generated lib
bundle exec steep check
```

## ライセンス

MIT
