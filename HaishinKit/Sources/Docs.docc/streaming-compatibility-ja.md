# 配信互換性

**2.3.3候補・マージ後main `3f209822`・測定日2026-11-30・リリースタグなし。**

- **動作確認：** MediaMTXとCloudflare Streamで、下記の経路による動画の進行と非無音の復号PCMを確認しました。Cloudflareの一部HLS条件は、2回目の起動要求で通過しました。
- **必要な設定：** 今回のBフレーム条件では、RTMP／SRTの再生バッファを300msにするとSDK出力の映像番号・PTSの逆戻りがなくなりました。既定値は0秒で、バッファを増やすと遅延も増えます。再生前に`try await stream.setBufferTime(0.3)`を設定します。
- **確認範囲：** 実画面の滑らかさ、スピーカーの実音、体感A/V同期は未測定です。停止・再配信には新しい接続とStreamを使用し、同一インスタンスの再利用や回線断からの自動復旧は確認していません。

**OK**は、その行で定めた動画・PCMと、対象条件では出力順の確認が通過したことを表します。実施して条件を満たさなかったものは**NG**、判定に必要な証拠が不足するものは**未確認**、今回の範囲外で実施しなかったものは**対象外**です。受信Codecの識別は、動画・PCMの成功と分けて記載します。

## MediaMTX

受信側はHaishinKitです。映像・音声Codec欄は配信設定を示し、独立に確認したプロファイル情報は測定詳細に残しています。

| 配信側 | 配信プロトコル | 受信プロトコル | 映像Codec | 音声Codec | 受信側 | 結果 | 注記 |
|---|---|---|---|---|---|---|---|
| HaishinKit.swift | RTMP | RTMP | H.264 | AAC | HaishinKit.swift | OK | 新しい接続で停止・再配信後も確認 |
| HaishinKit.swift | SRT | SRT | H.264 | AAC | HaishinKit.swift | OK | 新しい接続で停止・再配信後も確認 |
| HaishinKit.swift | WHIP | WHEP | H.264 | Opus | HaishinKit.swift | OK | 新しい接続で停止・再配信後も確認 |
| HaishinKit.swift | RTMP | RTMP | AV1 | AAC | HaishinKit.swift | OK | デコーダーのハードウェア／ソフトウェア選択は独立に未確認 |
| HaishinKit.swift | RTMP | RTMP | VP9 | AAC | HaishinKit.swift | OK |  |
| HaishinKit.swift | WHIP | WHEP | VP8 | Opus | HaishinKit.swift | OK |  |
| HaishinKit.swift | WHIP | WHEP | VP9 | Opus | HaishinKit.swift | OK |  |
| HaishinKit.swift | SRT | SRT | HEVC | AAC | HaishinKit.swift | OK | Bフレームなし |
| HaishinKit.swift | RTMP | RTMP | VP8 | AAC | HaishinKit.swift | 対象外 | 以前の試験で同じMediaMTX版が拒否。今回は再試験せず |

### Bフレームと再生バッファ

受信側はHaishinKit、音声CodecはAACです。映像Codec・プロファイル名は配信設定です。H.264 Mainの初回ローカル試行では、読出し側の実際のプロファイル・フレーム種別も独立に確認しました。

| 配信プロトコル | 受信プロトコル | 映像Codec・条件 | 再生バッファ | 結果 | 注記 |
|---|---|---|---:|---|---|
| RTMP | RTMP | H.264 Main・Bなし | 0ms | OK | |
| RTMP | RTMP | H.264 Main・Bあり | 0ms | NG | 比較条件。映像番号・PTSの逆戻りあり |
| RTMP | RTMP | H.264 Main・Bあり | 300ms | OK | 新しい接続で停止・再配信後も確認 |
| SRT | SRT | HEVC・Bあり | 0ms | NG | 比較条件。映像番号・PTSの逆戻りあり |
| SRT | SRT | HEVC・Bあり | 300ms | OK | 新しい接続で停止・再配信後も確認 |

## Cloudflare Stream

Codec欄の矢印は**配信設定 → 受信側で独立に確認したCodec**です。保存済みの結果から受信Codecを独立に識別できないため、動画・PCMが通過した行でも受信Codecは未確認としています。HLSとSDK再生は観測点を分けて扱います。

| 配信側 | 配信プロトコル | 受信プロトコル | 映像Codec | 音声Codec | 受信側 | 結果 | 注記 |
|---|---|---|---|---|---|---|---|
| HaishinKit.swift | RTMPS | HLS | H.264 → 未確認 | AAC → 未確認 | FFmpeg | OK | 2回目の起動要求で通過 |
| HaishinKit.swift | SRT | HLS | H.264 → 未確認 | AAC → 未確認 | FFmpeg | OK |  |
| HaishinKit.swift | WHIP | WHEP | H.264 → 未確認 | Opus → 未確認 | HaishinKit.swift | OK |  |
| HaishinKit.swift | RTMPS | HLS | H.264 Main・Bなし → 未確認 | AAC → 未確認 | FFmpeg | OK | 2回目の起動要求で通過 |
| HaishinKit.swift | RTMPS | HLS | H.264 Main・並べ替えあり → 未確認 | AAC → 未確認 | FFmpeg | OK |  |

