# テストスイートへの組み込みと探索候補の決め方

[branchout](../../README.ja.md)

## テストスイートの中で使う

`Branchout.explore` はテストの中から動き、CLI と同じレポートを返す。
Gemfile の行と探索のスペックの例は [Rails アプリでのクイックスタート](../../README.ja.md#rails-アプリでのクイックスタート) にある。
スペックの 1 行目の `require "branchout/coverage" if ENV["BRANCHOUT"]` は、ヘルパーがアプリを起動する前に Coverage の準備をする。
そのためモデルはその後に読み込まれる。
minitest では `require "test_helper"` の前に置く。
Rails のないスイートでも同じように動く。

探索のファイルは単独で実行する。
スイート全体の実行では、別のスペックファイルが先にモデルを読み込むことがある。
`.rspec` が `rails_helper` を require していると、スペックの 1 行目より前にアプリが起動する。
そのため、イニシャライザが読むモデルは早すぎる時点で読み込まれ、explore はそれを断る。
テスト環境が eager load する（`config.eager_load`。Rails は `ENV["CI"]` から決める）と、すべてのモデルが同じことになる。
そのときは、rspec が何かを読み込む前に Coverage を始める。
`BRANCHOUT=1 RUBYOPT="-rbundler/setup -rbranchout/coverage" bundle exec rspec spec/models/loan_explore_spec.rb` と実行する。
`bundle exec` は Bundler がロードパスを設定する前に `RUBYOPT` を読むので、`-rbundler/setup` を先に置く。
それがないと、`-rbranchout/coverage` は Gemfile が示すものではなくインストール済みの branchout を読み込む。
Gemfile が branchout を `path:` や `git:` で固定していれば `LoadError` になる。
`rspec -r branchout/coverage` では解決しない。
rspec はそれを `.rspec` が示すファイルのあとに require するからである。
断るメッセージは、rspec が先に require したファイルと、このコマンドを示す。
`.rspec` が、モデルを読み込むヘルパーの前に読み込まないヘルパーを require しているとき（`rails_helper` の前の `spec_helper` など）、断るメッセージは `rspec --options /dev/null -r spec_helper <探索のファイル>` も示す。
これはモデルを読み込んだヘルパーと、`.rspec` のほかのオプションを外す。
Rails より前に準備すると、Coverage はすべての gem も計測する。
クイックスタートのサンプルアプリでは、`spec/rails_helper.rb` の `config/environment` を読み込む行のすぐ後に置いた場合と比べて、探索の実行は起動が約 0.3 秒、入力 1 件ごとに約 12 ms 長くなった。
起動中にモデルを読み込むものがなければ、その置き方のほうが速い。
その時点で gem は読み込み済みで、モデルは最初に使うときに読み込まれる。

入力は入力ファイルのエントリの並びか、そのファイルのパスである。
入力の Ruby はそのテストの中（`within: self`）で動くので、スイートのファクトリ、フィクスチャ、ヘルパーを使える。
ActiveRecord が読み込まれていれば、各入力はセーブポイントの中で動き、最後にロールバックされる。
そのため、ある入力が書いた行を別の入力は見ず、テスト自身の行もそのまま残る。
`around:` に、入力をブロックとして受け取るラムダを渡すと、これを置き換えられる。
凍結した String で `FrozenError` を起こした入力を凍結していない String でもう一度実行するのは、その入力が `Branchout::ROLL_BACK` の中で動いたときだけである。
既定の場合と、`Branchout::ROLL_BACK` を呼ぶ `around:` の場合がそれにあたる。
`Branchout::RUN_ONLY` などそれ以外の `around:` では `FrozenError` を固定する。
その `around:` が 1 回目の実行の行を取り消したかどうかを branchout は判断できないためである。
`Branchout::ROLL_BACK` の中で動いた入力は、CLI の各入力と同じく、もう一度実行する。
そのため、生成された UUID の id、ファクトリのシーケンス、`SecureRandom` のトークンのように実行ごとに作られる値は固定しない。
返された Hash は、2 回とも同じ値だったキーだけを固定する（RSpec では `include`、minitest では `slice` を使う）。
`Time` やレコードのようにリテラルのない値は、クラスで固定する。
値全体が違った入力にはテストを書かない。
そのためにテストが 1 つもないファイルは、そのことを書いた example（`pins no input`）を skip する。
メッセージが違った例外は、クラスだけを固定する。
そうした入力はどれも標準エラーに示す。
そうした入力しか通らなかった分岐は、どの生成テストも確かめないので、レポートの `NOT PINNED` に示す。
`--emit-tests`（`emit_tests:`）を付けると、`Time` やレコードのように生成テストがクラスしか確かめない戻り値の部分を、それを返した最初の 3 つの入力とともに `PINNED BY CLASS` に示す（`value[:start_at] is a Time: ["A",{"ruby":"Time.at(0)"}]`）。
その部分で大事なことは手で確かめる。
JSON のレポート（`json: true`）は、`emit_tests:` の有無にかかわらず、同じ部分を `pinned_by_class` に持つ。
各部分の `path` と `class`、それを返したすべての入力である。
戦略は `strategies:` で変えない限り `inputs` だけで、`timeout:` は指定しない限り 1 秒である（`nil` で切る）。
`target:`、`emit_tests:`、`format:`、`json:`、`verbose:`、`pin_keys:`、`requires:`、`seed:`、`random:`、`mutate_cap:` は、CLI の同名のフラグと同じ意味である。
minitest では、同じ呼び出しを `ActiveSupport::TestCase` のテストに書き、`BRANCHOUT=1 bin/rails test` で動かす。

出力するテストは、スイートが読み込んだヘルパー（`rails_helper`、なければ `test_helper`、なければ `spec_helper`）を名前で require する。
どれも読み込んでいないスイートは、`requires:` でヘルパーを指定する。
`requires:` には 1 つのパスを文字列で渡すことも、パスの配列を渡すこともできる。
ファイルを指さない `requires:` の要素はロードパスで探し、どこにもなければ `requires: "spec/helper" names no file under the working directory or on the load path` で止まる。
指定しないと `emit_tests:` を断る。
モデルはアプリが読み込むので require しない。
minitest のテストは、探索したテストの基底クラス（`ActiveSupport::TestCase` など）を継承する。
RSpec のファイルは、探索した example group の `type`（`type: :model` など）を `describe` に付ける。
rspec はプロジェクトの `spec` と `lib` を自分でロードパスに入れるので、RSpec のファイルの `# Load path:` コメントはこの 2 つを挙げない。
他のテストと同じく、`BRANCHOUT` なしで実行する。

Coverage が数えるのは、`branchout/coverage` の後に読み込まれたファイルだけである。
それより前に読み込まれたターゲットは、読み込み直さずに断る。
モデルを読み込み直すと、バリデーションが二重に宣言されるからである。
ヘルパーで SimpleCov を始めるスイートは、`branchout/coverage` の前でも後でも、変えなくてよい。
その実行は branchout が計測し、SimpleCov はその実行を 0% と報告する。
explore は入力ごとに数を消すからである。
入力の Ruby は、探索する example のローカル変数を読んではいけない。
`let` や `subject` を読む入力は断る。
出力するファイルにはどちらもないからである。
また、入力の中で初めて読まれた `let` は、その入力のロールバックされるセーブポイントの中で作られ、次の入力に持ち越される。

CLI でも、`RAILS_ENV=test` と `--require config/environment.rb` でアプリを読み込める。
ただしその場合、各入力の行はテスト用データベースに残り、後の入力はそれを見る。
テストのヘルパーも使えない。

## フロンティアの作り方

`--require` のファイルと対象ファイルは `Coverage.setup(lines: true, branches: true)` のあとで読み、ロード時のカウントは捨てる。入力ごとに coverage を resume し、メソッドを呼び、suspend して `Coverage.result` を読む。残すのは入口メソッドと、同じファイル内で裸呼び出しまたは `self.` から届く callee だけである。
`--require` のファイルが `require` か、Rails が initializer を読むときの `Kernel#load` で読み込み済みの対象は、もう一度は読まない。
`def self.apply(doc) = new(doc).apply` のように自分のインスタンスを作るクラスメソッドは、`initialize` と、そのインスタンスで呼ぶメソッドまで追う。
`new(path).tap(&:parse)` や `then(&:parse)` で呼ぶメソッドも追う。

別のファイルのメソッドは数えないので、その腕は合計（`covered: N of M arms` の `M`、`--verbose` と `--json` では `arms_total`）に入らない。
サブクラスのメソッドにあった検査を親クラスのヘルパーに移すと、ロジックは同じでも合計が小さくなる。
`NOT COUNTED` はそういう callee を挙げる。
数えたコードが裸呼び出しか `self.` で呼び、Ruby が別のファイル（親クラスや mixin など）で見つけるメソッドである。
`Const.new` で作ったオブジェクトに呼ぶメソッドも挙げる。
そのオブジェクトは、ローカル変数（`journal = Ledger.new`）か、クラスのメソッドが設定するインスタンス変数（`initialize` の `@ledger = Ledger.new`）に入っているものである。
各項目には `callee`（`Register#required_sku`）、`loc`（その `def` のファイルと行）、`arms`（その `def` の中の分岐先の数）がある。
そのファイルが coverage の開始より前に読み込まれたときや、`define_method` のように `def` がないときは、`arms` は `unknown` になる。
その腕を通すには、callee を入口にして explore する。
インストールした gem や Ruby 自身のライブラリのメソッドは挙げない。
アプリはそこへ検査を移せないからである。
Rails のモデルは、関連の reader や `update!` など、その種のメソッドを何十も呼ぶ。
C で書かれたメソッド、Ruby 自身の prelude のメソッド、属性の reader と writer、腕のないメソッド、クラスがコードから分からないオブジェクトへの呼び出しは挙げない。

分岐カバレッジは `||`、`&&`、`||=`、`&&=` に腕を数えないので、右辺が実行されたかどうかは分からない。
`user&.admin? || params[:force]` の `&.` より先のように、これらだけで分岐するメソッドは、実際より少ない腕を報告する。
腕が 1 つもなければ `covered: 0 of 0 arms` になり、すべてカバーしたように読める。
`OPERATORS` は、数えたコードにあるそうした演算子を 1 つずつ挙げ、`operators_not_counted` がその数を示す。
各項目には `loc`（演算子の行と列）、`op`、`text`（式全体で、160 文字で切る）がある。
左辺が真になる入力と偽になる入力を与える。
ファイルのほかの場所で代入しないインスタンス変数への `@ivar ||=` と `@ivar &&=` は挙げない。
1 つのオブジェクトへの呼び出しをまたいでメモ化するもので、各入力はレシーバーを新しく作るため、どの入力も左辺を変えられないからである。
入口に腕がなく、そうした演算子があるときは、stderr がそう伝える。
分岐がそのメモ化だけのときは、stderr がそのメモ化を挙げ、右辺が呼ぶメソッドを探索し、メモ化は 1 つのオブジェクトへの 2 回の呼び出しで手で確かめるよう伝える。
`defined?(@ivar)` によるメモ化（`return @value if defined?(@value)`）には、カバレッジが数える腕がある。
`setup` でそのメソッドを呼ぶ入力はキャッシュ側の腕を通るが、その腕は 1 回目の呼び出しが保存した値を返すので、固定した値はメモ化がなくても同じになる。
stderr はそうしたメモ化を 1 つずつ挙げ、同じように手で確かめるよう伝える。
比較の `<`、`<=`、`>`、`>=` も、カバレッジにはどちらの辺も見えない。
そのため、両辺を等しくする入力がなくてもすべての腕を通れるが、`>` を `>=` に変えた変異はその入力でしか見つからない。
`BOUNDARIES` は数えたコードの比較を 1 つずつ挙げ、`boundaries_not_counted` がその数を示す。
項目の形は `OPERATORS` と同じである。
両辺を等しくする入力を与える。
この一覧はソースから作るので、入力がそうしても変わらない。
`&.` には自分の腕がある（`receiver-present`、`receiver-nil`）。

腕の id は Coverage の分岐キーから作る `kind@行:列/arm@行:列` である。列は 0 始まり。`cond` は Prism の述語で、`when` または `in` の腕ではその行である。位置が一致しないときはソースの行を使う。

フロンティアはカウントが 0 の腕である。`parent: reached` は、どれかの入力がその決定を実行したことを意味する。`nearest` は、そこに届いた入力のうち、通った腕が最も少なく、次に重み（数の絶対値に、文字列とコンテナの長さを足したもの）が最も小さく、次に canonical JSON が最も小さいものである。`path` は、その入力が通った腕のソート済み集合である。Coverage は順序を記録しない。ループ回数が 1 を超えると `*回数` を付ける。

`sense` は腕を選ぶ向きである。`cond-true`（`if` の then、`unless` の else）、`cond-false`（`if` の else、`unless` の then）、`arm-matched`（その `when` または `in`）、`arm-else`、`body-entered`（`while` または `until` の本体）、`receiver-present`、`receiver-nil`（`&.`）。

例外は腕のカバーとは別に出す。カバー済みの腕でも例外は起きる。同じ入力、同じフラグ、同じ CRuby なら標準出力は同じバイト列になる。前の入力と同じ入力は一度だけ実行し、重複した数を標準エラーに出す。レポートに時刻はない。パスは作業ディレクトリからの相対パスである。
