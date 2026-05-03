# GitHub Releases 配布手順

## 配布物

- `PcSpecViewer.exe`
  - インストール不要で実行できます。
  - .NET Framework 4.x を使う通常のWindows 10 / 11向けEXEです。
- `PcSpecViewer-<version>.msix`
  - MSIX署名証明書をGitHub Secretsに設定した場合のみ生成されます。
  - MSIXは署名なしでは通常インストールできません。
- `*.sha256`
  - ダウンロードしたファイルの改ざん確認用です。

## リリース作成

1. GitHubへこのリポジトリをpushします。
2. タグを作成してpushします。

```powershell
git tag v1.0.0
git push origin v1.0.0
```

3. `.github/workflows/release.yml` が実行され、GitHub Releasesに成果物が添付されます。

手動実行する場合は、GitHub Actionsの `Release` workflow を `workflow_dispatch` で実行し、`version` に `1.0.0` のような値を指定します。

## MSIX署名

MSIXを不特定多数向けに配布するには、利用者のWindowsが信頼できるコード署名証明書が必要です。

GitHub ActionsでMSIXも生成する場合は、リポジトリの `Settings > Secrets and variables > Actions` に以下を設定します。

- `MSIX_CERT_BASE64`
  - `.pfx` 証明書をBase64化した文字列です。
- `MSIX_CERT_PASSWORD`
  - `.pfx` のパスワードです。

Base64化例:

```powershell
[Convert]::ToBase64String([IO.File]::ReadAllBytes(".\signing.pfx")) | Set-Clipboard
```

証明書が未設定の場合、workflowはEXEだけをリリースします。

## 公開時の注意

- 署名なしEXEはSmartScreenやウイルス対策で警告される可能性があります。
- 広く配布する場合は、コード署名証明書またはAzure Trusted Signingの利用を検討してください。
- 配布ページには「外部送信しない」「収集項目」「マスク対象」「SHA256」を明記してください。
- 利用者には、ダウンロード元が公式GitHub Releasesであることを確認してもらってください。
