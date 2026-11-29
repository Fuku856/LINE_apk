<#
.SYNOPSIS
  Google Play の oauth_token を長寿命の AAS トークンに交換し、
  このリポジトリの GitHub Secrets (GOOGLE_EMAIL / AAS_TOKEN) に登録します。

.DESCRIPTION
  1. apkeep (Windows 版) を scripts\.tools\ に自動ダウンロード
  2. メールアドレスと oauth_token を対話入力（コマンド履歴には残りません）
  3. AAS トークンに交換
  4. gh CLI があれば Secrets に自動登録（値は標準入力経由で渡し、画面にも出しません）

.EXAMPLE
  powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\setup-aas-token.ps1
#>
[CmdletBinding()]
param(
    [string]$Repo = 'Fuku856/LINE_apk',
    [string]$ApkeepVersion = '1.1.0'
)

$ErrorActionPreference = 'Stop'
try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 } catch { }

function Write-Step { param([string]$Text) Write-Host "`n== $Text" -ForegroundColor Cyan }
function Write-Ok   { param([string]$Text) Write-Host "   $Text" -ForegroundColor Green }
function Write-Note { param([string]$Text) Write-Host "   $Text" -ForegroundColor Yellow }
function Write-Bad  { param([string]$Text) Write-Host "   $Text" -ForegroundColor Red }

function Clean-Input {
    param([string]$Value)
    if ($null -eq $Value) { return '' }
    return $Value.Trim().Trim('"').Trim("'").Trim()
}

# gh へ値を渡すとき、PowerShell のパイプ (`$value | gh ...`) は使わない。
# コンソールが UTF-8 (chcp 65001) のとき、Windows PowerShell が子プロセスの標準入力を
# [Console]::InputEncoding（BOM 付き UTF-8）で開くため、値の先頭に BOM (EF BB BF) が
# 混入する。secret が壊れても CI 側で初めて発覚する（base64 が復号できない、
# パスワードが一致しない）ので、ここで確実に BOM 無しにしてから書き込む。
function Set-GhSecret {
    param([string]$GhPath, [string]$Name, [string]$Value, [string]$TargetRepo)

    $prevInputEncoding = $null
    try {
        $prevInputEncoding = [Console]::InputEncoding
        [Console]::InputEncoding = New-Object System.Text.UTF8Encoding($false)
    } catch {
        # コンソールが無い環境では変更できない。その場合は下でバイト列を直接書く。
        $prevInputEncoding = $null
    }

    try {
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = $GhPath
        # 値は引数に載せない（プロセス一覧から見えてしまうため）
        $psi.Arguments = "secret set $Name --repo $TargetRepo"
        $psi.UseShellExecute = $false
        $psi.RedirectStandardInput = $true
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        $proc = [System.Diagnostics.Process]::Start($psi)

        # 末尾に改行は付けない（gh は末尾の改行を落とすが、余計なものは渡さない）
        $bytes = (New-Object System.Text.UTF8Encoding($false)).GetBytes($Value)
        $stream = $proc.StandardInput.BaseStream
        $stream.Write($bytes, 0, $bytes.Length)
        $stream.Flush()
        $proc.StandardInput.Close()

        $stdout = $proc.StandardOutput.ReadToEnd()
        $stderr = $proc.StandardError.ReadToEnd()
        $proc.WaitForExit()
        return [pscustomobject]@{ Code = $proc.ExitCode; Text = ($stdout + $stderr) }
    } finally {
        if ($prevInputEncoding) {
            try { [Console]::InputEncoding = $prevInputEncoding } catch { }
        }
    }
}

Write-Host ''
Write-Host '==========================================================' -ForegroundColor White
Write-Host '  LINE APK Release - AAS トークン セットアップ' -ForegroundColor White
Write-Host '==========================================================' -ForegroundColor White

# ---------------------------------------------------------------------
# 1. apkeep の用意
# ---------------------------------------------------------------------
Write-Step 'apkeep を用意します'

$toolsDir = Join-Path $PSScriptRoot '.tools'
$apkeep   = Join-Path $toolsDir 'apkeep.exe'

if (-not (Test-Path $apkeep)) {
    # 以前ダウンロードしたものがあれば流用する
    $downloaded = Join-Path $env:USERPROFILE 'Downloads\apkeep.exe'
    if (Test-Path $downloaded) {
        New-Item -ItemType Directory -Force -Path $toolsDir | Out-Null
        Copy-Item $downloaded $apkeep
        Write-Ok "Downloads から流用しました"
    }
}

