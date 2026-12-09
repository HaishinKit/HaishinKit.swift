# .scene 0.2.0 単一保存・権利情報のローカル検証

検証日: 2026-12-09。開発実装の検証であり、リリース検証ではない。
以前のPNG自動除外方式は撤回し、この記録と新しい単一保存サンプルで置き換える。

## 測定したコード

- Swift: `b243ed34c9f5d495b75d7c24c31712bbfd690d69`
- Kotlin: `a78e6666941406058046f5283f401f69eec391ef`
- macOS 27.2.1 / Apple Silicon、固定Xcode 27.2 (27B52)、OpenJDK 21.0.10、Gradle 9.4.1。
- 後続の検証記録・仕様書コミットは上記の実行コードを変更しない。

## 実装

Swiftは `SceneFile.encoded(includeCredits:)`、Kotlinは `SceneFile.write(includeCredits)` の単一保存API。
未公開の `sharedEncoded` / `writeShared` を削除した。権限・形式による素材除外、PNG限定、ノードIDと台帳IDの一致要求、差し替え枠生成、公開文字列/URLの自動加工は行わない。
渡された全素材、全snapshotノード、全台帳項目を保持する。denied/unknown/conditional、未登録素材、未参照素材も保持する。外部URL・リンク素材の自動収集は行わない。

`rights.json` の必須assetsに加え、任意のsceneを追加した。sceneは任意のtitle、creators、rightsHolders、sourceUrl、license、credit、modificationsを持つ。シーン構成の著作者・ライセンスを個別素材の権利と区別し、素材側を上書きしない。クレジットはシーン、各素材の順に同じ台帳から生成する。
台帳なしの既存入力は維持し、sceneのみ・assets空配列も保存できる。未知の権利構造や未対応版は無言で失わず明示拒否する。旧ZIPパス・サイズ・件数・CRC検証は維持する。

## Swiftの検証

`LIBDISPATCH_COOPERATIVE_POOL_STRICT=1 SWIFT_BACKTRACE=interactive=no /usr/bin/ruby scripts/with_xcode.rb swift test --filter 'Scene(File|Rights)Tests'`

26件成功（既存16 + 権利情報10）。新旧公開読み込み、UTF-8、全権限状態、PAG/Lottie/PNG/未参照素材の保持、未知ノード・インライン画像、全台帳、シーンのみの著作者情報、未知権利の拒否、双方向往復を確認。

`/usr/bin/ruby scripts/with_xcode.rb /usr/bin/ruby Examples/Tests/scene_rights_import.rb`

実際のmacOS取り込みアダプターで、素材台帳だけでなくsceneのみの台帳も消失させず拒否することを確認。既存サンプルUIは台帳を保持できないための保護であり、ライブラリーの保存制限ではない。

`/usr/bin/ruby scripts/with_xcode.rb swift package --allow-writing-to-directory /tmp/scene-single-docc generate-documentation --target HaishinKit --output-path /tmp/scene-single-docc`

DocC生成成功。

## Kotlinの検証

`./gradlew :haishinkit:testDebugUnitTest --tests '*SceneFileTest' --tests '*SceneRightsTest' :app:testDebugUnitTest --tests '*SampleSceneFilesTest' :haishinkit:dokkaGeneratePublicationHtml --init-script .github/gradle/dokka.init.gradle --console=plain`

ライブラリー28件（既存18 + 権利情報10）、サンプル22件成功。Dokka生成成功。既存のドキュメント用初期化設定を使用し、Java/Android SDKは既存環境を指定。

## 実ファイルの相互検証

両SDKのwritesInteropFixtureを公開保存APIで実行し、相手SDKへ渡して読み込み・再保存。戻りを元SDKへ渡し、Swift→Kotlin→Swift、Kotlin→Swift→Kotlinを実際に読み込んだ。

`scripts/verify_scene_interop.rb ORIGINAL.scene RETURNED.scene` による両方向の比較も成功。展開後のエントリー構成、JSON、CREDITSと全素材バイト列が一致。ZIP圧縮バイト列は比較せず、任意項目の欠損/nullは正規化する。

各サンプルはPNG2枚、最小Lottie JSON、.pag転送検証用の不透明バイト列、未参照バイナリーの5素材を持つ。全4素材台帳項目とsceneの著作者・ライセンスも保持。台帳はノードと異なるIDを使う。PAGはバイト保持の試験であり、実際に再生できるPAGファイルではない。素材・宣言は自作/架空の検証用で、第三者素材の許諾を意味しない。

