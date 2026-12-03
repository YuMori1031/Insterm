# ローカルSSHライブラリ

iOS 17以降向けの公式libssh2とOpenSSLを、別々のローカルSwiftパッケージとしてXcodeに渡します。Swift側の接続処理はアプリのModelsにあります。

## 上流ソース

- libssh2は公式リポジトリの `373022ad26bb8f6e446fcfe9dbcfee405f25d0bb` を `git archive --format=tar.gz --prefix=libssh2/ <commit>` で保存しています。移行前と同じコミットで、AES-GCMの修正を含みます。1.11.1の公開後に取り込まれた修正を維持するため、公式の開発コミットを固定しています。
- OpenSSLは公式の `3.5.10` LTSアーカイブを使用します。公式SHA-256と照合済みです。
- 各アーカイブのSHA-256は `Packages/SSH-SHA256SUMS` に記録しています。各ライセンスはアーカイブ内と `Packages/libssh2/LICENSE`・`Packages/OpenSSL/LICENSE` にあります。Xcodeがそれぞれの本文を配布物に同梱し、アプリのライブラリ画面で本文を表示します。

- [libssh2の固定コミット](https://github.com/libssh2/libssh2/commit/373022ad26bb8f6e446fcfe9dbcfee405f25d0bb)
- [OpenSSL 3.5.10公式配布](https://github.com/openssl/openssl/releases/tag/openssl-3.5.10)

## 成果物を再生成する

Xcode、macOS標準のPerlとmake、CMake（検証は3.31.8）を用意し、リポジトリのルートで以下を実行します。

```sh
./Scripts/build-ssh-xcframeworks.sh
```

スクリプトは同梱済みのソースだけを使い、iPhone実機（arm64）とiOSシミュレータ（arm64、x86_64）向けに、libssh2とOpenSSLの独立した静的XCFrameworkを作成します。iOSの下限は17です。通常のアプリビルドでは再生成は不要です。

セキュリティ更新時は、上流の修正を確認してアーカイブ、SHA-256、スクリプトの固定バージョン、ライセンス、生成したXCFrameworkを同じ変更で更新します。リポジトリのSSH回帰テストとiOS実機向けビルドを確認します。
