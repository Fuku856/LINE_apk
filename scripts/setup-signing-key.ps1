<#
.SYNOPSIS
  APK の再署名に使う「自分の署名鍵（キーストア）」を、このリポジトリの
  GitHub Secrets (SIGNING_KEYSTORE_B64 / SIGNING_KS_PASS / SIGNING_KEY_PASS /
  SIGNING_KEY_ALIAS) に登録します。

.DESCRIPTION
  1. 既存のキーストア（.jks / .keystore / .p12）を使うか、新しく作るかを選択
  2. keytool で中身とパスワードを検証し、証明書の SHA-256 フィンガープリントを表示
  3. キーストアを base64 化し、gh CLI で Secrets に登録
     （値は標準入力経由で渡し、画面には出しません）

  登録が済むと、ワークフローが作る LINE_<version>.apk は毎回この鍵で署名されます。
  同じ鍵で署名されている限り、端末では「更新」としてインストールできます。

.EXAMPLE
  powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\setup-signing-key.ps1

.EXAMPLE
  # 新規作成モードで開始（既存の鍵を使わない場合）
  powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\setup-signing-key.ps1 -New
#>
[CmdletBinding()]
param(
    [string]$Repo = 'Fuku856/LINE_apk',
    [string]$KeystorePath,
    [string]$KeyAlias,
    [switch]$New
)

$ErrorActionPreference = 'Stop'

function Write-Step { param([string]$Text) Write-Host "`n== $Text" -ForegroundColor Cyan }
function Write-Ok   { param([string]$Text) Write-Host "   $Text" -ForegroundColor Green }
function Write-Note { param([string]$Text) Write-Host "   $Text" -ForegroundColor Yellow }
function Write-Bad  { param([string]$Text) Write-Host "   $Text" -ForegroundColor Red }

function Clean-Input {
    param([string]$Value)
    if ($null -eq $Value) { return '' }
    return $Value.Trim().Trim('"').Trim("'").Trim()
}

# パスワードは Read-Host -AsSecureString で受け取る（画面にも履歴にも残らない）。
# gh / keytool へ渡すため最終的に平文が必要なので、使い終わったら明示的に破棄する。
function Read-Secret {
    param([string]$Prompt)
    $sec = Read-Host -Prompt $Prompt -AsSecureString
    if ($null -eq $sec -or $sec.Length -eq 0) { return '' }
    $bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($sec)
    try { return [Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr) }
    finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr) }
}

function Find-Keytool {
    if ($env:JAVA_HOME) {
        $p = Join-Path $env:JAVA_HOME 'bin\keytool.exe'
        if (Test-Path $p) { return $p }
    }
    $cmd = Get-Command keytool.exe -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }

    # JDK 単体より Android Studio 同梱の JBR の方が入っている可能性が高い
    $patterns = @(
        "$env:ProgramFiles\Android\Android Studio\jbr\bin\keytool.exe",
        "$env:LOCALAPPDATA\Programs\Android Studio\jbr\bin\keytool.exe",
        "$env:ProgramFiles\Android\Android Studio\jre\bin\keytool.exe",
        "$env:ProgramFiles\Eclipse Adoptium\*\bin\keytool.exe",
        "$env:LOCALAPPDATA\Programs\Eclipse Adoptium\*\bin\keytool.exe",
        "$env:LOCALAPPDATA\Programs\*\jdk*\bin\keytool.exe",
        "$env:ProgramFiles\Java\*\bin\keytool.exe",
        "$env:ProgramFiles\Microsoft\jdk*\bin\keytool.exe",
        "$env:ProgramFiles\Amazon Corretto\*\bin\keytool.exe",
        "${env:ProgramFiles(x86)}\Java\*\bin\keytool.exe"
    )
    foreach ($pat in $patterns) {
        $hit = Get-ChildItem -Path $pat -ErrorAction SilentlyContinue |
               Sort-Object FullName -Descending | Select-Object -First 1
        if ($hit) { return $hit.FullName }
    }
    return $null
}

