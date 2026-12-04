# macOS 視聴用の低遅延超解像検証

2026-12-03、基点 `0e0ce9e4` に対する未コミットのサンプル変更で検証。MacBook Pro (MacBookPro18,3)、Apple M1 Pro 8コア、16 GB、macOS 27.2.1 (26B131)、Xcode 27.2 (27B52)。他の端末で同じ対応倍率になるとは限らない。

視聴画面の **超解像 / Super Resolution (2×)** をオンにすると、デコード・再生時刻調整後の映像だけを処理する。既定オフ。受信・再生を止めずに切り替え可能。送信ビットレート、エンコード、録画、音声には変更を加えていない。macOS 26未満では無効、既存のdeployment targetは変更していない。

## 実機対応と通常サンプルの受信経路

`VTLowLatencySuperResolutionScalerConfiguration.isSupported == true`。

| 実入力 | supportedScaleFactors | 超解像の実出力 | 出力PTS |
| --- | --- | --- | --- |
| 640×360 | [1.5, 2.0] | 1280×720 | 入力と一致 |
| 640×480 | [1.5, 2.0] | 1280×960 | 入力と一致 |
| 64×64 | [] | 64×64の通常表示 | 入力と一致 |

通常のビルド済みmacOSサンプルを起動し、FFmpeg 9.1 (`/opt/homebrew/opt/ffmpeg-full/bin/ffmpeg`) のローカルSRT listenerからH.264を受信。入力は動く `testsrc2`、30 fps、YUV420、libx264 ultrafast/zerolatency、Bフレームなし、GOP 60、映像のみ。FFmpeg由来の合成映像だが、ここでは実際にSRT→MPEG-TS→デコーダー→MediaLink→StreamOutput→超解像→PiPHKViewを通している。MediaMTXや外部サービスの相互接続試験ではない。

最終コードで同じ接続を維持したまま通常／超解像を各20秒測定した。設定・読出しは通常サンプル内の認証付きローカルMCPを使用。超解像側は準備後2秒待って測定。平均処理時間はバッファ変換・非同期処理・MainActorへの復帰を含む概算で、セッション準備を除く。

| 実入力 | 通常の表示投入fps | 超解像の表示投入fps | 超解像平均処理時間 | 超解像によるスキップ |
| --- | --- | --- | --- | --- |
| 640×360 | 29.99 | 29.99 | 8.3 ms | 0 |
| 640×480 | 30.02 | 30.03 | 7.5 ms | 0 |

表示投入fpsはPreviewControllerからレンダラーへ渡した枚数の差／monotonic実時間。物理表示fpsではない。期間境界に処理中の1枚が含まれるため入力と出力の差分が1枚ずれる場合がある。超解像のPTS一致フラグは両ケースtrue、最終スナップショット時の累積処理済み枚数はそれぞれ656、658。処理前の既存PlaybackMetricsでも約30 fps、PTS逆行0。ネットワークやデコーダーより前の損失は超解像のスキップ数に含まない。

64×64は倍率が空配列のためセッションを作らず、`2× unavailable ... Normal scaling` と表示。5秒間隔の観測で通常表示フレームが150→300へ進み、超解像処理済み0、出力寸法64×64を維持した。

## 画面での操作

- 通常の視聴画面でオフからオンをクリックし、再生中のまま640×360→1280×720、動く映像、処理時間・スキップ数表示を確認。
- 最終ビルドの640×480受信中にオンからオフをクリックし、「再生中」を維持して `Normal scaling` と通常映像へ戻ることを確認。MCPでもその後986入力／986表示投入、640×480、処理済み0を確認。
- 起動時の既定オフも確認。小窓・MTHKView・ライトモードの実表示は未検証。実表示の観察はダークモードのPiPHKView。

## デコーダーを通さない合成バッファの確認

`scripts/PlaybackSuperResolutionProbe.swift` はサンプルと同じworkerを直接呼ぶ。各90枚のIOSurface付きNV12バッファで出力寸法・PTS・durationをassertし、全180枚で成功。30 fps相当のPTSを付けているが、このプローブ自体はペーシングせず処理するため表示fps試験ではない。

| 入力 | 平均処理時間 | 最大処理時間 | セッション準備時間（同じ実行） |
| --- | --- | --- | --- |
| 640×360 | 7.63 ms | 18.26 ms | 88.73 ms |
| 640×480 | 7.33 ms | 18.45 ms | 28.53 ms |

初回の別実行では640×360の準備に185.4 msを要した。モデルのキャッシュ状態は制御していない。準備は専用actorで実行し、その間は通常表示を続ける。処理中は1枚のみ保持し、遅い端末でも待ち行列を伸ばさない。切り替え・停止・入力寸法変更時は世代IDで古い出力を破棄し、セッション終了もworker側で行う。