Cloudflare入力側の実際のMain Profileは独立に観測していません。初回起動失敗も試行別データに残し、成功した再試行と区別しています。

## 測定詳細

既存の実測結果を表示し直したもので、今回の文書更新による接続試験の再実施はありません。受け入れ条件は21/21試行が通過しました。バッファなしBフレームの比較条件2試行はNGとして別集計です。

### 条件と制約

- arm64 macOS 27.2.1、Xcode 27.2、MediaMTX 1.21.4。Cloudflareは既存の試験用入力で別に測定しています。
- 同じSwift製SDR信号、720p30、約3Mbps、keyframe 2秒。RTMP/SRTはAAC、WHIPはOpus、48kHz stereo、左440Hz／右880Hzの復号PCMを確認します。
- SDKの基本・追加コーデックは20秒、Main/Bフレーム条件は30秒の受信要求です。Cloudflare HLSは15秒、WHEPは20秒です。起動待ちを含むため実際の復号観測区間は短くなる場合があり、枚数から直接FPSを比較できません。
- SDK受信には`AudioPlayer`を接続。映像の観測点は既存のPTS順キュー後の`StreamOutput`、音声は復号PCMです。バッファ設定ゼロでは、音声の開始は従来どおりPCMバッファ10個の蓄積を待ちます。
- 停止・再配信では接続とStreamを作り直します。同じインスタンスでの停止・設定変更・再開の競合と受信ループ重複は、既知の制約として残っています。今回の試験では検証しません。途中のフレーム／パケット欠落と受信側の帯域不足への対処も、ご指定により今後の範囲です。
- 実表示、スピーカーの実音、音声時計の進行、体感A/V同期、HDR、実機、長時間の時刻一周、回線損失耐性は未測定です。有限の待ち時間で全ての遅延フレームの順序を保証できず、同じ表示更新に複数枚がまとまる場合もあります。

### ローカル基本3方式と再配信

| 経路・条件 | 結果 | 映像枚数 | 番号／PTS逆戻り | 遅延 中央値／p95 ms |
|---|---|---:|---:|---:|
| h264-rtmp · 1 | OK | 552 | 0 / 0 | 16.3 / 22.0 |
| h264-rtmp · 2 | OK | 550 | 0 / 0 | 16.3 / 22.7 |
| h264-srt · 1 | OK | 547 | 0 / 0 | 297.1 / 318.1 |
| h264-srt · 2 | OK | 547 | 0 / 0 | 296.2 / 309.9 |
| h264-whip · 1 | OK | 570 | 0 / 0 | 15.6 / 20.2 |
| h264-whip · 2 | OK | 579 | 0 / 0 | 16.2 / 35.5 |

### 追加コーデック

| 経路・条件 | 結果 | 映像枚数 | 番号／PTS逆戻り | 遅延 中央値／p95 ms |
|---|---|---:|---:|---:|
| av1-rtmp · 1 | OK | 547 | 0 / 0 | 13.6 / 18.8 |
| vp9-rtmp · 1 | OK | 551 | 0 / 0 | 9.4 / 45.3 |
| vp8-whip · 1 | OK | 547 | 0 / 0 | 10.6 / 14.9 |
| vp9-whip · 1 | OK | 573 | 0 / 0 | 9.7 / 21.9 |
| hevc-srt (no B) · 1 | OK | 569 | 0 / 0 | 299.7 / 366.3 |

RTMP/VP8は、同じMediaMTX 1.21.4が以前の`0f91f162`測定で`vp08`を拒否したため、今回は再試験せず対象外としています。成功件数には含めません。VP8のWHIP/WHEPは別に確認しています。HEVCは並べ替え設定が渡るprofile指定のVideoToolbox経路を使用し、以前の共通ファクトリー経路による「Bなし」の条件誤りは流用していません。AV1の受信がハードウェアかソフトウェアかは独立に識別していません。

### Bフレームと300msバッファ

RTMPStream／SRTStreamでは再生前に`try await stream.setBufferTime(0.3)`を設定します。単位は秒、範囲は0〜1、既定値は0で、SRTソケットのlatencyとは別の設定です。

| 経路・条件 | 結果 | 映像枚数 | 番号／PTS逆戻り | 遅延 中央値／p95 ms |
|---|---|---:|---:|---:|
| main-no-b-buffer0 · 1 | OK | 870 | 0 / 0 | 17.0 / 23.7 |
| main-b-buffer0 · 1 | NG | 856 | 376 / 376 | 85.1 / 135.8 |
| main-b-buffer300 · 1 | OK | 843 | 0 / 0 | 396.5 / 444.2 |
| main-b-buffer300 · 2 | OK | 847 | 0 / 0 | 395.4 / 441.2 |
| hevc-b-buffer0 · 1 | NG | 865 | 328 / 328 | 385.6 / 1202.7 |
| hevc-b-buffer300 · 1 | OK | 841 | 0 / 0 | 694.7 / 736.4 |
| hevc-b-buffer300 · 2 | OK | 835 | 0 / 0 | 694.8 / 737.8 |

