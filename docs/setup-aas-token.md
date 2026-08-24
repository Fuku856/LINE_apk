# AAS トークンの取得と Secrets の登録

`apkeep` で Google Play から APK を取得するには、Google アカウントのメールアドレスと **AAS トークン**（長寿命の認証トークン）が必要です。この 2 つをこのリポジトリの **Repository secrets** に登録すると、ワークフローが動くようになります。

> **重要**: このトークンは Google Play API へのアクセス権を持ちます。**普段使いのアカウントではなく、この用途専用の使い捨て Google アカウント**を用意することを強く推奨します。

---

## かんたん手順（Windows / 推奨）

[`scripts\setup-aas-token.bat`](../scripts/setup-aas-token.bat) をダブルクリックするだけで、apkeep のダウンロード → AAS トークンへの交換 → Secrets 登録までまとめて実行できます。`oauth_token` とメールアドレスを貼り付けるだけです。

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\setup-aas-token.ps1
```

スクリプトがやること:

1. `scripts\.tools\apkeep.exe`（Windows 版 apkeep）を無ければ自動ダウンロードし、実行できるか確認
2. `oauth_token` の取得手順を表示し、必要なら該当ページをブラウザで開く
3. メールアドレスと `oauth_token` を対話入力で受け取る（`Read-Host` なのでコマンド履歴に残りません）
4. AAS トークンに交換する
5. `gh` CLI があれば `GOOGLE_EMAIL` / `AAS_TOKEN` を Repository secrets に登録する
   - 値は標準入力経由で `gh` に渡すため、コマンドライン引数にも画面にも出しません
   - `gh` が無い / 未認証の場合のみ、手動登録用に値を画面表示します
6. そのままワークフローを起動するかを尋ねる

失敗した場合はエラーの原因と対処が表示されます。以下は手動で行う場合の手順です。

---

## 手動手順

### 1. oauth_token を取得する

AAS トークンは、Google の埋め込みログインページで発行される一時的な `oauth_token` と引き換えに取得します。

1. ブラウザで **シークレットウィンドウ**を開き、DevTools（F12）を開いておく
2. <https://accounts.google.com/EmbeddedSetup> にアクセスする
3. 用意した Google アカウントでログインし、利用規約に同意する
4. DevTools の **Application → Cookies → `https://accounts.google.com`** を開き、`oauth_token` という名前の Cookie の値をコピーする
   - 値は `oauth2_4/` で始まります
   - Network タブのレスポンスヘッダー（`Set-Cookie`）からでも確認できます

> `oauth_token` は **1 回しか使えません**。次のステップで失敗したら、手順 1 からやり直してください。

### 2. AAS トークンに交換する

ローカルに [apkeep](https://github.com/EFForg/apkeep) を用意します（[Releases](https://github.com/EFForg/apkeep/releases) からバイナリを落とすか `cargo install apkeep`）。

```bash
apkeep -e 'youraccount@gmail.com' --oauth-token 'oauth2_4/...'
```

成功すると次のように出力されます。この `aas_...` の部分が AAS トークンです。

```
AAS Token: aas_et/...
```

失敗した場合（`was not able to retrieve AAS token with the provided OAuth token`）は、`oauth_token` が既に使用済み・期限切れです。手順 1 をやり直してください。

### 3. Repository secrets に登録する

**このリポジトリの Settings → Secrets and variables → Actions → Repository secrets** に登録します（Organization secrets でも Environment secrets でもありません）。

| Secret 名 | 必須 | 内容 |
| --- | --- | --- |
| `GOOGLE_EMAIL` | ✅ | 手順 1 で使った Google アカウントのメールアドレス |
| `AAS_TOKEN` | ✅ | 手順 2 で出力された `aas_...` の値 |
| `SIGNING_KEYSTORE_B64` | 任意 | 署名鍵を固定したい場合の keystore を base64 化したもの |
| `SIGNING_KS_PASS` | 任意 | keystore のパスワード |
| `SIGNING_KEY_PASS` | 任意 | 鍵のパスワード（省略時は `SIGNING_KS_PASS` を使用） |
| `SIGNING_KEY_ALIAS` | 任意 | 鍵のエイリアス |

ローカルの認証済み `gh` からも登録できます。値はプロンプトで対話入力されるので、シェル履歴に残りません（`--body` は使わないでください）。

```bash
gh secret set GOOGLE_EMAIL --repo Fuku856/LINE_apk
```

```bash
gh secret set AAS_TOKEN --repo Fuku856/LINE_apk
```

トークンの値をリポジトリのファイル（ワークフロー YAML、README、スクリプト）に直接書いてはいけません。ワークフローは secrets をステップの `env:` 経由でのみ受け取り、コマンドライン引数にも載せないように書かれています。

---

## 署名鍵について（任意）

`SIGNING_*` の secrets を設定しない場合、ワークフローは実行ごとに使い捨てのキーストアを生成して APK に署名します。NPatch は独自の鍵で再署名するため、この用途では問題ありません。

ただし **パッチを当てずに APK を直接インストールして、バージョンを跨いで上書き更新したい**場合は、署名鍵がリリースごとに変わると更新に失敗します（`INSTALL_FAILED_UPDATE_INCOMPATIBLE`）。その場合は鍵を固定してください。

```bash
keytool -genkeypair -keystore release.jks -alias line -keyalg RSA -keysize 2048 -validity 10000
```

```bash
base64 -w0 release.jks > release.jks.b64
```

`release.jks.b64` の中身を `SIGNING_KEYSTORE_B64` に、パスワードとエイリアスを残りの secrets に登録します。**キーストアそのものはリポジトリにコミットしないでください**（`.gitignore` で `*.jks` を除外済みです）。

---

## 運用上の注意

- **AAS トークンが失効するとワークフローが失敗します。** スケジュール実行が失敗すると GitHub からリポジトリオーナーへ通知メールが届くので、手順 1〜3 をやり直してください。
- **公開リポジトリでは 60 日間コミットが無いと GitHub がスケジュール実行を自動停止します。** private リポジトリではこの制限はありません。停止された場合は Actions タブから再有効化するか、`workflow_dispatch` で手動実行してください。
- スケジュール実行の時刻は GitHub 側の混雑状況により数分〜数十分遅延することがあります。
- Google Play は旧バージョンを配布しないため、取得できるのは常にその時点の最新版のみです。ワークフローは毎日ダウンロードしてから既存の Release と突き合わせ、同じバージョンなら Release を作らずに終了します。
