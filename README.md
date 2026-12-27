# dopamine-tools-dashboard

dopamine ツールチェーン（[ai-task-runner](https://github.com/numa-jouin-giying/ai-task-runner)）を Godot エディタ内から監視・操作するための EditorPlugin アドオン。

- **Editor heartbeat**: Godot エディタ稼働中の間、`<runner>/logs/editor-heartbeat` に unix timestamp を書き続ける
- **Runner heartbeat**: ai-task-runner が書く `<runner>/logs/heartbeat` を読み、稼働状態を表示
- **ランチャー**: プロジェクトを開いたとき自動で `runner.py --watch` を起動、閉じたら停止
- **ダッシュボード**: Bottom panel にエディタ / runner の生存状態、管理中 PID、Start/Stop/Restart ボタンを表示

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
```
Dopamine Tools Dashboard
Editor: ALIVE (age=0.4s)
Runner: ALIVE (age=3.1s)
Managed PID: 54321
[Start Runner] [Stop Runner] [Restart Runner]
```

- `ALIVE` = 直近 `stale_after_seconds` 以内に heartbeat 更新あり
- `STALE` = heartbeat は存在するが古い
- `missing` = heartbeat ファイルがない / 読めない / 形式不正

## 既知の制限

- runner の 1 回の tick が最大 `scheduler.timeout_seconds`（既定 900 秒）ブロックし得るため、`stale_after_seconds` は少なくとも `timeout_seconds + scheduler.interval_seconds` 以上を推奨
- エディタクラッシュで orphan 化した runner の PID は追跡できない。Stop/Restart ボタンは無効化される（手動で `ps` / `kill` するか、heartbeat が stale 化するまで待つ）
- macOS / Linux を想定。Windows では `python_bin` を `.venv/Scripts/python.exe` 等に明示的に設定する必要あり

## 対応 heartbeat 書式

`heartbeat format v1`: ファイルに `<float unix timestamp>\n` を1行で書き込み（原子書き込み）。
対応 runner: [ai-task-runner](https://github.com/numa-jouin-giying/ai-task-runner) >= heartbeat.py 導入版。

## License

MIT