# keytool の出力はロケール依存なので、解析しやすい英語に固定する
function Invoke-Keytool {
    param([string]$Exe, [string[]]$KeytoolArgs)
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    $out = & $Exe '-J-Duser.language=en' @KeytoolArgs
    $code = $LASTEXITCODE
    $ErrorActionPreference = $prev
    return [pscustomobject]@{ Text = ($out | Out-String); Code = $code }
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

function Show-OpenFileDialog {
    try {
        Add-Type -AssemblyName System.Windows.Forms -ErrorAction Stop
        $dlg = New-Object System.Windows.Forms.OpenFileDialog
        $dlg.Title = 'APK 署名用のキーストアを選択'
        $dlg.Filter = 'キーストア (*.jks;*.keystore;*.p12;*.pfx)|*.jks;*.keystore;*.p12;*.pfx|すべてのファイル (*.*)|*.*'
        $dlg.InitialDirectory = $env:USERPROFILE
        if ($dlg.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) { return $dlg.FileName }
    } catch { }
    return $null
}

Write-Host ''
Write-Host '==========================================================' -ForegroundColor White
Write-Host '  LINE APK Release - 署名鍵セットアップ' -ForegroundColor White
Write-Host '==========================================================' -ForegroundColor White
Write-Host '   ここで登録した鍵で、毎回の APK が署名されます。' -ForegroundColor Gray
Write-Host '   （未登録の場合はビルドごとに使い捨ての鍵が生成されます）' -ForegroundColor Gray

$keytool = Find-Keytool
if ($keytool) {
    Write-Ok "keytool: $keytool"
} else {
    Write-Note 'keytool が見つかりませんでした（JDK / Android Studio が未インストール）。'
    Write-Note '既存のキーストアがあれば検証をスキップして登録だけ行えます。新規作成には JDK が必要です。'
}

# ---------------------------------------------------------------------
# 1. 既存の鍵を使うか、新しく作るか
# ---------------------------------------------------------------------
$mode = ''
if ($New) {
    $mode = 'new'
} elseif ($KeystorePath) {
    $mode = 'existing'
} else {
    Write-Step 'どちらにしますか?'
    Write-Host '     [1] すでに持っているキーストアを使う（.jks / .keystore / .p12）'
    Write-Host '     [2] このリポジトリ用に新しいキーストアを作る'
    $ans = Clean-Input (Read-Host '   選択 [1/2]')
    switch ($ans) {
        '1' { $mode = 'existing' }
        '2' { $mode = 'new' }
        default { Write-Bad '1 か 2 を入力してください。'; exit 1 }
    }
}

$storePass = ''
$keyPass   = ''
$ksPath    = ''

if ($mode -eq 'new') {
    # -----------------------------------------------------------------
    # 1a. 新規作成
    # -----------------------------------------------------------------
    Write-Step '新しいキーストアを作ります'
    if (-not $keytool) {
        Write-Bad 'keytool が無いため新規作成できません。'
        Write-Note 'JDK 17 (https://adoptium.net/) か Android Studio を入れてから再実行してください。'
        exit 1
    }

    $defaultDir = Join-Path $env:USERPROFILE '.line-apk'
    $ksPath = Clean-Input (Read-Host "   保存先 [既定: $defaultDir\signing.p12]")
    if ([string]::IsNullOrWhiteSpace($ksPath)) { $ksPath = Join-Path $defaultDir 'signing.p12' }
    if (Test-Path $ksPath) {
        Write-Bad "既にファイルがあります: $ksPath"
        Write-Note '上書きすると復旧できません。既存の鍵を使うなら [1] を選び直してください。'
        exit 1
    }
    $ksDir = Split-Path -Parent $ksPath
    if (-not [string]::IsNullOrWhiteSpace($ksDir)) {
        New-Item -ItemType Directory -Force -Path $ksDir | Out-Null
    }

    if ([string]::IsNullOrWhiteSpace($KeyAlias)) {
        $KeyAlias = Clean-Input (Read-Host '   エイリアス名 [既定: line-apk]')
        if ([string]::IsNullOrWhiteSpace($KeyAlias)) { $KeyAlias = 'line-apk' }
    }

    $cn = Clean-Input (Read-Host '   証明書の CN（表示名）[既定: LINE APK Release]')
    if ([string]::IsNullOrWhiteSpace($cn)) { $cn = 'LINE APK Release' }

    Write-Host '   パスワードは 6 文字以上。忘れると同じ鍵で署名できなくなります。' -ForegroundColor Gray
    $storePass = Read-Secret '   パスワード'
    if ($storePass.Length -lt 6) { Write-Bad 'パスワードが短すぎます（6 文字以上）。'; exit 1 }
    $confirm = Read-Secret '   パスワード（確認）'
    if ($storePass -ne $confirm) { Write-Bad 'パスワードが一致しません。'; exit 1 }
    $confirm = $null
    # PKCS12 はストアパスワードと鍵パスワードを同一にする必要がある
    $keyPass = $storePass

    $env:KS_PASS = $storePass
    $res = Invoke-Keytool $keytool @(
        '-genkeypair',
        '-keystore', $ksPath,
        '-storetype', 'PKCS12',
        '-alias', $KeyAlias,
        '-keyalg', 'RSA',
        '-keysize', '4096',
        '-validity', '10000',
        '-storepass:env', 'KS_PASS',
        '-keypass:env', 'KS_PASS',
        '-dname', "CN=$cn, OU=CI, O=LINE_apk, C=JP"
    )
    $env:KS_PASS = $null
    if ($res.Code -ne 0) {
        Write-Bad 'キーストアの作成に失敗しました。keytool の出力:'
        Write-Host $res.Text
        exit 1
    }
    Write-Ok "作成しました: $ksPath （エイリアス: $KeyAlias / 有効期間 約 27 年）"
    Write-Note 'このファイルとパスワードは必ずバックアップしてください（失うと同じ鍵で署名できません）。'

} else {
    # -----------------------------------------------------------------
    # 1b. 既存のキーストアを使う
    # -----------------------------------------------------------------
    Write-Step '使うキーストアを指定してください'
    if ([string]::IsNullOrWhiteSpace($KeystorePath)) {
        Write-Host '   ファイル選択ダイアログを開きます（出てこない場合はパスを直接入力）'
        $ksPath = Show-OpenFileDialog
        if ([string]::IsNullOrWhiteSpace($ksPath)) {
            $ksPath = Clean-Input (Read-Host '   キーストアのフルパス')
        }
    } else {
        $ksPath = Clean-Input $KeystorePath
    }
    if ([string]::IsNullOrWhiteSpace($ksPath) -or -not (Test-Path $ksPath)) {
        Write-Bad "ファイルが見つかりません: $ksPath"
        exit 1
    }
    $ksPath = (Resolve-Path $ksPath).Path
    Write-Ok "対象: $ksPath"

    $storePass = Read-Secret '   ストアパスワード（-storepass）'
    if ([string]::IsNullOrWhiteSpace($storePass)) { Write-Bad 'パスワードが空です。'; exit 1 }
    $keyPass = Read-Secret '   鍵パスワード（-keypass。ストアと同じなら空 Enter）'
    if ([string]::IsNullOrWhiteSpace($keyPass)) { $keyPass = $storePass }
}

# ---------------------------------------------------------------------
# 2. 検証（パスワード・エイリアス・フィンガープリント）
# ---------------------------------------------------------------------
$fingerprint = ''
if ($keytool) {
    Write-Step 'キーストアを検証します'
    $env:KS_PASS = $storePass
    $res = Invoke-Keytool $keytool @('-list', '-v', '-keystore', $ksPath, '-storepass:env', 'KS_PASS')
    $env:KS_PASS = $null

    if ($res.Code -ne 0) {
        Write-Bad 'キーストアを開けませんでした（パスワード違い、または形式が不正）。'
        Write-Host $res.Text
        exit 1
    }

    $aliases = @([regex]::Matches($res.Text, '(?m)^Alias name:\s*(.+?)\s*$') | ForEach-Object { $_.Groups[1].Value })
    if ($aliases.Count -eq 0) {
        Write-Note 'エイリアスを読み取れませんでした。手入力に切り替えます。'
    } else {
        Write-Ok "エイリアス: $($aliases -join ', ')"
    }

    if ([string]::IsNullOrWhiteSpace($KeyAlias)) {
        if ($aliases.Count -eq 1) {
            $KeyAlias = $aliases[0]
        } elseif ($aliases.Count -gt 1) {
            Write-Note '複数のエイリアスがあります。署名に使うものを選んでください。'
            for ($i = 0; $i -lt $aliases.Count; $i++) { Write-Host "     [$($i + 1)] $($aliases[$i])" }
            $sel = Clean-Input (Read-Host "   選択 [1-$($aliases.Count)]")
            $idx = 0
            if (-not [int]::TryParse($sel, [ref]$idx) -or $idx -lt 1 -or $idx -gt $aliases.Count) {
                Write-Bad '選択が不正です。'; exit 1
            }
            $KeyAlias = $aliases[$idx - 1]
        } else {
            $KeyAlias = Clean-Input (Read-Host '   署名に使うエイリアス名')
            if ([string]::IsNullOrWhiteSpace($KeyAlias)) { Write-Bad 'エイリアスが空です。'; exit 1 }
        }
    } elseif ($aliases.Count -gt 0 -and ($aliases -notcontains $KeyAlias)) {
        Write-Bad "エイリアス '$KeyAlias' はこのキーストアにありません。"
        exit 1
    }

    # 選んだエイリアスの証明書情報を取り、フィンガープリントを控えておく
    $env:KS_PASS = $storePass
    $res2 = Invoke-Keytool $keytool @('-list', '-v', '-keystore', $ksPath, '-alias', $KeyAlias, '-storepass:env', 'KS_PASS')
    $env:KS_PASS = $null
    if ($res2.Code -eq 0) { $target = $res2.Text } else { $target = $res.Text }

    $m = [regex]::Match($target, 'SHA256:\s*([0-9A-Fa-f:]{40,})')
    if ($m.Success) {
        $fingerprint = $m.Groups[1].Value
        Write-Ok "証明書 SHA-256: $fingerprint"
        Write-Note 'この値は Release ノートにも記録されます（自分の鍵で署名されたか確認できます）。'
    }
    $vm = [regex]::Match($target, '(?m)^\s*Valid from:\s*(.+?)\s*$')
    if ($vm.Success) { Write-Ok "有効期間: $($vm.Groups[1].Value)" }

    # 鍵パスワードの確認。-certreq は秘密鍵を実際に取り出すので、ストアパスワードだけ
    # 合っていて鍵パスワードが違うケース（ワークフロー側の署名エラーの最頻原因）を
    # 登録前に検出できる
    $env:KS_PASS = $storePass
    $env:KEY_PASS = $keyPass
    $res3 = Invoke-Keytool $keytool @('-certreq', '-keystore', $ksPath, '-alias', $KeyAlias, '-storepass:env', 'KS_PASS', '-keypass:env', 'KEY_PASS')
    $env:KS_PASS = $null
    $env:KEY_PASS = $null
    if ($res3.Code -ne 0) {
        Write-Bad '鍵パスワード（-keypass）で秘密鍵を取り出せませんでした。'
        Write-Note 'ストアパスワードと鍵パスワードが異なる場合は、鍵パスワードを入力し直してください。'
        $errLine = @($res3.Text -split "`n" | Where-Object { $_ -match 'keytool error' } | Select-Object -First 1)
        if ($errLine) { Write-Host "   $($errLine[0].Trim())" }
        exit 1
    }
    Write-Ok '鍵パスワードで秘密鍵を取り出せました（署名に使えます）。'
} else {
    Write-Note 'keytool が無いため検証をスキップします。'
    if ([string]::IsNullOrWhiteSpace($KeyAlias)) {
        $KeyAlias = Clean-Input (Read-Host '   署名に使うエイリアス名')
        if ([string]::IsNullOrWhiteSpace($KeyAlias)) { Write-Bad 'エイリアスが空です。'; exit 1 }
    }
}

# ---------------------------------------------------------------------
# 3. base64 化
# ---------------------------------------------------------------------
Write-Step 'キーストアを base64 に変換します'
$bytes = [IO.File]::ReadAllBytes($ksPath)
if ($bytes.Length -eq 0) { Write-Bad 'キーストアが空です。'; exit 1 }
$b64 = [Convert]::ToBase64String($bytes)
[Array]::Clear($bytes, 0, $bytes.Length)
Write-Ok "$([math]::Round($b64.Length / 1KB, 1)) KB のテキストになりました"
if ($b64.Length -gt 48000) {
    Write-Bad 'base64 が GitHub Secrets の上限 (48KB) を超えます。鍵 1 本だけのキーストアを使ってください。'
    exit 1
}

# ---------------------------------------------------------------------
# 4. GitHub Secrets に登録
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
        Write-Note 'gh が未認証です。先に gh auth login を実行してください。手動登録に切り替えます。'
    } else {
        # 値は標準入力で渡す（コマンドライン引数に載せない / BOM も付けない）
        $codes = [ordered]@{}
        foreach ($item in @(
            @{ Name = 'SIGNING_KEYSTORE_B64'; Value = $b64 },
            @{ Name = 'SIGNING_KS_PASS';      Value = $storePass },
            @{ Name = 'SIGNING_KEY_PASS';     Value = $keyPass },
            @{ Name = 'SIGNING_KEY_ALIAS';    Value = $KeyAlias }
        )) {
            $r = Set-GhSecret -GhPath $gh.Source -Name $item.Name -Value $item.Value -TargetRepo $Repo
            $codes[$item.Name] = $r.Code
            if ($r.Code -ne 0) { Write-Note "$($item.Name): $(($r.Text).Trim())" }
        }
        $ErrorActionPreference = $prevEap

        $failed = @($codes.GetEnumerator() | Where-Object { $_.Value -ne 0 })
        if ($failed.Count -eq 0) {
            $registered = $true
            Write-Ok 'SIGNING_KEYSTORE_B64 / SIGNING_KS_PASS / SIGNING_KEY_PASS / SIGNING_KEY_ALIAS を登録しました。'
        } else {
            Write-Note "登録に失敗した secret: $(($failed | ForEach-Object { $_.Key + '(exit ' + $_.Value + ')' }) -join ', ')"
            Write-Note '手動登録に切り替えます。'
        }
    }
}