生成先はSwiftの `build/scene-interop/`、Kotlinの `haishinkit/build/scene-interop/`。相手SDKの入力と往復入力は各リポジトリーのテスト資源に保存。公式サイト草稿の `specs/scene/fixtures/` に単一保存サンプル2個とPNGを集約した。

| ファイル | バイト数 | SHA-256（検証記録用） |
| --- | ---: | --- |
| kotlin-rights.scene | 2511 | `9af1f48e8f951fbd7fe56bf716221458c7d30c97597313f6c785bec8d84d27d1` |
| scene-rights.png | 70 | `2e9e614a233d1845c927cdda9175ec8bdf3929c242f4d2ad97a90547bf19974e` |
| swift-rights.scene | 5175 | `9d1659b0511cf33ff8d38d80b68761f55b75916db886f35b1afd4de054e26bab` |

このSHA-256表は再現確認用で、.sceneの読み込み時検証・改変検知機能ではない。

## RFC形式の仕様草稿

IETF RFCXML一般テンプレート（https://authors.ietf.org/en/templates-and-schemas）を使用し、英語・日本語のRFCXMLを正本にした。正式なRFC番号やIETF提出・承認を主張せず、未公開プロジェクト草稿と明示。
Abstract、Status of This Memo、番号付き仕様、要件用語、Security Considerations、IANA Considerations、規範的/参考文献を含む。シーン著作者・ライセンス、全素材保持、Flutter旧版の対応範囲、他SDKとの実ファイル相互試験が未実施であることも記載。

xml2rfc 3.31.0の標準スキーマ検証・HTML生成が両言語で成功。再生成は `XML2RFC=xml2rfc ruby specs/scene/render.rb`。RFC生成物にプロジェクト内の移動リンクのみ追加する。localhostで両ページのHTTP 200と実表示、相互リンク、ローカル素材・XMLリンク、節アンカー、JSON例、非公開パス非混入を確認した。サイトのルート・言語構成・本番ナビ・サイトマップは変更していない。

## 今回行わないこと・未検証

- 書き換え検知・ハッシュ台帳・電子署名は、ユーザーの指定により次版以降へ延期。ZIPを解凍して素材を変更し再圧縮した場合の検知や、原作者の内容保証は行わない。CRCは破損検査であり真正性保証ではない。
- DRM、改変防止、再配布制限の強制、法的適合保証。
- 実PAG/Lottieの描画・再生、外部画像/フォントの自動収集、OS間の見た目一致。
- Swift全review lane、Kotlin全モジュール全テスト、実機iOS/Android、Flutterアプリ経由の台帳保持、他SDKとの実ファイル相互試験。
- サンプルの権利編集UI。既存サンプルは非空素材台帳またはscene付き入力を明示拒否し、情報消失を防ぐ。
- 公開・push・PR・マージ・Studioへのインストールは行っていない。


## カスタムTimerScreenObjectの添付例（2026-12-09 追記）

- Swiftサンプル・テスト: `05d516a54fba41aaa4ce8cd7c9e1050dd5de8d7a`
- Kotlinテスト: `604eead46c62820d927e7d1090ba07787afb3a6a`
- 保存形式のコア実装に変更はない。既存APIで任意ノードと同梱素材を保持することを具体例で確認した。
- `custom-timers.scene` は13863バイト、SHA-256 `6a61e392d74e752b71d7e727b2233a2beaf18d173737b7ddb90a8e0d255de1b8`（再現確認用）。

`example.timer`型の2ノードにcountdown/countupを記録し、両者が`clockImage: media/clock.png`と`clockAssetId: clock-face`を共有する。停止状態、時間設定、サイズ・配置、シーン著作者と画像の台帳を含む。時計は外部画像やフォントを用いず生成した96×96 PNG。リポジトリーのBSD-3-Clauseライセンス本文を台帳に含め、宣言値はunknownでも画像を保持する。

生成手順は固定Xcodeを使い、ScreenObjectSnapshot.swift、SceneFile.swift、SceneRights.swiftと`scripts/generate_custom_timer_scene.swift`をxcrun swiftc -parse-as-libraryでコンパイルし、生成ツールへ出力ディレクトリーとLICENSE.mdを渡す。最終ファイルはサイトのfixtures、Swift/Kotlin双方のテスト資源へ同一内容で保存した。

