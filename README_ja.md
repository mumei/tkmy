# TKMY

日本語 | [English](README.md)

**TKMY（トークン見えるやつ）**は、CodexとClaude Codeのローカルなトークン利用状況を、それぞれ独立したメーターとして表示するオープンソースのmacOSメニューバーアプリです。詳細画面では、本日の入力・出力トークン数、推定金額（USD）、直近12か月の日別ヒートマップを確認できます。

どちらかのメーターを右クリックし、**設定…**を選ぶと**TKMY 設定**が開きます。表示言語、ログイン時の起動、マウスオーバーでの詳細表示、アップデートの自動確認、メニューバーに出すメーターを変更できます。TKMYの設定では、少なくとも片方のメーターを有効にしておく必要があります。

初回起動時はMacの優先言語から対応する言語を自動選択します。表示言語は、英語、日本語、ドイツ語、簡体字中国語、フランス語、韓国語、スペイン語、イタリア語、ベトナム語、タイ語、繁体字中国語の11言語から選択でき、アプリ全体へ即時反映されます。

TKMYは端末内に保存されたJSONL形式の利用記録を読み取ります。プロンプト、応答内容、ソースコード、プロジェクトパス、APIキーは保存しません。

## メニューバーにメーターが見当たらないとき

1. FinderまたはSpotlightからTKMYを開きます。起動直後に設定画面が開かない場合は、TKMYをもう一度開きます。
2. **TKMY 設定** → **メニューバー**で**メニューバー表示を復元**をクリックします。復元の対象は、TKMYの設定で有効にしているメーターだけです。
3. メニューバーが混み合っている場合は、ほかの項目を非表示にするか、メニューの少ないアプリに切り替えて空きを確保し、もう一度お試しください。空きが足りないと、TKMYの設定で有効なメーターも画面に収まらないことがあります。

