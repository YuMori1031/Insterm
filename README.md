## プロジェクト名
### Insterm

## 概要
SSHを使用してリモートアクセスできるシンプルなSSHクライアントアプリです。

アプリにホスト名（IPアドレス等）、ユーザー名、パスワード、ポート番号を指定することで、SSHを使用してリモートログインができます。
初回接続時は、表示されたホスト鍵のフィンガープリントをサーバー管理者に照合し、一致した場合に「信頼して接続」を選びます。次回以降は確認済みの鍵と照合し、鍵が変わっていれば接続を拒否します。ログイン後はターミナル画面でコマンドを操作できます。

[![appstore-logo](https://github.com/user-attachments/assets/9d4462eb-8b41-4b8d-a1b0-7ee947911ebf)](https://apps.apple.com/us/app/insterm/id6742595334)

## 環境構築
1. リポジトリをclone 

- *git clone https://github.com/YuMori1031/Insterm.git*

2. Swift Package Managerで依存関係を解決

- `Insterm.xcodeproj` をXcodeで開くと、`Package.resolved` に記録された依存関係が解決されます。
- 初回ビルドでLicenseListの `PrepareLicenseList` を有効にする確認が表示された場合は、配布元を確認してから `Trust & Enable` を選択してください。

## SSH回帰テスト

`xcrun simctl list devices available` でiOSシミュレータのUDIDを確認し、リポジトリのルートで実行します。

```sh
./Scripts/test-ssh-regression.sh <iOSシミュレータのUDID>
```

ローカルのテスト用SSHサーバーと一時鍵を使い、未確認・変更済みのホスト鍵、誤ったパスフレーズ、正しいRSA鍵での対話シェルを確認します。

## 開発情報

| 項目 | バージョン |
| ---- | ---- |
| Xcode（動作確認） | 27.2 |
| Swiftツールチェーン（動作確認） | 6.4.2 |
| 対応OS | iOS 17.0以上 |

## 使用ライブラリ
- *LicenseList*

アプリで利用しているライブラリのライセンス一覧を生成するライブラリです。

- *SwiftTerm*

ターミナルエミュレーションを行うためのライブラリです。

- *SwiftSFTP*

同梱されるlibssh2で、SSHのホスト鍵検証、パスワード・秘密鍵ファイルによる認証、対話シェルを扱います。libssh2とOpenSSLはSwiftPMがソースからビルドします。通信の暗号はAES-GCMとAES-CTRに限定します。鍵交換・サーバーのホスト鍵署名・MACにはSHA-1を許可しません。ユーザーのRSA鍵認証ではRSA SHA-2を優先します。

- *GoogleMobileAds*

アプリに広告を設置するためのライブラリです。

## バージョン管理
- GitHubを使用

## デザインパターン
- MVモデルを使用

## 参考情報
SSHサーバーの環境がない場合は、下記のようなサービスを検討ください。
- Test.Rebex.Net: *https://test.rebex.net*

## デモ画面
<img width="300" src="https://github.com/user-attachments/assets/032bedd1-9426-4100-9f1d-2a10c4697dbd" >
