# .scene 0.2.0 ローカル検証（2026-12-09）

リリース検証ではなく、権利台帳・PNG共有APIの開発検証。公開・push・PR・マージ・インストールは行っていない。

## 測定したコード

- Swift: `f655867dbdfbd1d070b757e6bd3f47cb36555c3a`（元の基点 4a6599df）
- Kotlin: `3e9bee6bbf21e6cd103c80ed632b5af578591d59`（元の基点 d088b1a0）
- macOS 27.2.1 / Apple Silicon、固定Xcode 27.2 (27B52)
- Android Studio付属OpenJDK 21.0.10、Gradle 9.4.1、Android SDKローカル環境
- 文書・検証記録のみの後続コミットは上記の実行コードを変更しない。

## Swift

`LIBDISPATCH_COOPERATIVE_POOL_STRICT=1 SWIFT_BACKTRACE=interactive=no /usr/bin/ruby scripts/with_xcode.rb swift test --filter 'Scene(File|Rights)Tests'`

25件成功（既存16 + 新規9）。旧ZIP・単体JSON、0.2.0保存読み込み、台帳必須、UTF-8、日本語・絵文字、未知権利フィールド/値、重複ID、旧パス/ZIP上限、未知ノードの作業用保持、PNG共有分離、条件付き/拒否/未確認、インライン除去、私的パス/署名URL拒否、Kotlinとの往復を確認した。

`/usr/bin/ruby scripts/with_xcode.rb /usr/bin/ruby Examples/Tests/scene_rights_import.rb`

実際のmacOSファイル取り込みアダプターを抜き出してコンパイルし、空台帳は取り込み可能、非空台帳は明示エラーになることを確認。現時点のエディターが台帳を無言で失わないための保護で、権利編集UIは追加していない。

`/usr/bin/ruby scripts/with_xcode.rb swift package --allow-writing-to-directory /tmp/scene-rights-docc generate-documentation --target HaishinKit --output-path /tmp/scene-rights-docc`

DocC生成成功。出力は一時ディレクトリーで、公開していない。

## Kotlin

`./gradlew :haishinkit:testDebugUnitTest --tests '*SceneFileTest' --tests '*SceneRightsTest' :app:testDebugUnitTest --tests '*SampleSceneFilesTest' --console=plain`

ライブラリー27件（既存18 + 新規9）、サンプル22件成功。新旧公開読み込み口、台帳/共有/未知情報拒否、往復、サンプル取り込み時の台帳消失防止を確認。

`./gradlew :haishinkit:dokkaGeneratePublicationHtml --init-script .github/gradle/dokka.init.gradle --console=plain`

Dokka生成成功。最初の初期化設定なしの実行では既存source set重複で失敗したが、リポジトリー既存のドキュメント用初期化設定で解決。JavaとAndroid SDKは既存のローカル環境を指定。

## 双方向の実ファイル検証

1. 両SDKの `writesInteropFixture` で、それぞれの公開保存/共有APIから作業用・共有用を生成。
2. 元ファイルを相手SDKのテスト資源へコピーし、`readsKotlinAndReturnsArchives` / `readsSwiftAndReturnsArchives` で読み込み・再保存。
3. 戻りファイルを元SDKへコピーし、Swift→Kotlin→Swift、Kotlin→Swift→Kotlinを読み込む回帰テストを実行。
4. `scripts/verify_scene_interop.rb ORIGINAL.scene RETURNED.scene` で、作業用・共有用×双方向の4組を比較。全組成功。

比較対象は展開後のエントリー名、JSON値、CREDITS文字列とPNGバイト列。ZIP圧縮やエントリー順のバイト一致は要求しない。任意項目の欠損/nullは同義として正規化する。

既知・未登録PNGは別の色・別のバイト列を持つ自作1×1 RGBA画像。共有には既知PNG1枚のみを残し、未登録PNGは実際に含まれず、同じID・配置の差し替え枠になる。fixtureのexample.org等の宣言は検証用の架空データで、第三者素材の許諾ではない。

Swiftの生成先は `build/scene-interop/`、Kotlinは `haishinkit/build/scene-interop/`。他SDK生成の固定入力と戻り入力は、それぞれ既存テストの資源ディレクトリーに保存。公式サイト草稿の `specs/scene/fixtures/` に配布候補4ファイルとPNGを集約。

| ファイル | バイト数 | SHA-256 |
| --- | ---: | --- |
| kotlin-rights-shared.scene | 1401 | `7dc8147070f95eac2690436203ae987aef26f3edee0ae783a8c46e068a0025a5` |
| kotlin-rights-working.scene | 1568 | `8494d09b9bda3b6f489e43674f7b8f5ee8c7f69a0f47784e553d684a35739363` |
| scene-rights.png | 70 | `2e9e614a233d1845c927cdda9175ec8bdf3929c242f4d2ad97a90547bf19974e` |
| swift-rights-shared.scene | 2512 | `def8706e495a18c29e788903fd41ca995dd023c44e29aa4b0f0885d950539109` |
| swift-rights-working.scene | 2634 | `eb0b47c98e1bfb25f0433fe96f386a9287f227d79e8753238edde5ba5c022336` |

## 共通案に対する初期実装の制約

ワイヤーフィールドは共通案のまま。未知の権利構造は保持不能なまま上書きせず、明示拒否する。未知SPDX文字列や独自URL/条件は保持し、許可を推論しない。

PNG共有の最初のプロファイルは、画像ノードIDと台帳IDの一致、sourceとmediaPathの完全一致を要求する。空elementsのscreen/containerと葉image/placeholderだけを扱う。未知ノードだけでなくtext/videoや画像の子ツリーも、安全に含める規則が未実装なので共有では明示失敗する。作業用では未知ノードを保持する。

公開URLは資格情報・query・fragmentのないHTTPSのみ。公開文字列のパス・URLも保守的に拒否する。任意の自由文が私的証憑かどうかを自動判定する機能はないため、台帳へは公開クレジットのみを渡す。法的適合を保証しない。権利台帳のない従来素材はunknownで、appBundlingは別宣言。

既存サンプルUIは非空台帳を保持できないため、取り込みを明示拒否する。ライブラリー経由の0.2.0読み込みは可能。

## 技術文書草稿

公式静的サイト専用ブランチの `/specs/scene/index.html` に英語版、`review-ja.html` に日本語確認稿。既存CSSを利用し、根のURL/言語構成/ナビ/サイトマップを変更していない。localhostでHTTP 200、英語/日本語の描画、相互リンクとローカル素材リンクの存在を確認。未公開草稿・noindexを明示。生成APIリファレンスへの重複仕様追加を目的にせず、承認後に参照リンクへ集約する候補。

## 未検証

- Swift全review lane、Kotlin全モジュール全テスト、実機iOS/Android描画、全プラットフォームの見た目一致。
- text/video等の共有プロファイルと、サンプルの権利編集・共有UI。
- 他SDK、公開配信、実素材の法的適合。ネットワーク配信の相互接続は今回の保存形式変更の対象外。
- 外部公開・本番ナビ反映。英語仕様と日本語確認稿の確認待ち。