if (Test-Path $apkeep) {
    Write-Ok "既にあります: $apkeep"
} else {
    New-Item -ItemType Directory -Force -Path $toolsDir | Out-Null
    $url = "https://github.com/EFForg/apkeep/releases/download/$ApkeepVersion/apkeep-x86_64-pc-windows-msvc.exe"
    Write-Host "   ダウンロード中: $url"
    try {
        Invoke-WebRequest -Uri $url -OutFile $apkeep -UseBasicParsing
    } catch {
        Write-Bad "ダウンロードに失敗しました: $($_.Exception.Message)"
        Write-Note "ブラウザで上記 URL を直接開いて保存し、$apkeep に置いてから再実行してください。"
        exit 1
    }
    Write-Ok "保存しました: $apkeep"
}

# 実行できるか確認
$prevEap = $ErrorActionPreference
$ErrorActionPreference = 'Continue'
$verOut = & $apkeep --version
$verCode = $LASTEXITCODE
$ErrorActionPreference = $prevEap

if ($verCode -ne 0) {
    Write-Bad 'apkeep を実行できませんでした。'
    Write-Note 'SmartScreen やウイルス対策ソフトにブロックされていないか確認してください。'
    Write-Note "対象ファイル: $apkeep"
    exit 1
}
Write-Ok "実行確認 OK: $(($verOut | Out-String).Trim())"

# ---------------------------------------------------------------------
# 2. oauth_token の取得手順を案内
# ---------------------------------------------------------------------
Write-Step 'oauth_token を取得してください'
Write-Host @'
   1. ブラウザのシークレットウィンドウで次のページを開く
        https://accounts.google.com/EmbeddedSetup
   2. この用途専用の Google アカウントでログインし、利用規約に同意する
      （普段使いのアカウントは非推奨。トークンは Play API へのアクセス権を持ちます）
   3. F12 → Application → Cookies → https://accounts.google.com
   4. 名前が "oauth_token" の Cookie の値をコピー（oauth2_4/ で始まる長い文字列）

   ※ この値は 1 回しか使えず、数分で失効します。コピーしたらすぐ次へ進んでください。
'@

$open = Read-Host '   ブラウザでページを開きますか? [Y/n]'
if ($open -ne 'n' -and $open -ne 'N') {
    try { Start-Process 'https://accounts.google.com/EmbeddedSetup' } catch { Write-Note '自動で開けませんでした。手動で開いてください。' }
}

# ---------------------------------------------------------------------
# 3. 入力（Read-Host なのでコマンド履歴には残りません）
# ---------------------------------------------------------------------
Write-Step '入力してください'

$email = Clean-Input (Read-Host '   Google アカウントのメールアドレス')
if ([string]::IsNullOrWhiteSpace($email)) { Write-Bad 'メールアドレスが空です。'; exit 1 }

$oauth = Clean-Input (Read-Host '   oauth_token（oauth2_4/ から始まる値をそのまま貼り付け）')
if ([string]::IsNullOrWhiteSpace($oauth)) { Write-Bad 'oauth_token が空です。'; exit 1 }
if (-not $oauth.StartsWith('oauth2_4/')) {
    Write-Note 'oauth2_4/ で始まっていません。別の Cookie を拾っている可能性があります。'
    $go = Read-Host '   それでも続けますか? [y/N]'
    if ($go -ne 'y' -and $go -ne 'Y') { exit 1 }
}

# ---------------------------------------------------------------------
# 4. AAS トークンに交換
# ---------------------------------------------------------------------
Write-Step 'AAS トークンに交換します'

$prevEap = $ErrorActionPreference
$ErrorActionPreference = 'Continue'
# apkeep 1.1.0 以降は 'AAS Token:' が stderr、トークン本体が stdout に出るため 2>&1 で統合する。
# PowerShell 5.1 で ErrorRecord が整形出力に化けないよう、各行を文字列化してから結合する。
$exchangeOut = & $apkeep -e $email --oauth-token $oauth 2>&1
$ErrorActionPreference = $prevEap
$oauth = $null

