# LINE_apk

Google Play 上の **LINE for Android**（`jp.naver.line.android`）を 1 日 1 回チェックし、新しいバージョンが出ていたら APK を自動で GitHub Release に公開するリポジトリです。

取得した APK は [NPatch](https://github.com/Xposed-Modules-Repo) などでローカルにパッチを当てて使うことを想定しているため、分割 APK ではなく **単一の APK にマージした状態**で配布します。

> [!WARNING]
> LINE の APK を再配布する行為は、Google Play 利用規約および LY Corporation のソフトウェア利用条件に抵触する可能性があります。**このリポジトリは private にしておくことを強く推奨します**（private でも Release アセットのダウンロードは問題なく動作します）。

---

## 仕組み

[`.github/workflows/line-apk-release.yml`](.github/workflows/line-apk-release.yml) が毎日 **03:00 JST**（18:00 UTC）に実行され、次の流れで処理します。

1. [apkeep](https://github.com/EFForg/apkeep) で **Google Play から base APK だけ**をダウンロード（`-d google-play -o split_apk=0`）
2. `aapt2 dump badging` で `versionName` / `versionCode` を取得
3. 同じ `versionName` の Release が既にあれば**そこで終了**（新バージョンが出ていない）
4. 新しければ改めて**分割 APK 一式 + 追加ファイル**をダウンロードし、[APKEditor](https://github.com/REAndroid/APKEditor) で単一 APK にマージ
5. `zipalign` + `apksigner` で整列・署名し、`apksigner verify` とバージョン一致を検証
6. `v<versionName>` タグで Release を作成し、APK を添付

Google Play には「ダウンロードせずに最新バージョン番号だけを知る」手段が無く、旧バージョンの配布も行われていません。ただし版の判定に必要なのは base APK の manifest だけなので、**毎日落とすのは base APK 1 本だけ**にし、分割 APK 一式は新しい版だった日にのみ取得します（base APK だけを取得できなかった日は、自動でフル取得にフォールバックします）。

## Release の中身

| アセット | 内容 |
| --- | --- |
| `LINE_<version>.apk` | **メイン成果物。** 分割 APK をマージした単一 APK。NPatch などでパッチを当てて使います |
| `LINE_<version>_play-splits.zip` | Google Play の公式署名が付いたままのオリジナル分割 APK 一式（検証・保全用。分割配信だった場合のみ添付） |

`LINE_<version>.apk` は分割 APK の結合により **Google Play の公式署名が失われています**。ワークフロー側で改めて署名していますが、これは公式の署名ではありません。オリジナルの署名を確認したい場合は `_play-splits.zip` 側を参照してください。

署名鍵を Secrets に登録しておくと、**毎回あなたの鍵で署名**されます（前回の APK に上書き更新できます）。未登録の場合はビルドごとに使い捨ての鍵になるため、更新インストールできず毎回アンインストールが必要です。Release ノートには使われた鍵の種別と証明書の SHA-256 が記録されます。→ **[docs/setup-signing-key.md](docs/setup-signing-key.md)**

## セットアップ

Google Play からのダウンロードには Google アカウントの認証が必要です。**このリポジトリの Repository secrets** に以下を登録してください。

| Secret 名 | 必須 | 内容 |
| --- | --- | --- |
| `GOOGLE_EMAIL` | ✅ | 取得に使う Google アカウントのメールアドレス |
| `AAS_TOKEN` | ✅ | 上記アカウントの AAS トークン |
| `SIGNING_KEYSTORE_B64` / `SIGNING_KS_PASS` / `SIGNING_KEY_PASS` / `SIGNING_KEY_ALIAS` | 推奨 | APK を**自分の署名鍵**で署名する（4 つセットで登録。未登録なら使い捨ての鍵になります） |

Windows ならダブルクリックで済むセットアップスクリプトを用意しています。

| スクリプト | 役割 | 詳細 |
| --- | --- | --- |
| [`scripts\setup-aas-token.bat`](scripts/setup-aas-token.bat) | apkeep のダウンロード → `oauth_token` を AAS トークンに交換 → `GOOGLE_EMAIL` / `AAS_TOKEN` を登録 | [docs/setup-aas-token.md](docs/setup-aas-token.md) |
| [`scripts\setup-signing-key.bat`](scripts/setup-signing-key.bat) | 署名鍵の作成 or 既存キーストアの選択 → 検証 → base64 化 → `SIGNING_*` を 4 つ登録 | [docs/setup-signing-key.md](docs/setup-signing-key.md) |

どちらも値は `gh` の標準入力経由で渡すため、コマンドライン引数にも画面にも出しません。

トークンの値は secrets にのみ置き、ワークフロー YAML・README・スクリプトには一切書きません。ワークフローは secrets をステップの `env:` 経由で受け取り、コマンドライン引数にも載せず（`apkeep.ini` を実行時に生成して `-i` で渡し、ジョブ終了時に削除）ログにも出力しません。

## 手動実行

Actions タブ → **LINE APK Release** → **Run workflow** から手動実行できます。

- `force = false`（既定）: 新しいバージョンが無ければ何もせず終了します
- `force = true`: 同じバージョンでも既存 Release を削除して作り直します

## カスタマイズ

すべて [`.github/workflows/line-apk-release.yml`](.github/workflows/line-apk-release.yml) の先頭付近で調整できます。

| 変更したいもの | 場所 |
| --- | --- |
| 実行時刻 | `on.schedule.cron`（UTC 指定） |
| 対象アプリ | `env.PACKAGE` |
| apkeep / APKEditor のバージョン | `env.APKEEP_VERSION` / `env.APKEDITOR_VERSION` |
| Play に名乗るデバイス | `env.PLAY_DEVICE`（既定 `px_9a`） |
| `_play-splits.zip` を添付しない | `Package original Play splits` ステップと、`Create GitHub Release` の `assets+=(...)` の分岐を削除 |
| 署名鍵 | Repository secrets（`scripts\setup-signing-key.bat` で登録／差し替え） |
