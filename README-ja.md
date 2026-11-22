# LensLock

[English](README.md) | [简体中文](README-zh-CN.md)

custom firmware を導入したマルチカメラ iPhone の標準カメラ（`com.apple.camera`）で、選択したズーム倍率に対応する物理レンズを固定する Tweak です。設定画面なしでそのまま動作します。

[Apelin](https://github.com/owngoal-dev/Apelin) でビルドされ、**rootless**（`arm64`・`arm64e`）と **roothide**（`arm64e`）の両パッケージを提供します。

## 機能

- **物理レンズ固定（既定でオン）**：カメラの起動時やフォアグラウンド復帰時は常にロック状態で始まります。暗所や近距離でもズーム倍率どおりに物理レンズ（`0.5x` 超広角、`1x–2.99x` 広角、`3x+` 光学望遠）を使用し、動画撮影中も維持されます。`3x` で広角クロップ中に再ロックすると即座に光学望遠へ切り替わります。
- **自動マクロの常時無効化**：ロック解除中も超広角への自動マクロ切り替えは無効のままで、マクロ切り替えボタンも非表示になります。
- **ズームバー上押しジェスチャー**：ズームバーを上方向に押し上げると、ダンピング移動・ロックアイコン遷移・触覚フィードバック・上部カプセル通知とともにロック／自動切り替えをトグルします。ズームダイヤルは左右ドラッグと長押しでのみ開くため干渉しません。
- **最短撮影距離の警告表示**：使用中のレンズが最短合焦位置に達すると、上部の黄色い純正バッジで「May be out of focus」を表示します。手動の AE/AF ロック時は純正表示を優先し、録画中は非表示になります。

## 要件

| | |
| --- | --- |
| iOS | 16.0 以降（SF Symbol アニメーションは iOS 17 以降） |
| デバイス | 仮想マルチカメラ切り替え対応の iPhone |
| custom firmware | rootless または roothide、`mobilesubstrate`（ElleKit）が必要 |
| 検証済み | iPhone16,1（iPhone 15 Pro）/ iOS 17.3.1 / roothide |

## インストール

ブートストラップに合う `.deb`（rootless は `iphoneos-arm64`、roothide は `iphoneos-arm64e`）を [Releases](https://github.com/owngoal-dev/LensLock/releases) または OwnGoal ソース `https://apt.owngoal.dev/` からインストールしてください。respring は不要で、カメラを再起動すると反映されます。

## ライセンス

MIT ライセンス。[LICENSE](LICENSE) を参照してください。