$outText = (($exchangeOut | ForEach-Object { "$_" }) -join "`n")
$match = [regex]::Match($outText, 'AAS Token:\s*(\S+)')
if (-not $match.Success) {
    $match = [regex]::Match($outText, '(?m)^(aas_\S+)\s*$')
}

if (-not $match.Success) {
    Write-Bad '交換に失敗しました。apkeep の出力:'
    Write-Host $outText
    Write-Host @'
   よくある原因:
     - oauth_token が既に使用済み / 失効している
         → https://accounts.google.com/EmbeddedSetup を開き直して取得し、すぐ再実行
     - コピー時に前後の余分な文字が混ざっている
     - アカウントが Play の利用規約に未同意
'@
    exit 1
}

$aas = $match.Groups[1].Value
$outText = $null
$exchangeOut = $null
Write-Ok "AAS トークンを取得しました（長さ $($aas.Length) 文字。安全のため画面には表示しません）"

# ---------------------------------------------------------------------
# 5. GitHub Secrets に登録
# ---------------------------------------------------------------------
Write-Step "GitHub Secrets に登録します（$Repo）"

$registered = $false
$gh = Get-Command gh -ErrorAction SilentlyContinue

if ($null -eq $gh) {
    Write-Note 'gh CLI が見つかりませんでした。手動登録に切り替えます。'
} else {
    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'

    & gh auth status | Out-Null
    $authCode = $LASTEXITCODE

    if ($authCode -ne 0) {
        $ErrorActionPreference = $prevEap
        Write-Note 'gh が未認証です。先に `gh auth login` を実行してください。手動登録に切り替えます。'
    } else {
        # 値は標準入力で渡す（コマンドライン引数に載せない / BOM も付けない）
        $r1 = Set-GhSecret -GhPath $gh.Source -Name 'GOOGLE_EMAIL' -Value $email -TargetRepo $Repo
        $c1 = $r1.Code
        if ($c1 -ne 0) { Write-Note "GOOGLE_EMAIL: $(($r1.Text).Trim())" }
        $r2 = Set-GhSecret -GhPath $gh.Source -Name 'AAS_TOKEN' -Value $aas -TargetRepo $Repo
        $c2 = $r2.Code
        if ($c2 -ne 0) { Write-Note "AAS_TOKEN: $(($r2.Text).Trim())" }
        $ErrorActionPreference = $prevEap

        if ($c1 -eq 0 -and $c2 -eq 0) {
            $registered = $true
            Write-Ok 'GOOGLE_EMAIL と AAS_TOKEN を登録しました。'
        } else {
            Write-Note "登録に失敗しました（GOOGLE_EMAIL=$c1 / AAS_TOKEN=$c2）。手動登録に切り替えます。"
        }
    }
}

if (-not $registered) {
    Write-Host ''
    Write-Note "次のページを開き、下の 2 つを Repository secrets として登録してください:"
    Write-Host "     https://github.com/$Repo/settings/secrets/actions" -ForegroundColor White
    Write-Host ''
    Write-Host "   GOOGLE_EMAIL :" -ForegroundColor White
    Write-Host "     $email"
    Write-Host "   AAS_TOKEN :" -ForegroundColor White
    Write-Host "     $aas"
    Write-Host ''
    Write-Note '登録が終わったら、この画面の内容は残さないようにしてください（AAS トークンは長期間有効です）。'
}

# ---------------------------------------------------------------------
# 6. ワークフローの実行
# ---------------------------------------------------------------------
if ($registered) {
    Write-Step 'ワークフローを実行しますか?'
    $run = Read-Host '   今すぐ LINE APK Release を実行する? [y/N]'
    if ($run -eq 'y' -or $run -eq 'Y') {
        $prevEap = $ErrorActionPreference
        $ErrorActionPreference = 'Continue'
        & gh workflow run 'line-apk-release.yml' --repo $Repo
        $runCode = $LASTEXITCODE
        $ErrorActionPreference = $prevEap
        if ($runCode -eq 0) {
            Write-Ok '起動しました。進行状況:'
            Write-Host "     https://github.com/$Repo/actions/workflows/line-apk-release.yml" -ForegroundColor White
        } else {
            Write-Note 'ワークフローの起動に失敗しました。まず変更を push してあるか確認してください。'
        }
    }
}

# 後片付け
$aas = $null
$email = $null
[GC]::Collect()

Write-Host ''
Write-Ok '完了しました。'
Write-Host ''