追加後の対象テストはSwift28件、Kotlin30件が成功。両SDKで未知タイマーの不可視オブジェクト化・snapshot再取得を通して元の設定が残り、読み込んだresources/rightsを渡して再保存すると時計PNGも残ることを確認した。Kotlinで再保存した実ファイルをSwift公開SceneFile(data:)へ戻し、ノード・台帳・画像の一致を確認。再出力を含め、展開後の全エントリー・JSON・CREDITS・画像バイト列の比較も成功した。

DocC/Dokka生成、英語・日本語RFCXMLの検証とHTML生成に成功。RFC草稿5.1節へ添付リンクとカスタムノードの完全なJSON例を追加し、実表示・節アンカー・素材リンク・ダウンロードのHTTP 200/application/octet-streamを確認した。

任意型の意味や素材収集はカスタム実装が定義する。画像のバイト列をresourcesに明示的に渡す必要があり、台帳のmediaPathだけから取得はしない。このサンプルはタイマーの保存契約を示すもので、SDKにタイマー描画機能を追加したものではない。実行中のタイマーや時計描画の動作、全アプリテストは今回追加で実行していない。公開・push・PR・インストールは行っていない。


## 2026-12-09 カスタムScreenObjectの素材提供API

測定対象: Swift f4245f70、Kotlin 54775016。仕様草稿 9c4f163。
SceneResourceProvider.sceneResources() が SceneResources（名前付きbytesと素材台帳）を返し、SceneFile.capture がルートとコンテナ配下を収集する。SwiftはScreenActor、Kotlinは編集と直列化した所有スレッドで実行する。アプリ側の型別収集は不要。同名同bytes・同ID同宣言は重複排除し、競合・不正パス・循環・提供失敗・上限超過は失敗する。インポートした未知要素や未参照素材は読み込み済みresources/rightsをベースとして渡す。provider対応は明示的であり、任意のフィールド探索やURL取得は行わない。

SwiftのSceneFile/Rights/ResourceProvider関連35テスト、Kotlin同39テストが成功。公開HaishinKitモジュールを利用する外部Swiftサブクラス（@testableなし）で elements のoverrideとproviderを実行した。検証入口は Examples/Tests/scene_resource_provider.rb。従来のコアソース直接コンパイルより、この外部利用テストを新しい再現手順とする。

Swift/Kotlinそれぞれproviderオブジェクトから生成した時計画像付きタイマー.sceneについて、既存custom-timers.sceneと展開後のJSON・エントリー・CREDITS・素材bytesが一致。Swift生成はアーカイブbytesも同一（SHA-256 6a61e392d74e752b71d7e727b2233a2beaf18d173737b7ddb90a8e0d255de1b8）。ワイヤー形式0.2.0や添付ファイルの変更は不要だった。これはファイル保存検証でありタイマーの描画実装ではない。

DocC、Dokka、英日RFCXMLの再生成が成功。ローカルブラウザーで仕様表示を確認。フルCI・実機描画・アプリUI統合は未実施。改ざん検知は引き続き次版以降。公開・push・PRは実施していない。


## 2026-12-09 PR前の最終検証

Swift実行コード `81c0ccec` の関連44テスト、外部公開モジュールを利用するproviderサンプル、macOS取り込みアダプター、DocC生成が成功。Kotlin実行コード `d7a01548` の関連42テスト、ktlint、Dokka生成が成功した。独立レビュー3回の指摘を反映し、最終回後の修正は回帰テストで検証したが、追加の独立レビューは行っていない。

最終修正には、既存APIシグネチャの維持、UTF-8／結合文字の扱い、未知権利の厳密デコード、エンコード後の上限検査、大きなJSONの非破壊保存、Kotlinの子要素の位置・親追従サイズ保持を含む。重複JSONキー、およびNFC正規化後に衝突するelementsキーは対応範囲外と仕様に明記した。

SwiftとKotlinの最終公開APIで実際の.sceneを読み込み・再保存し、ルートJSON・台帳・全media bytes（Lottie JSONもbytes比較）・CREDITSの一致を再確認。タイマーprovider生成物も既存添付.sceneと展開後一致。端末での描画、アプリのimport→edit→export、PAG/Lottie再生、フルCIは未検証。
