# HaishinKit for Swift：配信サービス接続検証レポート

**検証日：2026年11月30日（日本時間）** · <doc:streaming-compatibility>

**対象：2.3.3候補版（検証時点では未リリース）。** Main＋Bフレームの出力順序は未解決です。 H.264の6経路とAV1／VP8／VP9の対応経路で映像・ステレオ音声の復号を確認しました。音声パケットの保持と再生開始時計を修正して再試験しました。Bフレームの完全な並べ替えは別の対応です。

## このレポートの必要性

同じプロトコルに対応していても、サービスごとの実装や設定の違いで、接続できても配信や音声再生がうまくいかないことがあります。過去には次の報告がありました。

- [HaishinKit.kt #448](https://github.com/HaishinKit/HaishinKit.kt/issues/448)：RTMPコマンドの余分な引数によって、Cloudflare Streamで配信を開始できなかった事例。
- [HaishinKit.swift #1540](https://github.com/HaishinKit/HaishinKit.swift/issues/1540)：MuxへのSRT配信で音声が届かず、その後の修正で動作を確認した事例。

このため、実際の配信サービスで映像・音声の受信まで確認する接続試験が必要です。有料サービスの契約や配信・転送には費用がかかります。検証を継続して結果を公開できるよう、企業スポンサーの皆様に費用面での支援をお願いしています。

## 検証条件

- arm64 Mac、macOS 27.2.1 (26B131)、Xcode 27.2。配信と受信は同じMacです。
- MediaMTX 1.21.4、Cloudflare Stream。SDKで受信し、CloudflareのHLSのみFFmpeg 9.0.2で復号しました。
- 共通の60秒動画に配信時刻・フレーム番号を重畳。SDR 1280×720、30 fps、目標3 Mbps、keyframe間隔2秒。
- H.264は原則Baseline 3.1・Bフレームなし。Mainの追加試験は下記参照。AOM／VPXをアプリ全体に登録してAV1／VP8／VP9を選択しました。
- 48 kHz・2ch・目標128 kbps。RTMP/SRTはAAC-LC、WHIPはOpus。左440 Hz／右880 Hz。
- ローカル配信35〜50秒、受信20秒（Mainは30秒）。Cloudflareは50秒配信、HLSはメディア15秒、WHEPは20秒観測。方式は順番に実行しました。

## H.264：ローカルと配信サービス

### MediaMTX

| 経路 | 映像・音声 | 有効マーカー | 中央値 ms | p95 ms | 最大 ms |
|---|---|---:|---:|---:|---:|
| MediaMTX RTMP → RTMP | 復号を確認 | 544 | 109.1 | 113.0 | 116.5 |
| MediaMTX SRT → SRT | 復号を確認 | 544 | 386.5 | 391.2 | 395.3 |
| MediaMTX WHIP → WHEP | 復号を確認 | 547 | 89.6 | 93.6 | 98.0 |

### Cloudflare Stream

| 経路 | 映像・音声 | 有効マーカー | 中央値 ms | p95 ms | 最大 ms |
|---|---|---:|---:|---:|---:|
| Cloudflare RTMPS → HLS | 復号を確認 | 270 | 25011.4 | 31574.0 | 32001.2 |
| Cloudflare SRT → HLS | 復号を確認 | 329 | 9575.5 | 12913.2 | 13437.0 |
| Cloudflare WHIP → WHEP | 復号を確認 | 544 | 112.0 | 116.7 | 124.2 |

![H.264経路ごとの遅延中央値とp95。各パネルで軸と単位が異なります。](streaming-local-hosted-latency.png)

時刻重畳から復号映像までの遅延です。実表示は含みません。HLSはバッファリングと追い付き復号を含むため、SDKコールバックと性能を直接比較できません。各パネルの軸・単位を分けています。

## AV1／VP8／VP9

| 経路 | 映像・音声 | 有効マーカー | 中央値 ms | p95 ms | 最大 ms |
|---|---|---:|---:|---:|---:|
| MediaMTX AV1 / Enhanced RTMP | 復号を確認 | 544 | 37.4 | 41.7 | 42.7 |
| MediaMTX VP9 / Enhanced RTMP | 復号を確認 | 550 | 19.1 | 22.3 | 65.0 |
| MediaMTX VP8 / WHIP → WHEP | 復号を確認 | 574 | 13.7 | 16.3 | 18.1 |
| MediaMTX VP9 / WHIP → WHEP | 復号を確認 | 550 | 16.8 | 20.8 | 42.2 |

![追加コーデックの確認済み経路における遅延。](streaming-codec-latency.png)

RTMPのVP8も試しましたが、MediaMTX 1.21.4がfourCC `vp08`を拒否しました。これは未確認の経路であり、成功として数えていません。AV1／VP9のEnhanced RTMPとVP8／VP9のRTC経路は確認済みです。Cloudflareで追加コーデックの対応は検証していません。コーデック間の同一画質比較や処理能力の保証ではありません。

## Mainプロファイルと再生順序

MediaMTXのRTMP読み出しを独立に観測し、実際のMain・Level 3.1・1280×720を確認しました。Bフレーム無効時はB=0、有効時は180フレーム中B=132。PTS/DTSとcomposition offsetは`73a09ab4`で確認しています。後続の`36711adf`はSDK映像受信だけの変更で、配信側は同じです。

### MediaMTX

| 経路 | 並べ替え許可 | 有効マーカー | 逆戻り | 測定ソース |
|---|---|---:|---:|---|
| MediaMTX RTMP → RTMP | false | 844 | 0 | `36711adf` |
| MediaMTX RTMP → RTMP | true | 864 | 191 | `36711adf` |

時計修正前は30秒の受信でソース番号が399回逆戻りしました。時計だけを修正した今回の測定では、有効マーカー864個で番号・PTSの逆戻りが191回残りました。映像・音声の復号は確認できましたが、このMain＋Bフレームの経路は出力順序の判定に不合格です。過去のPTSを持つフレームの除外は行わず、シーク・時刻の一周を考慮した並べ替えの完全対応は別PRに分離します。旧案の逆戻り0回という結果は撤回した処理によるもので、現在の候補版の結果としては使用していません。

![H.264 MainのBフレームを含む映像について、修正前後の出力順序を比較。](streaming-main-frame-order.png)

### Cloudflare Stream

Mainを要求したHLS受信は両設定とも2回目で成功しました。初回の受信起動失敗後の再試行です。Cloudflareの入力SPSは直接観測しておらず、受信HLSだけで入力プロファイルを証明していません。

| 経路 | 並べ替え許可 | 有効マーカー | 逆戻り | 測定ソース |
|---|---|---:|---:|---|
| Cloudflare RTMPS → HLS | false | 270 | 0 | `c1fb6dc0` |
| Cloudflare RTMPS → HLS | true | 222 | 0 | `c1fb6dc0` |

## 再開始と初回受信

ローカルのH.264 RTMP/SRT/WHIPは、同じサーバー・パスで停止後に新しいSessionを作り、各2回配信・受信して成功しました。強制的な回線断や同じSessionの自動再接続とは異なる試験です。

| 経路 | 初回映像 秒 | 初回音声 秒 | 音声の観測点 |
|---|---:|---:|---|
| Cloudflare RTMPS → HLS | 20.780 | 20.790 | PCM file write |
| Cloudflare SRT → HLS | 5.145 | 5.154 | PCM file write |
| Cloudflare WHIP → WHEP | 3.383 | 1.371 | Decoded callback |

受信要求からの時間です。HLS音声は初回PCMファイル書き込み、WHEPは復号コールバックです。RTMPSのHLSは初回起動に失敗して再試行しました。表は成功した要求からの時間で、失敗を含む総時間ではありません。

## コールバック間隔

![単調時計で計測した映像復号コールバック間隔。破線は30 fpsの33.3 ms。](streaming-callback-intervals.png)

HLSの追い付き復号は除外しました。軸の範囲は経路ごとに異なります。これは実画面の滑らかさ、表示フリーズ、音声遅延、A/V同期の測定ではありません。

## 発見した不具合と修正

- [#2031](https://github.com/HaishinKit/HaishinKit.swift/pull/2031)：2.3.2の`VideoCodecSettings.init`を関数参照で利用するコードのソース互換性を復元。
- [#2032](https://github.com/HaishinKit/HaishinKit.swift/pull/2032)：RTMP受信のAACパケットと時刻を非同期処理前に保持。修正前にAV1／VP9経路で失敗した音声トーン判定は修正後に通過。
- [#2033](https://github.com/HaishinKit/HaishinKit.swift/pull/2033)：映像だけの再生開始時計。フレーム除外は撤回し、AudioPlayerがある場合の時計と過去のPTSの受け入れを維持します。

## 計測の定義と限界

- 同一Macの時計、時刻マーカー分解能1 ms。時計調整の不確かさは未計測。p95はnearest-rank法です。
- 合格は配信完了、進む映像マーカー、逆戻りなし、PCM量・中央1秒のRMSと左右トーンの判定によります。全区間のフレーム・音声欠落の監査ではありません。
- 2回のローカル試験のグラフは最後の受信窓を使い、試行を合算していません。新しい受信窓によるばらつきを含みます。
- 実機、HDR／10 bit、AV1のハードウェア非対応端末での強制ソフトウェアfallback、実表示・スピーカー、A/V同期、長時間、回線損失は未検証です。AV1の受信デコーダー経路は独立に識別していません。
- 結果は記載環境での観測であり、事業者の認定や本番動作の保証ではありません。Cloudflareの稼働版は未記録です。

## 再現と測定ソース

- 再測定したSDK受信経路：[`36711adf`](https://github.com/HaishinKit/HaishinKit.swift/commit/36711adf8b03b2f2df14fb964cdb4b3edcd94dae)（#2031〜#2033を含む）。Cloudflare RTMPS/SRTのHLS結果は[`80086898`](https://github.com/HaishinKit/HaishinKit.swift/commit/800868989f8ea11aa297611b36406b099b4e1b86)。Cloudflare MainのHLS試験は`c1fb6dc0`。後続の変更はSDK映像受信に限定され、このHLS受信と配信には影響しません。
- VP8/RTMPの拒否を確認した試行は`c1fb6dc0`です。`36711adf`では再試験しておらず、成功した受信経路には含めません。
- 素材の生成元：`578c0aa845e1eaf98fa3d1e7c6ebc35506eaae4c`。SHA-256：`9586eb2dc7f64adb3d423a98b1ff451e1d03d9df0a227da01608eca95f16cfd1`。今回も同じ確認済み素材を再利用しました。
- [機密情報を除いた測定値](https://github.com/HaishinKit/HaishinKit.swift/blob/4f8e546cf8a1b9a75da4aa5fd68a7fab835fbef5/HaishinKit/Sources/Docs.docc/Resources/streaming-2.3.3-measurements.json)。
- ソース固定、素材ハッシュ確認、逐次送受信、PTS/マーカー順序・PCM判定・再試行の記録を行います。機密情報を除いた数値をグラフ化しています。URL・認証情報・録画は掲載しません。

## 継続への支援

こちらのレポートに必要なサービスの契約はスポンサー費用から捻出されています。[GitHub Sponsors](https://github.com/sponsors/shogo4405)からの支援を、サービス利用、配信・転送、実機、モバイル回線、試験・レポート作成に活用する方針です。結果は公開し、マイナーリリースごとに同じURLで更新します。過去の版はGit履歴に残します。
