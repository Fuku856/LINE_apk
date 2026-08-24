# 署名鍵（キーストア）の登録

ワークフローが作る `LINE_<version>.apk` は、分割 APK をマージした時点で **Google Play の公式署名が無効になる**ため、必ず再署名が必要です。ここで **自分の署名鍵**を登録しておくと、毎回同じ鍵で署名されるようになります。

| 状態 | 挙動 |
| --- | --- |
| 署名鍵の secret を登録済み | **毎回あなたの鍵で署名。** 前回の APK に上書き（更新）インストールできる |
| 未登録（既定） | ビルドごとに使い捨ての鍵を生成。**署名が毎回変わるため、更新インストールできず、毎回アンインストールが必要** |

> **重要**: キーストアと そのパスワードは絶対に失くさないでください。同じ鍵が無くなると、既にインストールした APK を更新できなくなります（アンインストール → 再インストールが必要）。

---

## かんたん手順（Windows / 推奨）

[`scripts\setup-signing-key.bat`](../scripts/setup-signing-key.bat) をダブルクリックするだけです。

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\setup-signing-key.ps1
```

スクリプトがやること:

1. `keytool` を探す（`JAVA_HOME` → `PATH` → Android Studio 同梱の JBR → 各種 JDK の既定パス）
2. **既存のキーストアを使う**か、**新しく作る**かを選ぶ
   - 既存: ファイル選択ダイアログでパスを指定 → ストア／鍵パスワードを入力 → エイリアスを自動検出（複数あれば選択）
   - 新規: `%USERPROFILE%\.line-apk\signing.p12` に PKCS12 / RSA 4096 / 有効期間 10000 日で作成
3. `keytool -list` でパスワードとエイリアスを検証し、**証明書の SHA-256 フィンガープリント**を表示
4. キーストアを base64 化し、`gh` CLI で Repository secrets に 4 つ登録
   - `SIGNING_KEYSTORE_B64` / `SIGNING_KS_PASS` / `SIGNING_KEY_PASS` / `SIGNING_KEY_ALIAS`
   - 値は標準入力経由で `gh` に渡すため、コマンドライン引数にも画面にも出しません
   - `gh` が無い / 未認証のときは、base64 を `scripts\.tools\SIGNING_KEYSTORE_B64.txt`（git 管理外）に書き出して手動登録に案内します
5. そのまま `force=true` でワークフローを起動するかを尋ねる（既存の Release を自分の署名で作り直せます）

パスワードは `Read-Host -AsSecureString` で受け取るので、画面にもコマンド履歴にも残りません。

---

## 登録される secret

| Secret 名 | 内容 |
| --- | --- |
| `SIGNING_KEYSTORE_B64` | キーストアファイル（`.jks` / `.p12`）を base64 で 1 行にしたもの |
| `SIGNING_KS_PASS` | ストアパスワード（`-storepass`） |
| `SIGNING_KEY_PASS` | 鍵パスワード（`-keypass`）。ストアと同じ場合も同じ値を入れておく |
| `SIGNING_KEY_ALIAS` | 署名に使うエイリアス名 |

4 つはセットです。`SIGNING_KEYSTORE_B64` だけ、あるいはパスワードだけ登録した状態でワークフローを動かすと、ダウンロードを始める前の Preflight で失敗します。

---

## 手動手順

### 1. キーストアを用意する

既に Android アプリの署名鍵を持っているならそれを使えます。無い場合は JDK の `keytool` で作ります。

```bash
keytool -genkeypair -keystore signing.p12 -storetype PKCS12 -alias line-apk -keyalg RSA -keysize 4096 -validity 10000 -dname "CN=LINE APK Release, OU=CI, O=LINE_apk, C=JP"
```

PKCS12 ではストアパスワードと鍵パスワードを同じにする必要があります（`SIGNING_KS_PASS` と `SIGNING_KEY_PASS` に同じ値を入れてください）。

### 2. base64 化する

PowerShell:

```powershell
[Convert]::ToBase64String([IO.File]::ReadAllBytes("$env:USERPROFILE\.line-apk\signing.p12")) | Set-Content -NoNewline -Encoding ascii keystore.b64
```

Linux / macOS:

```bash
base64 -w0 signing.p12 > keystore.b64
```

改行が入っても、ワークフロー側で空白を除去してから復号するので問題ありません。

### 3. Secrets に登録する

`gh` CLI を使う場合（値がコマンド履歴に残りません）:

```bash
gh secret set SIGNING_KEYSTORE_B64 --repo Fuku856/LINE_apk < keystore.b64
```

残り 3 つも同様に `gh secret set <名前> --repo Fuku856/LINE_apk` で登録します（引数で値を渡さず、対話入力か標準入力を使ってください）。

ブラウザから登録する場合は <https://github.com/Fuku856/LINE_apk/settings/secrets/actions> の **New repository secret** から 4 つ追加します。

登録後、`keystore.b64` は削除してください（キーストアそのものです）。`.gitignore` で `*.b64` と `*.jks` / `*.p12` は除外していますが、ファイル自体を残さないのが安全です。

---

## 署名されたか確認する

Release ノートに **署名** と **署名証明書 SHA-256** の行が入ります。

| 行 | 意味 |
| --- | --- |
| `署名: あなたの署名鍵（リポジトリ secret に登録された固定鍵）` | 自分の鍵で署名された |
| `署名: このビルド限りの使い捨て鍵（毎回変わります）` | secret が未設定 |
| `署名: Google Play 公式署名（無変更）` | Play が単一 APK を配信し、かつ自前の鍵が未設定だったので手を加えていない |

`署名証明書 SHA-256` が、セットアップスクリプトが表示した値（`keytool -list -v` の `SHA256:` と同じ）と一致していれば、意図した鍵で署名されています。手元の APK からも確認できます。

```bash
apksigner verify --print-certs LINE_15.9.0.apk
```

## 既存の Release を自分の署名で作り直す

署名鍵を後から登録した場合、既に公開済みの Release は古い（使い捨ての）署名のままです。Actions タブ → **LINE APK Release** → **Run workflow** → `force` に ✅ を入れて実行すると、同じバージョンでも APK を作り直して Release を差し替えます。

```bash
gh workflow run line-apk-release.yml --repo Fuku856/LINE_apk -f force=true
```

## BOM について（`base64: invalid input` で失敗した場合）

Windows PowerShell からパイプ（`$value | gh secret set ...`）で値を渡すと、コンソールの文字コードが UTF-8（`chcp 65001`）のときに **値の先頭へ BOM (`EF BB BF`) が入ります**。子プロセスの標準入力が `[Console]::InputEncoding`（BOM 付き UTF-8）で開かれるためです。

BOM が付くと次のようになります。

- `SIGNING_KEYSTORE_B64` → BOM は空白でも base64 の文字でもないため、`base64 -d` が `invalid input` で失敗
- `SIGNING_KS_PASS` / `SIGNING_KEY_PASS` → パスワード不一致で署名に失敗
- `SIGNING_KEY_ALIAS` → エイリアスが見つからず署名に失敗

secret はログ上 `***` に伏せられるため、値を見ても気付けません。現在は両側で対策済みです。

- **ワークフロー**: 4 つの値から先頭の BOM を取り除き、base64 は `A-Za-z0-9+/=` 以外を捨ててから復号します。**すでに BOM 付きで登録済みの secret でも、ワークフローを更新するだけでそのまま動きます。**
- **スクリプト**: `gh` の標準入力へ BOM 無し UTF-8 のバイト列を直接書き込みます（パイプを使いません）。登録し直せば secret 自体もきれいになります。

`scripts\setup-aas-token.ps1`（`GOOGLE_EMAIL` / `AAS_TOKEN`）も同じ対策を入れてあります。

## 鍵を差し替えたいとき

`scripts\setup-signing-key.bat` をもう一度実行して別のキーストアを登録すれば、secret が上書きされます。ただし**署名が変わるため、既にインストールした APK には上書き更新できなくなります**（端末側でアンインストールが必要）。

## トラブルシューティング

| 症状 | 原因と対処 |
| --- | --- |
| Preflight で `'SIGNING_KEYSTORE_B64' はありますが 'SIGNING_KS_PASS' が未設定です` | 4 つ揃っていません。スクリプトを再実行して全部登録し直してください |
| `base64: invalid input` / `SIGNING_KEYSTORE_B64 を復号できませんでした` | 値の先頭に BOM が混ざっているか、base64 が途中で切れています。BOM はワークフロー側で除去するようになったので、ワークフローを最新にして再実行してください（下の「BOM について」参照）。切れている場合は `gh secret set ... < keystore.b64` かスクリプトで登録し直してください |
| `自前の鍵での署名に失敗しました` | パスワードかエイリアスの誤り。`keytool -list -v -keystore <file>` で開けるか、エイリアス名が一致しているかを確認してください |
| `SIGNING_KEY_ALIAS が未設定です` の警告 | 鍵が 1 本だけなら動きますが、複数入っている keystore では失敗します。エイリアスを登録してください |
| スクリプトが `keytool が見つかりません` と言う | 新規作成には JDK が必要です（[Adoptium](https://adoptium.net/) の JDK 17 か Android Studio）。既存のキーストアなら検証をスキップして登録だけ行えます |