if (-not $registered) {
    $dumpDir = Join-Path $PSScriptRoot '.tools'
    New-Item -ItemType Directory -Force -Path $dumpDir | Out-Null
    $dump = Join-Path $dumpDir 'SIGNING_KEYSTORE_B64.txt'
    # 改行なしで書き出す（貼り付け時に余分な文字が混ざらないように）
    [IO.File]::WriteAllText($dump, $b64, (New-Object Text.UTF8Encoding($false)))
    Write-Host ''
    Write-Note '次のページで Repository secrets を 4 つ登録してください:'
    Write-Host "     https://github.com/$Repo/settings/secrets/actions" -ForegroundColor White
    Write-Host ''
    Write-Host '   SIGNING_KEYSTORE_B64 :' -ForegroundColor White
    Write-Host "     $dump の中身を全選択してコピー（長いのでファイル経由）"
    Write-Host '   SIGNING_KS_PASS :' -ForegroundColor White
    Write-Host '     ストアパスワード（安全のため画面には表示しません）'
    Write-Host '   SIGNING_KEY_PASS :' -ForegroundColor White
    Write-Host '     鍵パスワード（ストアと同じ場合はストアパスワードと同じ値）'
    Write-Host '   SIGNING_KEY_ALIAS :' -ForegroundColor White
    Write-Host "     $KeyAlias"
    Write-Host ''
    Write-Note "登録が終わったら $dump は削除してください（キーストアそのものです）。"
    $open = Read-Host '   Secrets ページと base64 ファイルを開きますか? [Y/n]'
    if ($open -ne 'n' -and $open -ne 'N') {
        try { Start-Process "https://github.com/$Repo/settings/secrets/actions" } catch { }
        try { Start-Process notepad.exe $dump } catch { }
    }
}

# ---------------------------------------------------------------------
# 5. ワークフローの実行
# ---------------------------------------------------------------------
if ($registered) {
    Write-Step '確認'
    Write-Host '   次のリリースからこの鍵で署名されます。'
    Write-Host '   すでに公開済みの Release をこの署名で作り直すには force=true で実行します。' -ForegroundColor Gray
    $run = Read-Host '   今すぐ force=true で LINE APK Release を実行する? [y/N]'
    if ($run -eq 'y' -or $run -eq 'Y') {
        $prevEap = $ErrorActionPreference
        $ErrorActionPreference = 'Continue'
        & gh workflow run 'line-apk-release.yml' --repo $Repo -f force=true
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
$b64 = $null
$storePass = $null
$keyPass = $null
$env:KS_PASS = $null
$env:KEY_PASS = $null
[GC]::Collect()

Write-Host ''
Write-Ok '完了しました。'
if ($fingerprint) {
    Write-Host "   署名証明書 SHA-256: $fingerprint" -ForegroundColor Gray
    Write-Host '   Release ノートの値がこれと一致すれば、あなたの鍵で署名されています。' -ForegroundColor Gray
}
Write-Host ''
