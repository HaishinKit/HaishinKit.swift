# .scene 0.2.0 コレクション対応の検証

2026-12-10。未リリース0.2.0を改訂したローカル検証であり、リリース検証ではない。過去の単一シーン草稿の記録はGit履歴に残る。

## 実装内容を固定したコミット

- Swift: `f2fbb3e4`（専用branch `codex/scene-collection`）
- Kotlin: `9d4ca0df`（専用branch `codex/scene-collection`）
- 英日RFCXML草稿: `f5ae22c`
- 0.3.0へ上げず、標準manifestは `{"format":"haishinkit.scene","version":"0.2.0"}` のまま。

## 前の草稿からの差分

`scene.json` は `{"selectedIndex":1,"scenes":[...]}`。各要素はsnapshotを直接展開し、必須のresources辞書とrightsを追加する。文字列JSONや入れ子.sceneではない。新規出力ではroot rights.jsonを使わない。
resourcesはシーン別の元の論理名→共通media/&lt;sha256&gt;.&lt;ext&gt;。未知ノードのelementsやrights.mediaPathは物理名へ書き換えない。同bytes・同正規化拡張子は共有、同名異bytesや別拡張子は分離し、各シーンの台帳を統合しない。

新しい公開SceneCollectionは順序と選択位置を保持する。既存SceneFile.capture/初期化は1entryを扱い、保存は同じ形式の1要素collectionになる。単一シーン読込で複数entryは明示エラーにし、selectedIndexの1件だけを返して捨てない。
旧整数version1、manifestなしZIP、素材不要の単体snapshot、および前の未リリース0.2.0単一snapshot＋rights.jsonは読み込み専用互換。Studio独自のhaishinstudio.scenes/整数1はSDK標準として受理しない。アプリのworkspace追加・ID再採番・選択復元・UI・SDK参照更新はアプリ担当。

## 検証

- Swift関連57件成功。新SceneCollectionのほか既存SceneFile/Rights/ResourceProviderも実行。
- Kotlin関連56件、SampleSceneFilesTest23件成功。`:haishinkit:ktlintCheck`成功。
- 既存の公開Swiftモジュールにリンクしたproviderサンプル（@testableなし）とmacOS取り込みアダプターが成功。
- DocC、Dokka、RFCXMLのオフライン検証・英日HTML生成が成功。HTMLのローカルリンク・アンカー・日本語lang・fixture SHAを静的検証。
- 実.sceneでSwift→Kotlin→Swift、Kotlin→Swift→Kotlinを実行。順序・selectedIndex・snapshot・各台帳・論理map・全media bytesが一致。
- 2つの自作1×1 PNGを使う2シーンサンプルを生成。シーン別の同名素材、同bytesのPNG/PNG拡張子alias、別bin拡張子、台帳内だけで一意な同asset ID、denied/conditional、Unicodeを確認。
- 物理名とbytesのdigest、および論理名由来の拡張子一致を検証。欠損、改変された物理データ、不正・未使用の物理entry、未知メタデータ、symlinkを拒否。DEFLATE/data descriptor入力も確認。
- 256シーンの往復、257物理素材拒否、約9MiBの合計JSON拒否、65MiBを2シーンから参照した論理130MiBの拒否を確認。物理共有で論理128MiB予算を迂回しない。
- ファイルURLの分解Unicode表記を使っても、元の論理resourceキーのUTF-8表記を保持するSwift回帰テストを追加。
- 既存PNG/PAG/Lottie/未知・未参照bytesの保存は権限で除外しない。ハッシュは重複排除用の整合確認で、作者の真正性やDRMの保証ではない。

再現入口は固定Xcodeの `scripts/with_xcode.rb swift test --filter 'Scene(File|Rights|ResourceProvider|Collection)Tests'` とGradle wrapperの対応testクラス、`Examples/Tests/scene_resource_provider.rb`、`Examples/Tests/scene_rights_import.rb`。
`scripts/verify_scene_interop.rb` はcollection内の各rightsだけ任意null/欠損を同一視する。media/*.jsonはJSON値ではなくbytesで比較。クレジット書式差を許容する場合は `--allow-credit-format` を使い、台帳の全公開属性が残ることも検査する。

## 上限と未検証事項

1..256シーン、各sceneのlogical resources256、physical media全体256、各ledger256assets、logical media合計128MiB、scene.json8MiB、各snapshot/rights/CREDITS4MiB、manifest64KiB、ZIP260entries/136MiB。STORE相当のheader込み予算も共通検査し、新規writerはSTORE、readerはSTORE/DEFLATEを受理する。

今回の変更に対する新たな独立AIレビュー、フルCI、実機描画、StudioのGUI import→edit→export、PAG/Lottie再生、Flutter実機は未実施。HTMLの自動実表示はブラウザーのfile URL制限で未確認。公開・push・PR更新・マージ・リリースは今回行っていない。