バッファなしのBフレーム行は比較条件です。300msの行を受け入れ条件とし、停止・再配信後も確認しています。番号とPTSの両方を検証し、過去のフレームを捨てる処理は加えていません。観測区間のキュー出力の結果であり、全てのBフレーム配信や実画面の滑らかさを保証しません。

![Bフレームの先頭100出力。逆戻り件数は各試行の全区間です。](streaming-main-frame-order.png)

### Cloudflare：試行別の数値

| 経路・条件 | 結果 | 映像枚数 | 番号／PTS逆戻り | 遅延 中央値／p95 ms |
|---|---|---:|---:|---:|
| h264-rtmps | OK | 270 | 0 / — | 25995.8 / 32005.1 |
| h264-srt | OK | 449 | 0 / — | 12666.3 / 16253.8 |
| h264-whip | OK | 547 | 0 / 0 | 24.5 / 33.5 |
| main-no-b-rtmps | OK | 270 | 0 / — | 25827.8 / 32486.6 |
| main-b-rtmps | OK | 447 | 0 / — | 11739.5 / 13761.9 |

RTMPS/SRTはFFmpegのHLS復号、WHIPはSDKのWHEPで観測しています。HLSのバッファと追い付き復号はSDK再生と別の測定点です。RTMPSのBaselineとMain/BなしのHLSは、いずれも2回目の起動要求で通過しました。データには初回起動失敗と再試行を残し、遅延値は選択した成功要求からの値です。Mainは送信設定値で、入力SPS・sliceは独立に観測していません。HLSのPTS順序は未測定で、0回とはしません。HLSの成功はSDKのRTMP再生順序の代用ではありません。

![ローカルSDK出力とCloudflare HLS/WHEPの遅延。軸と観測点は別です。](streaming-local-hosted-latency.png)

![追加コーデックのローカル遅延。](streaming-codec-latency.png)

### 過去のOBS・送信TS診断

以前の`0f91f162`では、OBS VideoToolboxのHEVC/SRT・Bありを871枚受信し、出力PTSの逆戻りは0回でした。既知の画像番号マーカーはありません。別に採取したMediaMTX読出しTSは875枚でFFmpeg警告なしでした。今回はマージ後mainでOBSを再測定しておらず、上の件数には含めません。

マージ前に直接採取した通常のHEVC+B、H.264 Main+B、HEVCのBなし送信TSでは、不正な時刻識別ビットとPCR逆戻りは0件、明示DTSのあるパケットに負のPTS−DTSはありませんでした。HEVCにFFmpeg警告はなく、H.264は`Increasing reorder buffer to 2`という警告を出して復号を完了しています。別途再現した負値／33bit境界の識別ビット不具合は測定対象のコードで修正済みですが、バッファなし再生の逆戻りとの因果関係は実証していません。追加のPTS上乗せは行っていません。MediaMTX読出しTSと送信直後のTSは区別します。

### 出力間隔と証拠

![SDK出力間隔。実画面のフリーズ回数ではなく、軸の範囲は独立しています。](streaming-callback-intervals.png)

破線は30fpsの33.3msです。コールバックのまとまりや間隔を画面のフリーズ回数へ読み替えません。中央1秒のトーン・RMSとサンプル数は全区間の欠落監査ではありません。遅延は同じMacの実行時マーカーからの値で、時刻分解能1ms、時計補正誤差は未測定です。

[秘密情報を除いた試行別データ](https://github.com/HaishinKit/HaishinKit.swift/blob/ce0ef4cdebf1eba7dd39c38d1ec12defebbf0595/HaishinKit/Sources/Docs.docc/Resources/streaming-2.3.3-measurements.json)に比較条件、起動失敗、未測定も残しています。SDKは`3f209822387d64e404a1998c428402aca77912b8`、共通信号SHA-256は`9586eb2dc7f64adb3d423a98b1ff451e1d03d9df0a227da01608eca95f16cfd1`。ツール、未加工の接続先ログ、時刻、録画は非公開です。

### 次回に確認する項目

配信・受信それぞれの実Codec／プロファイル、AV1デコーダーの実際の選択、遅延の最大値を優先して採取します。受信Codecの独立した記録と最大遅延は現在の集計に不足しており、過去の数値から推定して補いません。サービス入力側は視聴出力と別に観測できる場合に確認します。

実表示・実音・再生時計・A/V同期を確認する場合は、端末と観測方法を試験前に用意します。同一インスタンス再利用・損失・帯域不足の試験は、今回の対象外として保持し、今後の合意した範囲で扱います。
