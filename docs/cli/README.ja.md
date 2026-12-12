# コマンドと入力ファイル

[branchout](../../README.ja.md)

## CLI リファレンス

テストを足しているエージェントは、腕が未達であることまではカバレッジで分かる。どの比較で外れたか、どの入力が決定のいちばん近くまで届いたかは分からない。branchout はそのフロンティアを、条件と、腕を選ぶ向きと、決定に届いた最も近い入力とともに出す。エージェントは入力を足して同じコマンドを再実行する。branchout は入力ファイルを書き換えない。探索が終わると、発見した戻り値または例外を固定する minitest か RSpec を書く。

方法はコンコリックテスト（[DART](https://doi.org/10.1145/1065010.1065036)、[CUTE](https://doi.org/10.1145/1094811.1094816)）と、[ConcoLLMic](https://concollmic.github.io/) のような LLM が導くコンコリックに沿う。branchout はコンコリックテストに着想を得ているが、記号制約は解かない。次の入力は、エージェントが分岐フロンティアから提案する。

このリポジトリのチェックアウトでは、`ruby bin/branchout` が `branchout` と同じコマンドを実行する。
種ファイルの入力は `[0]` の 1 件である。
`--verbose` はレポート全体を出す。
動いた戦略の実行の設定と件数のあとに、`COVERED`（各腕を通った入力）、`FRONTIER`（どの入力も通らなかった各腕と、`nearest` が通った腕の `path`）、`RETURNED`（各値と、それを返した入力）、`EXCEPTIONS`（例外を出した入力ごとに 1 件）、`--timeout` を超えた呼び出しがあるときの `TIMED OUT`、`after` を持つ入力があるときの `AFTER`（読んだ値ごとに、それを読んだ入力）、`NOT COUNTED`、`OPERATORS`、`BOUNDARIES` が続く。
付けないときのレポートは、件数と、入力が届いた `FRONTIER` の腕を、変えるべき `nearest` の入力の下に 1 行ずつと、どの入力も届かなかった決定ごとに 1 行と、返した値ごとに 1 行と、例外とそれを出した場所ごとに 1 行を残す。
[アプリなしで試す](../../README.ja.md#アプリなしで試す) の出力がその形である。
`--json` は、レポート全体のすべての項目を持つ。

```sh
ruby bin/branchout explore examples/magic_value.rb MagicValue.classify \
  --inputs examples/inputs/magic_value.seed.json \
  --strategy inputs \
  --random 0 \
  --seed 1 \
  --verbose
```

```
branchout explore
target: examples/magic_value.rb
entry: MagicValue.classify
strategies: inputs
timeout: 1
inputs_ran: 1
executions: 1
arms_covered: 1
arms_total: 2
exceptions: 0
callees_not_counted: 0
operators_not_counted: 0
boundaries_not_counted: 0

COVERED
id: if@5:4/else@8:6
loc: examples/magic_value.rb:8:6
cond: x == 114514
sense: cond-false
input: [0]

FRONTIER
id: if@5:4/then@6:6
loc: examples/magic_value.rb:6:6
cond: x == 114514
sense: cond-true
parent: reached
nearest: [0]
path: if@5:4/else@8:6

RETURNED
returns: :ordinary
input: [0]

EXCEPTIONS
(none)

NOT COUNTED
(none)

OPERATORS
(none)

BOUNDARIES
(none)
```

`cond: x == 114514` の `sense: cond-true` が、`[0]` では通らなかった腕である。`[114514]` を足して同じコマンドを再実行する。`examples/inputs/magic_value.json` がそのファイルで、`arms_covered: 2`、`FRONTIER` は `(none)` になる。

`ENTRY` は `Const.method` か `Const#method`。
`module_function` のメソッドと、`extend self` したモジュールのメソッドは `Const.method` で指定する。
`Const#method` では、入力ごとに `Const.new` で新しいレシーバーを作る。
`initialize` が引数を取るときは、各入力の `new` に入力と同じ形で書く。
`{"args": [5], "new": [10]}` は `Const.new(10).method(5)` を呼ぶ。
キーワードだけを渡す `new` は `args` を省ける。
`{"args": [5], "new": {"kwargs": {"main": 1}}}` は `Const.new(main: 1).method(5)` を呼ぶ。
メソッドが読む状態が `new` のあとの呼び出しで決まるときは、その呼び出しを順に `setup` へ書く。
`{"args": [], "setup": [{"method": "add", "args": ["apple", 3]}]}` は、新しいレシーバーで `add("apple", 3)` を呼んでからメソッドを呼ぶ。
各ステップは `method`、`args`、`kwargs`、`block` を取る（`{"method": "start", "args": ["r1"], "block": "{ hold.pause(:read); :end }"}`）。
`setup` があるときは、`new` で作ったレシーバーにも出力するテストと同じ名前が付くので、ステップの引数とブロックからそのレシーバーを読める。
カバレッジが数えるのはメソッドの呼び出しだけで、`new` と `setup` は数えない。
対象ファイルが `initialize` を定義していれば、`mutate` と `random` はその引数から `new` も埋める。
`--entry ENTRY` は位置引数の代わりになる。

探索中は `--strategy inputs --random 0` とし、`--seed` は固定する。新しく覆われた腕は、足した入力だけから来る。探索手順は [skills/branchout/SKILL.md](../../skills/branchout/SKILL.md) にある。

| フラグ | 既定 | 意味 |
| --- | --- | --- |
| `--inputs PATH` | なし | 入力の JSON ファイル |
| `--require PATH` | なし | ターゲットより先に PATH を読み込む。ライブラリの残りが要るターゲットに使う。繰り返し指定できる。PATH のディレクトリはロードパスの末尾、gem の後に入るので、`lib/name.rb` は `require "name/part"` でき、`config/environment.rb` の隣の `config/puma.rb` が puma gem を隠さない。作業ディレクトリの下にファイルがない PATH は、`ruby -r` と同じく機能名として読む。`--require shop -I lib` は `lib/shop.rb` を読み込み、どの `-I` ディレクトリにもない名前はロードパスから探す。出力するテストも PATH を読み込む |
| `-I DIR` | なし | 探索中、`ruby -I` と同じく DIR をロードパスに入れる。繰り返し指定できる。`--require-by-name` を付けると、DIR の下のファイルは DIR からの名前で読み込む。`app/models` の下の Rails のモデルなどに使う |
| `--seed N` | `0` | 乱数の種 |
| `--random N` | `16` | ランダム標本の個数 |
| `--mutate-cap N` | `256` | リテラル変異の予算 |
| `--strategy LIST` | `inputs,mutate,random` | 戦略をカンマ区切りで、下の表の順に実行する |
| `--timeout SEC` | `1` | 入力 1 件の制限時間。0 より大きいこと。これを超えた呼び出しは、どの戦略が作った入力でも `EXCEPTIONS` ではなく `TIMED OUT` に載り、腕を数えず、書き出すテストも固定しない |
| `--verbose` | オフ | テキストのレポート全体を出す。実行の設定、通った腕すべて、フロンティアの各腕の `path` を含む。`explore` のみ。`--json` は常にそのすべてを含むので、一緒に指定すると断る |
| `--json` | オフ | テキストの代わりに JSON を標準出力へ出す |
| `--json-out PATH` | | JSON レポートを書く |
| `--md-out PATH` | | `--verbose` が出すテキストレポートを Markdown で書く |
| `--emit-tests PATH` | | 特徴づけテストを書く。`explore` のみ |
| `--format NAME` | `minitest` | `minitest` か `rspec`。`--emit-tests` が要る。省くと、パスが `_spec.rb` で終わるときだけ RSpec |
| `--pin-keys LIST` | | キーのカンマ区切り。戻り値の Hash はこのキーだけを固定する（minitest は `slice`、RSpec は `include`）。後からキーが増えてもテストは落ちない。`--emit-tests` が要る |
| `--require-by-name` | オフ | 出力するテストは `--require` のファイルと対象を、ロードパス経由で `require` する。名前は、そのファイルを含む最初の `-I` ディレクトリか `--require` ファイルのディレクトリから作る（`require "shop/cart"`）。どちらもないときは、対象より上で最も近い `lib` ディレクトリか、対象自身のディレクトリから作る。どのディレクトリにも入らないファイルはパスで読み込み、その上のコメントと標準エラーの 1 行がそう伝える。require の上の `# Load path: -I lib` というコメントが、テストに要るロードパスのディレクトリを示す。RSpec のファイルは、rspec が自分で入れる `spec` と `lib` を挙げない。`--emit-tests` が要る。`.jitcatch` ディレクトリの下に出すテストは、このフラグがなくてもこうなる。jitcatch はそのテストを各チェックアウトにコピーし、rerun の行は書いた場所から読み込むので、`require_relative` では場所ごとに別のファイルを読み込むからである |
| `--entry ENTRY` | 位置引数 | `Const.method` か `Const#method` |

終了ステータスは、コマンドが終わったときに 0 で、レポートの中身は問わない。
使い方か入力の誤りでは 1 で、標準エラーに `branchout: ...` と出す（`branchout: unknown option --bogus`）。

| 戦略 | 実行するもの |
| --- | --- |
| `inputs` | 入力ファイルの各エントリ。canonical JSON が同じものは捨てる |
| `mutate` | ソースのリテラルを各引数スロットへ入れる。整数には `0`、`1`、`-1`、リテラル±1 も含む。浮動小数には `0.0`、`1.0`、`-1.0`、±1 も含む。文字列には `""`、`"a"`、末尾 1 文字を落としたリテラル、リテラルに `"1"` を足したものも含む。先頭 2 つの位置引数が数値のときは、そのスロットの直積も作り、`--mutate-cap` で切る。文字列リテラルは連結しない。リテラルはエントリと、それが同じファイルで呼ぶ各メソッドから集める。ファイルがリテラルを入れる定数（`HOLD = "sanctions"`）はそのリテラルとして数える。スロットの型も同じメソッドから決める。ヘルパーに渡した引数は、ヘルパーが受けた引数をどう使うかで型が決まる（`def held?(text) = text == HOLD` に `held?(reason)` と渡すと `reason` は String になる）。`doc["key"]` や `doc.dig(:key)` は `doc` を Hash にする |
| `random` | 種つきの Park-Miller。整数は -3..12。文字列は長さ 0..3、文字は `abc01.-` |

```sh
ruby bin/branchout baselines examples/magic_value.rb MagicValue.classify \
  --inputs examples/inputs/magic_value.json \
  --seed 1 --random 40
```

`baselines` は `random`、`mutate`、`agent`（入力ファイルだけ）を別々の行で実行する。random と mutate の行は入力ファイルを実行しない。この対象では、`random` が 15 件を実行して 2 腕のうち 1 腕、`mutate` が 6 件で両腕、`agent` が 2 件で両腕を覆う。

入力ファイルは種 1 件から始める。

```json
{
  "inputs": [
    {"args": [0]}
  ]
}
```

エントリは配列だけでもよい。
キーワードは `kwargs` に、コンストラクタ引数は `new` に、レシーバーの状態を作る呼び出しは `setup` に書く。
保存済みのレコードのように `new` では作れないレシーバーは、`receiver` に Ruby で書く（`{"receiver": {"ruby": "Factories.loan(3)"}, "args": [{"ruby": "loan.amount"}]}`）。
レシーバーには、出力するテストと同じ名前（クラス名のスネークケース）が付くので、引数、`setup`、`block` からそのレシーバーを読める。
`before` の Ruby は、レシーバーと引数より前に、その入力のセーブポイントの中で動き、クラスメソッドが探す行のようにメソッドが読むものを作る（`{"before": {"ruby": "FactoryBot.create(:part, sku: \"A\")"}, "args": ["A"]}`）。
RSpec はそれを入力の context の `before` として書き、minitest は呼び出しの前の行として書く。どちらも各行を字下げする。
ただし `<<` と `<<-` のヒアドキュメントの本文と終端は元の桁のまま書くので、ヒアドキュメントは終わり、その文字列も変わらない。
複数行の `before` は、兄弟の入力と違う行で名前を付け、呼び出しは違うキーワードで名前を付ける（`after FactoryBot.create(:membership) with enabled: false`）。
`tap` や `then` でブロックを動かす Ruby の引数は、兄弟の入力とブロックが違うとき、そのブロックで名前を付ける（`when fact.tap { Parts.rows.replace(["A"]) }`）。
そうする `before` も同じように名前を付ける（`after FactoryBot.create(:part).tap { |p| p.update!(size: 1) }`）。
呼び出しで名前を付ける `before` の名前が 80 文字を超えるときは、兄弟のそれぞれと見分けられる最少のキーワードとブロックだけを残す（`after FactoryBot.create(:part) with code: "B"`）。
それでも 80 文字を超える文の中の 30 文字を超えるブロックは、兄弟のブロックと分かれる所で切る（`when fact.tap { ...long piece', 2]) }`）。
`new`、`receiver`、`setup`、`kwargs`、`block`、`before`、`after` のどれかがあるエントリは、位置引数のない呼び出しなら `args` を省ける（`{"receiver": {"ruby": "FactoryBot.build(:user)"}}`）。
型推論が違うときは、`"types"` に位置引数 1 つにつき `int`、`float`、`string`、`array`、`hash`、`bool` のいずれかを置く。
既定値が `[]`、`{}`、`true`、`false` の引数はその型になる。
`bool` の引数には、変異とランダムサンプリングが `false` と `true` の両方を試す。
`meta` のような他のトップレベルキーは無視する。
各エントリの `note` には、その入力を選んだ理由をすぐ横に書ける。
`note` は呼び出しには加わらず、入力の名前になる。
既定のレポートの各節と、`explore` を止めるエラーは、長い入力を位置と `note` で示す（`inputs[9] (one save)`）。
ただし FRONTIER の `nearest:` の行は、貼り付けられるように入力をそのまま示す。
`--json` は入力に `note` を添え、minitest のテスト名は `note` の語から作り（`test_one_save_returns_array_of_1`）、RSpec の例は結果のあとに `note` を括弧で書く（`returns 1 (one save)`）。
ラテン文字も数字もない `note` からは名前の語ができないので、minitest はその入力を値で名づける。
エントリの `pin_keys`（`{"args": [3], "pin_keys": ["tax"]}`）は、その入力のテストに限って `--pin-keys` の代わりになる。
`"pin_keys": []` は、その Hash を丸ごと固定する。
レコードや例外のように JSON で書けない値は、`{"ruby": "..."}` に Ruby で書く。
`--require` したファイルのファクトリを呼ぶことが多い（`{"args": [{"ruby": "Factories.loan(3)"}]}`）。
呼び出しごとにトップレベルで評価し直し、出力するテストは書いたとおりに写す（`Lending.approve(Factories.loan(3))`）。
メソッドが受け取るブロックは、波かっこで `block` に書く（`{"args": [5], "block": "{ |amount| amount > 2 }"}`）。
キーが `"ruby"` 1 つだけの Hash 引数も Ruby で書く（`{"ruby": "{\"ruby\" => \"3.4\"}"}`）。
出力するテストのプロジェクト（テストより上で最も近い、`Gemfile`、gemspec、`.git` ファイル、`.git/HEAD` ファイルのいずれかがあるディレクトリ）の下のパスを指す String は、テスト自身のディレクトリから書く（`File.expand_path("../fixtures/files/rates.csv", __dir__)`）。
そのためテストは、jitcatch のコピーを含め、プロジェクトのどのチェックアウトでも通る。
テストの名前と説明は、プロジェクトのルートからのパス（`spec/fixtures/files/rates.csv`）で書く。
プロジェクトの外で、一時ディレクトリかホームディレクトリの下にあるパスは書いたとおりに残し、標準エラーがそのパスを示す。
実在するパスなら、そのテストはこのマシンでしか通らないからである。
実在しないパスでも、テストにこのマシンのディレクトリが残るからである。
そうしたパスは、たとえば `spec/fixtures/files` のようにプロジェクトの下に置く。
戻り値やエラーメッセージがプロジェクトの下のパスを含むときも、プロジェクトのルートをテスト自身のディレクトリから書く（`"No such file or directory @ rb_sysopen - #{File.expand_path("..", __dir__)}/spec/fixtures/none.csv"`）。
プロジェクトの外にあるこのマシンのパスを含むときは書いたとおりに残し、標準エラーがそのパスを示す。
テストの名前と説明は、一時ディレクトリかホームディレクトリの下のパスをファイル名だけで書くので、どのマシンでも同じになる。
エントリは末尾へ足す。
消したり並べ替えたりしない。

状態を変えるメソッドでは、戻り値はそのメソッドがすることの半分でしかない。
残りの半分は `after` で読む。
`after` は Ruby の式 1 つで、呼び出しが値を返したあとにも例外を出したあとにも、その入力のスコープで動く。
そのため、出力するテストがレシーバーに付ける名前でレシーバーを読める。
エントリに書くか、ファイルの先頭に書いてすべての入力に使う。
エントリ自身の `after` はファイルのものに代わり、`mutate` と `random` が作る入力もファイルのものを使う。
スイートの中では、その入力のセーブポイントを巻き戻す前に動く。
quint_driver のチェックアウトで、次のファイルは `QuintDriver::Hold#start` を探索する。
このメソッドはブロックを一時停止まで動かし、それまでその名前を保持する。

```json
{
  "after": {"ruby": "hold.held"},
  "inputs": [
    {"note": "pauses", "args": ["r1"], "block": "{ hold.pause(:read); :written }"},
    {"note": "ends without a pause", "args": ["r1"], "block": "{ :written }"},
    {"note": "raises before a pause", "args": ["r1"], "block": "{ raise \"boom\" }"},
    {"note": "name already held", "args": ["r1"], "block": "{ :again }",
     "setup": [{"method": "start", "args": ["r1"], "block": "{ hold.pause(:read) }"}]}
  ]
}
```

```sh
branchout explore lib/quint_driver/hold.rb 'QuintDriver::Hold#start' --inputs hold.json \
  --strategy inputs --random 0 --seed 1 --emit-tests test/hold_start_test.rb
```

```
branchout explore lib/quint_driver/hold.rb QuintDriver::Hold#start
covered: 5 of 6 arms by 4 inputs
raised: 2 inputs
tests: test/hold_start_test.rb

FRONTIER (add an input like the nearest above each arm, changed as the arm says)
nearest: {"after":{"ruby":"hold.held"},"args":["r1"],"block":"{ :written }"}
lib/quint_driver/hold.rb:71:10 makes `%i[paused done].include?(kind) && answer.is_a?(Array)` false

RETURNED (coverage does not check a value; compare each with what the method should return)
returns :written for inputs[1] (ends without a pause)
returns :read for inputs[0] (pauses)

EXCEPTIONS
ArgumentError at lib/quint_driver/hold.rb:32 raised by {"after":{"ruby":"hold.held"},"args":["r1"],"block":"{ :again }","setup":[{"args":["r1"],"block":"{ hold.pause(:read) }","method":"start"}]}: quint: "r1" is already held; finish it first
RuntimeError at lib/quint_driver/hold.rb:34 raised by {"after":{"ruby":"hold.held"},"args":["r1"],"block":"{ raise \"boom\" }"}: boom

AFTER (what each after read once its call returned or raised; compare each with the state the call should leave)
hold.held is ["r1"] for inputs[3] (name already held), inputs[0] (pauses)
hold.held is [] for inputs[1] (ends without a pause), inputs[2] (raises before a pause)

OPERATORS (coverage does not see which side ran; vary each left side)
lib/quint_driver/hold.rb:70:46 && in `%i[paused done].include?(kind) && answer.is_a?(Array)`

Pass --verbose for every covered arm and the run settings.
```

出力するテストは、`after` が読んだものを値と同じように、値か例外のあとで固定する。
例外を出した呼び出しでは、レシーバーを `assert_raises` の前に作るので、`after` がそれを読める。

```ruby
  def test_raises_before_a_pause_raises_runtime_error
    # covers:
    #   line 32: if held?(name) -> else
    hold = QuintDriver::Hold.new
    error = assert_raises(RuntimeError) do
      hold.start("r1") { raise "boom" }
    end
    assert_equal "boom", error.message
    assert_equal [], hold.held
  end
```

RSpec は、`expect { hold.start("r1") { raise "boom" } }.to raise_error(RuntimeError, "boom")` のあとに、呼び出しが動いた `let` について `expect(hold.held).to eq([])` を書く。
`Hold#run` の中で名前を解放する `rescue` を消しても、`start` は同じ `boom` の `RuntimeError` を出し、`after` だけが失敗する（`Expected: []`、`Actual: ["r1"]`）。
`after` が実行ごとに新しく読む値は固定しない。
Hash は 2 回の実行で同じだったキーだけを残し、標準エラーがそれぞれを示す。
これは戻り値と同じである。
その中のパスは、戻り値のパスと同じように書く。
複数の値は 1 つの Array か Hash として読む（`[cart.items, cart.total]`）。
後置の `if` や 2 つの文は受け付けない。
例外を出す `after` は探索を止め、その入力を示す。
`new` か setup の呼び出しが例外を出したときは、状態を残した呼び出しがないので、`AFTER` はその入力について `read nothing` と示し、テストはこれまでどおりその例外を固定する。
`--json` は読んだ値ごとに `after` の下に `after`、`is`、`value`、`inputs` を持つ。

```sh
ruby bin/branchout explore examples/hidden_bug.rb HiddenBug.scale \
  --inputs examples/inputs/hidden_bug.json \
  --strategy inputs --random 0 --seed 1 \
  --emit-tests spec/generated/hidden_bug_spec.rb \
  --format rspec
```

この実行は 4 腕のうち 4 腕を覆い、`[24,12]` で `ZeroDivisionError`（`divided by 0`）を記録する。出力ファイルは戻り値、または例外クラスとメッセージを固定する。
複数行のメッセージは、発生したときのまま固定する。
各テストの先頭にある `# covers:` の一覧は、その入力が通った腕を 1 行に 1 つずつ示す。
各行は、条件の行番号、書かれたままの条件、通った腕である（`line 20: unless rate.is_a?(Numeric) -> else`、`line 9: elsif tag.start_with?("beta") -> then`）。
三項演算子は式全体を書く（`line 10: label ? :noted : :plain -> then`）。
`case` の腕は、その腕を示す `when`、`in`、`else` の行に置く（`line 6: when 1, 2 then :low`）。
`NameError` と `NoMethodError` は、クラスと見つからなかった名前（`error.name`）で固定する。
Ruby 3.4 でメッセージの文言が変わったためである。
バックトレースのフレーム（`lib/x.rb:3:in 'Box.run'`）を含むメッセージは正規表現で照合し、フレームのラベルだけはどちらの書式でも通す。
Ruby 3.4 はラベルを `` `run' `` から `'Box.run'` に変えたためである。
`raised in:` の行のように、フレームを含む String の戻り値も同じように照合する。
ファイル記述子を含む Errno のメッセージ（`Is a directory @ io_fillbuf - fd:5 ...`）も正規表現で照合し、記述子の番号はどれでも通す。
番号は、それまでにプロセスが開いたファイルで変わるためである。
`Set` は要素で固定し（`Set[1, 2]`）、`Date` は値で固定する（`Date.new(2026, 4, 1)`）。
メンバーがすべてリテラルで書ける `Struct` と `Data` は、クラスとメンバーの値で固定する（`eq(Rule.new(action: "borrow", on: Date.new(2026, 4, 1)))`）。
`==` がメンバーを比べるためである。
自前の `initialize` がそのメンバーから別の値を作るものは、この形では固定しない。
`Object`、`Time`、レコードのように Ruby のリテラルで書けない戻り値は、クラスだけを固定する。
RSpec では、そうした値を含む `Struct` と `Data` はクラスとメンバーで固定し、それを含む Array や Hash は要素ごとに固定する（`match([a_kind_of(Rule).and(have_attributes(action: "borrow", at: a_kind_of(Time)))])`）。
minitest も同じ部分を確かめる。
リテラルのない部分はクラスで（`assert_kind_of Time, value[0].at`）、`Struct` と `Data` はクラスとメンバーで確かめる。
Array と Hash は、それらの部分を値から読み戻したリテラルと比べる（`assert_equal([value[0]], value)`）ので、キーや要素が欠けても失敗する。
リテラルのないキーを持つ Hash は、どちらの形式でもクラスで固定する。
期待する Hash は値そのもののキー順で書くので、失敗時の差分をキーごとに見比べられる。
private や protected の入口と private な `new` は、`explore` と同じく `send` で呼ぶ。
String の引数は素のリテラルで書き、ファイルの `frozen_string_literal` がそれを凍結する。
`explore` も凍結した String を渡す。
凍結した String では `FrozenError` を起こし、凍結していない String では起こさない入力だけは、凍結していない方の実行を残す。
そのテストは各 String を `+"..."` と書き、その理由をコメントで示す。
この実行は 2 回目で、1 回目の実行が例外の前に変えたものを見ている。
セーブポイントは行を取り消すが、グローバル、クラス変数、ファイルはどの実行も取り消さない。
コメントもこのことを示す。
その値は、出力したテストを単独で実行して確かめる。
`private_constant` で隠したクラスやモジュールは `const_get` でたどり（`Shop.const_get(:Ledger)`）、RSpec の describe はその名前を文字列で書く。
minitest のテスト名は入力と結果から作る。
`test_24_12_raises_zero_division_error` のようになる。
名前が同じになる入力どうしは、互いに異なる値で名付ける（`test_status_timeout_and_error_class_timeout_returns_ok` など）。
そのため、入力を足すとそれらの名前が変わることがある。
先頭が同じ文字列どうしは、分かれたところからの単語で名付ける。
`receiver` の 2 つのファクトリー呼び出しのように先頭が同じ Ruby のソースは、分かれる直前の単語も残す（`test_limit_100_returns_ok`）。
名前は単語の切れ目で切る。
空白だけの文字列は `blank` になり、空の配列や Hash の引数は `empty_array` や `empty_hash` になる。
Hash の引数は値で名付ける。
Hash の引数の中のコレクションは、キーと大きさで名付ける（`groups_3`、`tags_empty`）。
コレクションの配列は大きさで名付ける（`array_of_2`）。
スカラーとコレクションが混ざる配列は、`array` を付けて、各スカラーと各 Hash のキーで名付ける（`returns [:ok, a Hash of id, name]`、`returns_array_ok_hash_id_and_name`）。
`["Done", []]` は文字列 `"Done"` と読めないよう `returns_array_done_empty_array` になる。
16 桁以上の数は、先頭 3 桁と 10 の累乗で名付ける（`123e46`）。
別の葉も同じキーで終わるときは、その上のキーも名前に入れる（`id` の隣の `items_id`）。
Hash の結果は、兄弟どうしを見分けられる最少の葉で名付ける。
入れ子の葉も対象になる（`returns_due_cents_0_and_discount_100`）。
minitest と RSpec は同じ葉を使う。
兄弟がないときはキーで名付ける（`returns_hash_lines_and_discount_cents`）。
`--pin-keys` や実行ごとに変わる id のために、リテラルのない部分を持つ Hash や配列は、リテラルのある部分で両方の形式とも同じように名付ける。
兄弟を見分ける葉（`returns_due_cents_100`、RSpec では `returns due_cents: 100`）、なければキー（`returns_hash_name_and_start_at`、RSpec では `returns a Hash of name, start_at, end_at`）か要素数（`returns_array_of_2`、RSpec では `returns an Array of 2`）を使う。
2 つ目からのキーの前には `and` を置き、キーは途中で切らない。
スカラーの配列は `array` を付けて名付ける（`[nil]` は `returns_array_nil`）。
`nil`、`true`、`false` と読める文字列やシンボルには `text` を付ける（`returns_text_nil`）。
そう読める Hash のキーには `key` を付ける（`{"NIL" => 0}` は `returns_key_nil_0`）。
対象のディレクトリの外に出力したテストは、対象を絶対パスで読み込む。
`--require-by-name` を付け、`-I` か `--require` のディレクトリが対象を含むときは、ロードパス経由で読み込む。
テストが自分のプロジェクト（`Gemfile`、gemspec、`.git` ファイル、`.git/HEAD` ファイルのいずれかがある最も近いディレクトリ）の外のファイルをパスで読み込むときは、絶対パスでも別のプロジェクトへ上る相対パスでも、このマシンのその場所でしか動かないことを標準エラーで警告し、直し方を示す。
`--require` のファイルがすでに対象を読み込むときは、対象の require を書かない。

RSpec のファイルは定数を describe し、その中で `.method` か `#method` を describe する。
クラスは `described_class` として呼ぶ。
`true` と `false` は `be(true)` と `be(false)` で、`nil` は `be_nil` で固定する。
どちらの形式でも、Hash のリテラルは波括弧の内側に空白を置く（`{ total: 2 }`）。
RuboCop と rubocop-rspec の既定に合わせるためで、出力し直したファイルに自動修正は要らない。
レシーバーは `let` に、各 setup 呼び出しは `before` に置く。
レシーバー、呼び出し、引数の値が先頭から同じ入力どうしは、1 つの `context` を共有する。
キーワードの一部だけが兄弟の入力と違う `new` のレシーバーは、そのキーワードで名前を付ける（`context "with start_at: Date.new(2026, 5, 1)"`）。
`new` にはキーワードを入力の順に渡す。
各 example はまず結果を述べ、次にその example だけの引数の値を述べる。
そのため `rspec --format documentation` は仕様のように読める。
引数の中の値は、そこへのパスで名付ける。
スカラーの配列は全体で名付ける（`items is [1, 2]`）。
パスは String のキーを引用符付きで、Symbol のキーを引用符なしで書く。
そのため Rails の params のような String キーの Hash が、Symbol で引けるようには読めない。
JSON の入力 `[{"sku": "B"}]` は `items[0]["sku"] is "B"` と読み、Ruby のリテラル `{"ruby": "[{sku: \"B\"}]"}` は `items[0].sku is "B"` と読む。
`{"ruby": ...}` の Ruby が単純なリテラルなら、どちらの形式でも同じようにその値で名付ける。
`FactoryBot.build(:fact, a: "X", b: "Y")` のようにキーワード引数を持つ Ruby の呼び出しは、Hash と同じようにキーワードで名付ける（`when b is "Y"`）。
そのため、長い先頭が同じファクトリ呼び出しも見分けられる。
キーワードより前の呼び出しは、違うときだけ名付ける。
Hash の結果は、各キーをリテラルと同じ形で書く（`returns "state" => "open"`、`returns due_cents: 0`）。
String のキーの下にある葉は、それを持つリテラルで書き、同じキーの下の葉は一つのリテラルにまとめる（`returns "counts" => {"discarded" => 1}`、`returns "tests" => [{"file" => "a_spec.rb", "disposition" => "flaky"}]`）。
context は、兄弟と見分けるのに要る値だけを述べる。
文は 80 文字を超えない。
長くなる example は、兄弟と見分けるのに要る値だけを、いちばん深いキーで述べる（`when status is "timeout"`）。
別の葉も同じキーで終わるときは、見分けられるところまで上のキーも書く（`when result.status is "timeout"`）。
String のキーは、引数とその葉を持つリテラルで書く（`when doc holds "status" => "timeout"`、`when doc holds "result" => {"status" => "timeout"}`）。
`doc["status"]` と書くと別の葉を指すからである。
40 文字を超える String とスカラーの配列の結果は、先頭を見せてから切る（`returns ["require_relative \"../lib/shop/cart...`）。
長い文字列は、兄弟と分かれたところで切る。
切れ目が単語の途中に来るときは、その単語の前で切る。
それでも 80 文字を超える example は、見分けるのに要る値を残し、先頭の結果のほうを切る（`returns ["require \"shop\"",... when target_path is "app/cart.rb"`）。
例外を出す example は、例外のクラスを切らずに残し、そのあとの値を切る。
ダブルクォートを含む文は、エスケープが要らないようにシングルクォートで書く。
文の中の String の値がバックスラッシュを含むときも同じである（`'returns 1 when x is "say \"hi\""'`）。

```text
Arithmetic
  .classify
    returns :miss when x is 0, y is 0 and z is 0
    returns :miss when x is 114514, y is 0 and z is 0
    when x is 138
      returns :x_only when y is 0 and z is 0
      when y is 143
        returns :need_z when z is 0
        returns :hit when z is 7
```

どの入力でも引数をとらないメソッドは `subject` になる。
例外を出した入力は、setup の呼び出しを `expect` のブロックの中に残す。
そのため setup で出た例外も固定できる。
minitest のパスは `--format minitest` で、`ruby` で実行する。RSpec には `rspec` gem が要る。
