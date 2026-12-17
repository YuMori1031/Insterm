# 世界配信前の確認

## 広告とプライバシー

- Instermは起動時にUMPで同意情報を更新する。必要なフォームを表示し、UMPが広告リクエストを許可した場合にだけバナーを読み込む。ATTが許可されていなければ非パーソナライズ広告を指定する。
- 同意を変更する間は表示済みのバナーを外す。フォーム終了後に配信可否を再確認し、新しい設定で広告を読み込む。
- バナーは画面上部の専用枠に配置し、ターミナルや操作ボタンに重ねない。配信前にiPhoneの縦・横向きとiPadで表示面積と誤タップの有無をテスト広告で確認する。
- アプリ自身の端末内設定に使うUserDefaultsの理由を `PrivacyInfo.xcprivacy` に記載する。App Store Connectのプライバシー申告はReleaseアーカイブのプライバシーレポート、Google SDKのデータ開示資料、アプリの実際のデータの扱いを照合する。
- AdMobで欧州の規制対象地域と米国州法の同意メッセージが公開され、InstermのアプリIDに関連付いているか確認する。テスト端末で初回同意、拒否、設定の再表示、ATT拒否、オフライン、再起動を確認する。公開中の設定は管理画面で確認する。

参照 [Google UMP](https://developers.google.com/admob/ios/privacy) · [バナーの配置](https://support.google.com/admob/answer/6275345) · [Google SDKのデータ開示](https://developers.google.com/admob/ios/privacy/data-disclosure) · [Appleのプライバシー申告](https://developer.apple.com/app-store/app-privacy-details/)

## 暗号化と認証情報

- SSHとSFTPの通信にはlibssh2とOpenSSLを使う。ユーザー認証前にサーバー鍵のSHA-256フィンガープリントを照合し、保存済みの値が変わった場合は接続を中断する。
- 旧式SSHとの互換処理は、サーバーとの現行方式の交渉不成立時に、限定した旧方式で再試行する。通常の接続で旧方式を優先せず、再試行時もサーバー鍵を照合する。
- パスフレーズ付きで作成した鍵は、PBKDF2-HMAC-SHA256で導出した鍵とAES-GCMで保護する。秘密鍵とパスフレーズはKeychainで扱い、利用者が同期を選ぶ場合はiCloud Keychainを使う。ログにはサーバー出力が含まれ、サーバーが入力をエコーすると入力内容も記録され得る。
- Telnetの通信と認証は平文。アプリでは平文通信の確認を表示し、保存認証情報による自動ログインはホストごとの設定で有効にする。
- App Store ConnectではAppleプラットフォームの暗号APIに加え、同梱のOpenSSLを利用することを申告の判断材料にする。フランス配信を含む場合はフランス向けの暗号化申告要否を確認する。審査用のコードが発行された場合に設定し、すべての暗号化が免除対象であることを示すフラグは判定前に設定しない。

参照 [Appleの暗号化輸出コンプライアンス](https://developer.apple.com/help/app-store-connect/manage-app-information/overview-of-export-compliance/) · [暗号化に必要な書類](https://developer.apple.com/help/app-store-connect/reference/app-information/export-compliance-documentation-for-encryption/)