macOS 26では、**システム設定** → **メニューバー** → **メニューバーに追加することを許可**にTKMYが表示される場合に、TKMYの表示が許可されているか確認してください。[Appleのメニューバー設定ガイド](https://support.apple.com/ja-jp/guide/mac-help/mchlad96d366/26/mac/26)

## 開発状況

このリポジトリには、MVPとして動作するSwift Packageの実装が含まれています。表示する料金は参考用の推定値であり、実際の請求額ではありません。価格を特定できないモデルは、`$0.00`ではなく算出不可として表示します。

同梱の価格表は、GPT-6.1 Sol、GPT-6 Astra／Sol／Luna、GPT-5.6 Sol／Terra／Luna、従来の対応Codexモデルに加え、Claude Fable 5.1／5、Mythos 5.1／5、Opus 5.5／5／4.8／4.7／4.6／4.5、Sonnet 5／4.6、Haiku 4.5に対応しています。OpenAIの料金は2026年9月30日に[公式料金表](https://developers.openai.com/api/docs/pricing)と[GPT-6.1 Solのモデル情報](https://developers.openai.com/api/docs/models/gpt-6.1-sol)で確認しました。Claudeの料金は2026年9月25日に[公式料金表](https://platform.claude.com/docs/en/about-claude/pricing)で確認しています。GPT-6.1 Solには標準・短文脈の料金を適用し、キャッシュ読み込みは100万トークンあたり$0.10です。`high`などの推論設定によってモデルIDは変わりません。GPT-5.6 Solには現在のキャンペーン単価、Sonnet 5には9月1日の値上げが撤回された標準単価を適用しています。Fable 5.1、Mythos 5.1、Opus 5.5には、引き下げ後のキャッシュ読み込み単価を適用します。

**GPT-6.1 Solの対応状況（2026年10月6日）：** 料金変更は[PR #5](https://github.com/mumei/tkmy/pull/5)でmainに統合され、この1.0.10候補にも取り込みました。公開済み1.0.8の価格表には含まれていません。CodexのログにモデルIDとトークン数があれば表示でき、候補版では同梱の標準・短文脈料金で推定金額も計算します。ログに金額が記録されている場合は、その値を優先します。

推定金額は、現在の価格表の標準単価で計算します。OpenAIモデルには短い入力向けの単価を使い、長い入力やFast／Priority処理の割増、Batch／Flex割引、地域別料金、ツール料金は加味しません。計算できるのはログから取得したトークン内訳のみで、Codexのキャッシュ作成トークンは現行の読み取り処理では取得しません。ログに金額が記録されていない過去の利用分も、現在の価格表で再計算します。金額が記録されている場合は、その値を優先します。価格表には公式情報の参照URLと取得日を記録し、料金を確認できていないモデルは算出不可として扱います。

## 動作要件

- macOS 14以降
- Xcode 26、または互換性のあるSwift 6ツールチェーン

## ビルドとテスト

```sh
swift test --disable-sandbox --scratch-path .build -Xcc -fmodules-cache-path=.build/ModuleCache
./Scripts/build-app.sh
open '.build/app/TKMY.app'
```

初回ビルド時に[Sparkle 2](https://github.com/sparkle-project/Sparkle)を取得します。生成される`.app`には開発用のad-hoc署名を付けます。公式配布版ではDeveloper IDによる署名、Appleの公証、Sparkle EdDSA署名が必要です。

[CIワークフロー](https://github.com/mumei/tkmy/actions/workflows/ci.yml)は手動でも実行できます。テスト後にリリース構成の`TKMY.app`を生成し、ad-hoc署名済みZIPとSHA-256チェックサムを14日間ダウンロード可能なartifactとして保存します。

公式リリースは[Releaseワークフロー](https://github.com/mumei/tkmy/actions/workflows/release.yml)からバージョンを指定して実行します。 Apple Siliconランナーの割当ができない場合は、IntelランナーのCIと、同一ソースのApple Silicon実機での全テスト成功を確認したうえで、代替の `macos-15-intel` を選択できます。Intelホストで仮想GPUの描画が異常終了する既知問題（[runner-images #15251](https://github.com/actions/runner-images/issues/15251)）を避けるため、描画3スイート（SourceUsagePopoverRenderingTests、QuotaHistoryScrollingTests、QuotaHistorySelectionTests）のみ実機で検証し、Releaseのarm64_tests_verifiedを選択します。リリースするアプリは従来どおりarm64向けで、署名・公証も同じ処理を通ります。リリース前に`changeLog/<バージョン>.md`を追加してください。11言語の内容を検証し、GitHub Release本文とSparkleの更新内容へ反映します。GitHub ActionsがアプリのDeveloper ID署名とApple公証を行い、Applicationsリンク付きDMGを作成してDMG自体も公証した後、DMG・ZIP・SHA-256チェックサム・署名付き`appcast.xml`をGitHub Releasesへ公開します。GitHubの`release` EnvironmentにはSecretsとして`CERTIFICATE_P12_BASE64`、`CERTIFICATE_PASSWORD`、`NOTARY_KEY_BASE64`、`SPARKLE_PRIVATE_KEY`、Variablesとして`TKMY_FEED_URL`、`SPARKLE_PUBLIC_KEY`の登録が必要です。公証のKey ID、Issuer ID、Developer ID名はRepository Variablesで上書きできます。

## ローカルデータの参照先

- Codex：`${CODEX_HOME:-~/.codex}/sessions`および`archived_sessions`
- Claude Code：`~/.claude/projects`、`~/.config/claude/projects`、`CLAUDE_CONFIG_DIR`

集計データベースは`~/Library/Application Support/TKMY/usage.sqlite3`に保存します。

## Claude Codeの利用枠残量

インストール済みのClaude Code CLIへ、公式Agent SDKの`get_usage`読み取り要求を送って一般利用枠を取得します。Claude Codeの既存ログインを使い、モデルへのプロンプトは送りません。メニューバーに表示する枠は設定で選択します。初期値は週間（全モデル）です。選択した枠を取得できない場合は「—」を表示し、他の枠では補いません。Fable の週間枠、追加利用額、コンテキスト使用率は一般利用枠と区別します。

このAPIは[実験的な機能](https://github.com/anthropics/claude-agent-sdk-typescript/blob/main/CHANGELOG.md#03169)です。会話ログの走査を無効にする`skip_behaviors`を確実に指定できるよう、今回確認した最も古いSDKの仕様に合わせて、Claude Code **2.1.289以降**を対象にしています。旧版、CLI未検出、未ログイン、必要なプロファイル権限がない場合、APIキーや外部プロバイダー経由の利用、取得不可の応答では「—」を表示します。認証はCLIが担当し、TKMYは認証情報を読み出したりClaudeの設定を変更したりしません。残量履歴に保存するのは割合とリセット・観測時刻だけです。

`~/.local/bin`のネイティブインストール、Homebrew、TKMYの`PATH`上のCLIを検出します。別の場所にある場合は、TKMYの実行環境に`TKMY_CLAUDE_EXECUTABLE`を渡して指定できます。再集計時の要求は1分に1回までとし、取得失敗時は元の観測を最大10分、かつリセット時刻まで保持します。利用枠がないと明示された場合はキャッシュを消します。リセット後の残量を、新しい観測なしに100%と見なしません。

別のMacでは、この変更を含むビルドで確認します。`claude --version`を確認し、同じClaude Codeのログインで`/usage`に一般の7日枠または5時間枠があることを確認したうえで、TKMYの「残量パーセントを表示」をONにし、Claudeメニューから「再集計」を選びます。比較するのは同じ期間の利用枠で、コンテキスト使用率やモデル固有枠ではありません。診断で共有するのはTKMY・CLIのバージョン、表示設定、`/usage`に対象枠があるか、TKMYが割合か「—」を表示するかだけで十分です。会話ログ、認証ファイル、トークン、CLIの生応答は共有しないでください。

### Claudeのアカウント別フォルダ

設定の「Claudeのアカウント別フォルダ」に、既存の設定フォルダを1行に1つ、絶対パスで指定します。システム既定と各フォルダを個別に確認し、取得できた残量をアカウント別の履歴に保存します。メニューバーに表示するフォルダも選べます。選択先が未取得でも、別のアカウントの残量では補いません。ログイン済みの設定フォルダと、対応するClaude Code CLI（確認済み仕様は2.1.289以降）が必要です。

Orcaなどがアカウント別の `CLAUDE_CONFIG_DIR` で起動する場合にも、参照先を明示できます。TKMYはアカウントを自動発見せず、ログイン・認証情報のコピー・共通ログインの切替を行いません。対象の別Macで原因が確定したわけではありません。

残量取得の前後の本人確認に加えて、残量を返すプロセスの初期化応答も照合します。履歴の選択は既定で「現在のアカウントに追従」となり、明示的に選んだ過去のアカウントは保持します。トークン利用ログの読取先は従来どおりです。


### メニューバーの表示枠

設定で Codex・Claude ごとに「週間（全モデル）」「短時間（5時間など）」を選べます。Claude は「週間（Fable）」も選べます。選択した枠を取得できない場合は — を表示し、別の枠や過去アカウントの値では補いません。ツールチップには枠名とリセット日時を表示します。

Fable は一般週間枠と区別して取得・保存します。公式 SDK 0.3.303 の `rate_limits.model_scoped[]` が返す `display_name: Fable`、使用率 `utilization`、リセット日時 `resets_at` を使います。欠損・不正値・重複・期限切れは未取得として扱います。この Mac の CLI は 2.1.76 のため、実アカウントでの Fable 取得は未確認です。[調査根拠と制約](Docs/claude-quota-windows.md)を参照してください。

## ドキュメント

- [要件定義](index.html)
- [技術設計](design.html)
- [コントリビューションガイド](CONTRIBUTING.md)
- [セキュリティポリシー](SECURITY.md)

## ライセンス

MIT Licenseで公開しています。依存ライブラリおよび第三者データのライセンス情報は[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)を参照してください。
