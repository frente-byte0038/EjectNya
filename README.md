# EjectNya

外部ドライブを安全に取り出すための macOS アプリです。取り外しを妨げるプロセスを確認し、プロセスごとに通常終了を要求してから利用者がいないことを再検査します。

## 主な機能

- USB SSD/HDD、USB メモリ、SD カードなどの外部ローカルボリュームを表示
- 内蔵ディスク、システムボリューム、ネットワークドライブは対象外
- PID、プロセス名、実行コマンド、保持理由を表示
- 通常終了後に再検査し、同じプロセスが残った場合だけ強制終了を許可
- 利用プロセスがゼロのときだけ安全なアンマウントを実行

## 注意

- 一括で全プロセスを終了する機能はありません。
- 終了前に、対象プロセスと未保存データ・開発中処理への影響を確認してください。
- `sudo` や管理者権限への昇格は行いません。別ユーザーまたは macOS に保護されたプロセスは終了できない場合があります。
- 情報が不足する場合は、必要に応じて EjectNya にフルディスクアクセスを許可してください。
- 強制終了やアンマウントは利用者の判断と責任で実行してください。

## 利用条件

日本語バイナリの無料配布です。公式配布ページからの入手に限定し、改変・再配布・販売・転載を禁止します。詳細は [`利用条件.txt`](利用条件.txt) を参照してください。

## ビルド

macOS 13 以降と Xcode Command Line Tools または Xcode が必要です。

```zsh
scripts/build-app.sh
```

生成先は `Dist/EjectNya.app` です。通常のビルドは ad hoc 署名を行います。

## 公証済みリリース

Developer ID 証明書と公証用認証情報を準備済みの場合は、次を実行します。

```zsh
scripts/notarize-release.sh
```

`Dist/EjectNya.app` を Developer ID で署名して公証し、チケットを添付します。配布用 ZIP は `Dist/EjectNya-<version>.zip`、利用条件は `Dist/利用条件.txt` に生成されます。

認証情報は次のいずれかです。

1. Keychain プロファイル `NOTARY_PROFILE`（省略時 `HideakiMacNotary`）
2. `APPLE_ID` / `APPLE_APP_SPECIFIC_PASSWORD` / `APPLE_TEAM_ID`
3. `APPLE_API_KEY_PATH` / `APPLE_API_KEY_ID` / `APPLE_API_ISSUER`