再実行:

```sh
/usr/bin/ruby scripts/with_xcode.rb xcrun swiftc -parse-as-library \
  Examples/macOS/PlaybackSuperResolution.swift scripts/PlaybackSuperResolutionProbe.swift \
  -o /tmp/hk-sr-probe
/tmp/hk-sr-probe
```

## ビルドと限界

`/usr/bin/ruby scripts/with_xcode.rb xcodebuild -project Examples/Examples.xcodeproj -scheme 'Example macOS' -configuration Debug -derivedDataPath /tmp/hk-super-resolution-build CODE_SIGNING_ALLOWED=NO build` が成功。workerとプローブは `-target arm64-apple-macos15.5` でも型チェック成功。今回無関係の既存コーデック変更を保持した作業ツリーでのビルドであり、クリーンな基点のみをビルドした結果ではない。Xcodeが再生成したPackage.resolvedは元へ戻した。

非対応端末、macOS 26実機および26未満の実行、HDR、途中の解像度変更、初期化・処理エラーの強制注入、長時間負荷、画質の定量評価、音声/A-V同期、ガラスからガラスの遅延、物理ディスプレイのフレーム落ちは未検証。初期化・処理例外時の通常表示フォールバックは実装済みだが、実際の強制失敗では検証していない。短時間のスキップ0は、全端末・全負荷での30 fps保証を意味しない。

APIの利用可否と入力寸法別倍率を実行時に確認する。今回のSDKではモデル状態・ダウンロードAPIは高品質の `VTSuperResolutionScalerConfiguration` にあり、低遅延クラスには公開されていないため、別クラスのAPIを推測で呼んでいない。

参考: [Apple API](https://developer.apple.com/documentation/videotoolbox/vtlowlatencysuperresolutionscalerconfiguration)、[Apple DTSの説明](https://developer.apple.com/forums/thread/821701)、[動作サンプル](https://developer.apple.com/documentation/VideoToolbox/enhancing-your-app-with-machine-learning-based-video-effects)、[WWDC25](https://developer.apple.com/videos/play/wwdc2025/300/?time=826)。

## PR用の独立worktreeでの再検証

同日、最新の上流main `0e0ce9e4` から独立worktreeを作り、超解像関連のみを含む実装コミット `db58283574e186fada031025668853dad0753c82` を検証した。元の作業ツリーのコーデック変更は含めていない。上記の最初の測定値を新しい測定として流用せず、以下を別実行の結果として記録する。

- 通常のmacOSサンプルDebugビルド成功。`-derivedDataPath /tmp/hk-super-resolution-pr-build` を使い、ほかは上記の標準ビルド引数と同じ。最初の準備ではworktree末尾名によるSwiftPM identity不一致、および外部SourcePackagesキャッシュ指定による既存ライセンス生成の失敗があり、末尾名を `HaishinKit.swift` とし標準キャッシュ配置へ戻して解消した。実装変更によるコンパイル失敗ではない。
- 既存 `Examples/Tests/macos_mcp_models.rb` は表示コントローラーを個別コピーするため、新workerもその一覧へ追加した。`LIBDISPATCH_COOPERATIVE_POOL_STRICT=1 SWIFT_BACKTRACE=interactive=no` と指定Xcodeで実行し、3 suites / 19 tests成功。ローカルのフル `fastlane review` と同等の検証ではない。
- 同一の実装6ファイル（画面・モデル・表示コントローラー・MCPアダプター・worker・プローブ）は、前回UI操作で確認したファイルとSHA-256一致。今回は独立ビルドの通常アプリを新規起動し、認証付きローカルMCPから同じ視聴設定を操作した。画面クリックの再実行ではない。
- 同じFFmpeg 9.1のH.264/30 fps入力から通常SRT受信・デコード・表示経路を各モード20秒測定。640×360は通常29.97 fps／超解像29.98 fps、1280×720出力、平均8.7 ms、スキップ0。640×480は通常29.98 fps／超解像29.98 fps、1280×960出力、平均7.3 ms、スキップ0。両方PTS一致。負荷と境界の違いにより初回測定との差がある。
- 64×64入力も通常の受信経路で再確認。空配列の倍率・超解像処理済み0・64×64通常出力の進行を確認。
- worker単体の180枚プローブも成功。対応倍率は両方 `[1.5, 2.0]`。この再実行の平均処理時間は640×360が5.45 ms、640×480が8.16 ms、準備時間は288.13 ms／25.09 ms。30 fps表示試験とは別。

デバッグ用の認証情報、送信ログ、未加工の計測JSONはPRに含めない。Xcodeが再生成した依存ロックもPRの差分に含めない。
