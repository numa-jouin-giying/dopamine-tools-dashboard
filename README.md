# dopamine-tools-dashboard

dopamine ツールチェーン（[ai-task-runner](https://github.com/numa-jouin-giying/ai-task-runner)）を Godot エディタ内から監視・操作するための EditorPlugin アドオン。

[0.6.0 の変更履歴](CHANGELOG.md) · [Tasks タブ](#tasks-タブ) · [質問とレビュー](#質問とレビュー)

- **Tasks** では依存関係を確認し、ノードからタスクの作成・設定の編集・状態変更・レビューができます。
- **Editor heartbeat**: Godot エディタ稼働中の間、`<runner>/logs/editor-heartbeat` に unix timestamp を書き続ける
- **Runner heartbeat**: ai-task-runner が書く `<runner>/logs/heartbeat` を読み、稼働状態を表示
- **ランチャー**: プロジェクトを開いたとき自動で `runner.py --watch` を起動、閉じたら停止
- **ダッシュボード**: Bottom panel にエディタ / runner の生存状態、管理中 PID、Start/Stop/Restart ボタンを表示
- **実行状況**は `logs/status.json` から2秒ごとに読み取り、タスクID・タイトル・担当AI・工程・経過時間・再試行回数を表示します。
- **質問とレビュー**から回答・修正依頼・承認ができます。

## 動作環境

Godot 4（4.7 で検証）、macOS または Linux、Python 3.10 以上と PyYAML を使用します。先に Runner のセットアップを完了し、`config.yaml` の `paths.docs` と `paths.game` を設定してください。Tasks とレビューには `runner.py`、`review.py`、`delivery.py` が揃った Runner が必要です。

## インストール

このリポジトリは `addons/dopamine_tools_dashboard/` にアドオン本体を抱える構造です。game プロジェクトの `addons/dopamine_tools_dashboard` として symlink か clone で配置します。

### symlink (推奨 / dopamine ワークスペース想定)

```sh
# 隣に dopamine-tools-dashboard を clone してある前提
cd <game-project>
mkdir -p addons
ln -s ../../dopamine-tools-dashboard/addons/dopamine_tools_dashboard addons/dopamine_tools_dashboard
```

### clone 直配置

```sh
cd <game-project>
git clone https://github.com/numa-jouin-giying/dopamine-tools-dashboard.git /tmp/dtd
cp -r /tmp/dtd/addons/dopamine_tools_dashboard addons/
rm -rf /tmp/dtd
```

### submodule

```sh
git submodule add https://github.com/numa-jouin-giying/dopamine-tools-dashboard.git vendor/dopamine-tools-dashboard
ln -s ../vendor/dopamine-tools-dashboard/addons/dopamine_tools_dashboard addons/dopamine_tools_dashboard
```

Godot エディタで `Project > Project Settings > Plugins` を開き、`Dopamine Tools Dashboard` を Enable。

## 設定 (Project Settings)

初回有効化時に `Project > Project Settings > General > Dopamine Tools` 配下に以下が登録されます。

| キー | 既定値 | 説明 |
|---|---|---|
| `dopamine_tools/runner_path` | `""` | ai-task-runner の絶対パス。**要設定** |
| `dopamine_tools/python_bin` | `""` | Python 実行パス。空なら `<runner>/.venv/bin/python` を使用 |
| `dopamine_tools/stale_after_seconds` | `30.0` | heartbeat 更新がこの秒数途絶えたら stale 表示 |
| `dopamine_tools/heartbeat_interval_seconds` | `5.0` | エディタ heartbeat の書き込み間隔 |
| `dopamine_tools/auto_start_runner` | `true` | エディタ起動時に runner を自動起動する |

`runner_path` が未設定だと runner 自動起動と heartbeat 書き出しは無効です。

## 動作

### 起動フロー
1. エディタ起動 → アドオンが `_enter_tree`
2. Project Settings 登録、Bottom panel にダッシュボード追加
3. エディタ heartbeat の書き出しを開始
4. `auto_start_runner` が true かつ runner が未稼働なら `OS.create_process` で `<python> <runner>/runner.py --watch` を spawn
5. ダッシュボードが 2 秒ごとに両 heartbeat を読み直して表示更新

### 終了フロー
- アドオンが `_exit_tree` で、自エディタが spawn した runner プロセスを `OS.kill` で停止
- エディタがクラッシュした場合は runner が orphan 化する。次回起動時は heartbeat fresh を見て自動起動をスキップ

### ダッシュボードの表示例

```text
Dopamine Tools Dashboard
● Editor  age 0.4s
AI Task Runner
● age 3.1s
TASK-004  移動処理
Codex · AI 実装中 · 04:21
Managed PID: 54321
[Start] [Stop] [Restart] [質問とレビュー] [Tasks を開く]
```

緑は正常、黄の `stale` は更新の遅延、赤の `missing` はファイルがないか読み取れない状態です。Runner は AI の実行中も5秒ごとに heartbeat を更新します。

## 既知の制限

- エディタが起動していない Runner の PID は管理しません。外部で起動した Runner は起動元から停止してください。
- タスクの状態変更はファイルロックに Python の `fcntl` を使用するため、Windows ネイティブ環境には対応していません。

## 対応 heartbeat 書式

`heartbeat format v1`: ファイルに `<float unix timestamp>\n` を1行で書き込み（原子書き込み）。
対応 runner: [ai-task-runner](https://github.com/numa-jouin-giying/ai-task-runner) >= heartbeat.py 導入版。

## Tasks タブ

Godot 上部の「Tasks」または下部の Dopamine Tools にある「Tasks を開く」を押すと、階層ツリーが開きます。行をダブルクリックすると詳細が開きます。右端の＋から子タスクを作成できます。行を別の行にドラッグすると親を変更でき、空白にドロップすると解除できます。配下の完了率、実行中の件数、残り見積は末端のタスクだけを集計し、未見積件数は別に表示します。親自身の状態は連動しません。「リスト」で階層を外して一覧できます。「依存グラフ」に切り替えると最上位の親ごとに枠を表示します。表示中は3秒ごとに更新します。Runner と同じ Python 環境で `board_data.py` がチケットを取得します。下部パネルの起動・停止や「質問とレビュー」も引き続き使えます。

- ノードのタスク名を押すと、要回答・レビュー・失敗・復旧待ちの場合は該当チケットの操作画面が開きます。実行中や実行待ちの場合は内容を読み取り専用で確認できます。
- 線は `depends_on` の依存先から後続タスクへ引かれます。タイトルバーをドラッグして配置を変更できます。「整列」で元の配置に戻せます。配置変更はチケットや実行順に影響しません。
- 完了したタスクは「完了も表示」で確認できます。未完了タスクの前提となる backlog も表示します。

### タスクを追加する

「＋ タスクを追加」を押して名前と本文を入力します。本文の初期値には Obsidian の `Templates/Task.md` の見出し以降を使います。担当 AI、優先度、見積時間も設定できます。先行ノードを選んでから開くと、その ID が選択済みになります。フォームから先行タスクを追加・解除することもできます。

- 「未着手で追加」は `backlog` で保存し、Runner は実行しません。「未着手」で表示を切り替えます。実行待ちの前提となる未着手タスクは常に表示します。
- 「実行待ちにする」にチェックを入れて追加すると `ready` で保存します。監視中の Runner は依存条件が満たされ次第、実行できます。
- 保存先は設定された保管庫の `Tasks/TASK-番号.md` です。ID は自動採番し、既存のファイルは上書きしません。

### ステータスを変更する

各ノードの「状態変更」で変更先を選び、「変更する」を押します。未着手・実行待ち・要回答・レビュー・失敗を選べます。完了したタスクも「完了も表示」から再開できます。変更はチケットの status と AI 作業ログに記録されます。未着手または実行待ちに戻すと再試行回数は 0 になります。

- 手動でレビューに移しても Godot の検証は走りません。レビューから完了を選ぶと既存の承認画面が開きます。
- 実行中は Runner が状態を管理します。復旧待ちはタスク名から再実行・復元・破棄を選びます。プッシュ保留中は送信を先に完了してください。
- Runner が処理中の場合や表示後にファイルが更新された場合は、処理終了後に最新のノードからやり直してください。

### 作成後に設定を変更する

各ノードの「編集」から、タスク名・本文・担当 AI・優先度・親タスク・先行タスク・見積を後から変更できます。フォームの「変更内容を確認」を押すと変更前後の一覧が表示され、「保存する」で確定します。状態は「状態変更」から変更してください。

チケットを壊さないように、次の対策をしています。

- **編集できない状態**: 実行中・復旧待ちのタスクと、プッシュ保留中のタスクは編集できません。完了後は「親を変更」から親タスクだけを変更・解除できます。それ以外を変更する場合は先に未着手へ戻してください。
- **Runner との競合防止**: 状態変更と同じロックを使います。Runner が処理中の場合は保存せずにエラーを表示します。フォームを開いた後にチケットが更新された場合も保存しません。最新のノードから開き直してください。
- **管理区画の保護**: 編集できるのは見出しから「## レビュー履歴」の前までです。レビュー履歴と AI 作業ログはそのまま残ります。本文にこれらの見出しを書くと保存しません。
- **依存関係の検証**: 自分自身や後続タスクを先行タスクにする循環依存、存在しない ID の追加は保存しません。元から記載されていた不明な ID は残ります。
- **実行待ちの注意**: 実行待ちの本文は空にできません。保存後すぐに Runner が新しい設定で開始する場合があります。要回答・レビュー・失敗のタスクで担当 AI を変えると、レビュー履歴と現在の差分は新しい AI に引き継がれます。
- **バックアップと取り消し**: 保存前のチケット全体を Runner の `logs/edits/TASK-番号-時刻.json` に保存し、変更内容を AI 作業ログに記録します。編集の直後でチケットがほかに更新されていなければ、「編集」の「直前の編集を元に戻す」で設定を戻せます。取り消しも編集として記録されるので、もう一度押すとやり直せます。それ以外の場合はバックアップの `raw` から手動で戻してください。

### 親子関係とクリティカルパス

「親タスク」は作業をまとめるための項目です。子の設定で親を1件選ぶと、子のチケットに `parent_id` が保存されます。「なし」で解除できます。実行順とクリティカルパスには「先行タスク」（`depends_on`、複数可）を使います。既存の依存関係はそのまま残ります。

ノードのタスク名にカーソルを合わせると、親・子・先行・後続の各タスクと見積が表示されます。

- オレンジの線と ◆ は未完了の最長経路を示します。通常の依存関係は灰色です。経路が同じ長さならすべて強調します。
- 対象の全チケットに YAML で `estimate_minutes: 30` のように正の整数を設定すると、見積時間の合計でクリティカルパスを計算します。未設定があれば全件を等しい重みで数えます。
- 完了分、レビュー待ち時間、Runner の順番待ちは計算に含みません。循環や不明な依存先があれば強調を止め、理由を表示します。

## 質問とレビュー

更新済みの Runner（review.py を含む）と組み合わせて使います。底部パネルの「質問とレビュー」を開き、上部の一覧から対象を選びます。新しい履歴が先に表示されます。「一覧を更新」で最新のチケットを読み直せます。

- **要回答** では回答を入力し「回答して再開」を押します。
- **レビュー** では実際の変更と動作を確認し、対象ファイルを確認して「承認してプッシュ」を押すか、修正内容を入力して「修正依頼」を押します。
- 保留する場合はそのまま閉じます。未送信の下書きは永続保存されません。

回答と修正依頼はチケットを実行待ちに戻します。Runner が停止中の場合は Start で監視を開始してください。


## 復旧待ちのタスク

Runner の監視中に「質問とレビュー」から「復旧待ち」の対象を選択します。元の AI プロセスの終了と作業中の差分を確認してください。

- 「再実行」は既存の変更を残してタスクを実行待ちに戻します。
- 「質問を復元」は最新ログに質問が残っている場合に表示されます。表示された内容が対象の作業と一致することを確認してください。復元だけでは AI は再実行されません。

## 承認とプッシュ

「質問とレビュー」で送信先とファイル一覧を確認します。Runner が実行前後の比較で特定した変更は選択済みです。記録のない既存タスクや実行前から変更されていたファイルは手動で選びます。作業中の手編集も候補に入る場合があります。選択したファイルの変更全体が送信対象です。

「承認してプッシュ」で確認すると、ゲームの現在のブランチにコミットし、追跡先にプッシュします。成功後に done になります。ゲームに差分がない場合は「承認して完了」で完了できます。送信に失敗した場合は接続・認証を確認し、「一覧を更新」から該当タスクの「プッシュを再試行」を選んでください。

## 失敗した実行の破棄

「失敗」「復旧待ち」で「破棄」を選び、確認するとタスクを backlog に戻します。ログは Runner の `logs/archive/` に移ります。実装差分は残ります。「再実行」も選べます。

## テスト

Runner とこのリポジトリが同じ親ディレクトリにある場合、このリポジトリのルートで次のコマンドを実行します。

```sh
../dopamine-runner/.venv/bin/python -B -m unittest discover -s tests
```

## License

MIT
