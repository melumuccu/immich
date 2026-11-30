# Google Drive へのバックアップ

Immich のバックアップを、B2 に加えて Google Drive（Google Workspace）にも送る手順。ファイルは rclone crypt で名前も中身も暗号化してから送る。

## 1. 全体の流れ

| 段階 | やること | 場所 |
| ---- | -------- | ---- |
| 1 | Google Cloud で OAuth クライアントを作る | ブラウザ |
| 2 | Mac の rclone で Google Drive と crypt の設定を作る | Mac のターミナル |
| 3 | `.env` に設定を書き足す | Mac のターミナル |
| 4 | `test` モードで 2026 年分だけ送り、復元できるか確かめる | Mac のターミナル |
| 5 | `prod` モードに切り替え、全量を数日に分けて送る | Mac のターミナル |
| 6 | B2 と並行して動かし、復元を確かめてから B2 を止める | 別の作業 |

## 2. 仕組み

| 項目 | 内容 |
| ---- | ---- |
| コンテナ | `immich-backup-gdrive-essential`、`immich-backup-gdrive-koki`、`immich-backup-gdrive-mie`（B2 用と同じイメージ） |
| 起動の条件 | `.env` の `COMPOSE_PROFILES=gdrive` のときだけ起動する |
| 保存先 | Google Drive のマイドライブ直下の `immich-backup` フォルダ（`GDRIVE_BACKUP_ROOT` で変更可） |
| 暗号化 | rclone crypt。Drive の画面では名前も中身も読めない |
| 消えたファイル | `gcrypt:_deleted/<対象>/<実行日>` に移し、14 日より古い日付のフォルダを消す |
| 実行時刻 | essential 3:30、koki 3:45、mie 4:15（B2 用のあと） |
| 1 日の上限 | Drive は 1 日 750GB まで。1 回で送る量を 700GB で止める |

Drive の中は次の構成になる（rclone で見たときの名前）。

```text
immich-backup/            ← Drive の画面ではこのフォルダだけ読める
├── koki/                 ← library/admin
├── mie/                  ← library/mie
├── settings/
│   ├── backups/          ← DB ダンプ
│   ├── upload/
│   └── profile/
└── _deleted/
    ├── koki/2026-11-30/  ← その日に消えた・上書きされたファイル
    ├── mie/...
    └── settings/...
```

## 3. 前提

- Google Workspace の管理者アカウントでログインできる
- Mac にこのリポジトリがあり、`mise` が使える
- Mac のターミナルは fish
- 以降のコマンドはリポジトリのフォルダで実行する

リポジトリのフォルダに移動する。

```fish
cd ~/projects/immich
```

rclone を mise で入れる。

```fish
mise install
```

入ったことを確かめる。

```fish
mise exec -- rclone version
```

## 4. Google Cloud で OAuth クライアントを作る

rclone に組み込みのクライアント ID は世界中の利用者で共有されていて、回数制限にかかりやすい。自分用のクライアント ID を作る。

1. ブラウザで <https://console.cloud.google.com/> を開き、Workspace のアカウントでログインする
1. 画面上部のプロジェクト選択から「新しいプロジェクト」を選び、名前を `immich-backup` にして作成する
1. 作ったプロジェクトが選ばれていることを確かめる
1. 左のメニューの「API とサービス」→「ライブラリ」で `Google Drive API` を検索し、「有効にする」を押す
1. 左のメニューの「Google Auth Platform」（または「OAuth 同意画面」）を開き、「開始」を押す
1. アプリ名に `immich-backup`、サポートメールに自分のアドレスを入れる
1. 対象（ユーザーの種類）は「内部」を選ぶ
    - 「内部」にすると、テスト用の同意画面で起きる「7 日でトークンが切れる」問題が起きない
1. 連絡先のメールアドレスを入れ、規約に同意して作成する
1. 左のメニューの「クライアント」で「クライアントを作成」を押す
1. アプリケーションの種類は「デスクトップ アプリ」、名前は `rclone` にして作成する
1. 表示された「クライアント ID」と「クライアント シークレット」を控える

## 5. Mac の rclone で設定を作る

ここで作る Mac 側の設定はあとで復元するときにも使う。

### 5.1 Google Drive の設定

次のコマンドの `<クライアントID>` と `<クライアントシークレット>` を 4 章で控えた値に置き換えて実行する。ブラウザが開くので、Workspace のアカウントでログインして許可する。

```fish
mise exec -- rclone config create gdrive drive client_id '<クライアントID>' client_secret '<クライアントシークレット>' scope drive.file
```

- `scope drive.file` にすると、rclone は自分で作ったファイルしか見られない。Drive のほかのファイルには触れない

Drive にアクセスできることを確かめる（何も表示されなければ成功）。

```fish
mise exec -- rclone lsd gdrive:
```

### 5.2 暗号化のパスワードを決める

暗号化には「パスワード」と「ソルト」の 2 つを使う。どちらかをなくすと、二度と復元できない。

パスワードを作る。

```fish
openssl rand -base64 32
```

表示された文字列を、パスワード管理アプリに「immich-backup crypt パスワード」として保存する。

ソルトを作る。

```fish
openssl rand -base64 32
```

表示された文字列を、パスワード管理アプリに「immich-backup crypt ソルト」として保存する。

### 5.3 crypt の設定

`<パスワード>` と `<ソルト>` を 5.2 で作った値に置き換えて実行する。rclone が値を難読化して保存する。

```fish
mise exec -- rclone config create gcrypt crypt remote gdrive:immich-backup password '<パスワード>' password2 '<ソルト>'
```

### 5.4 `.env` に書く値を表示する

Google Drive の設定を表示する。`client_id`、`client_secret`、`token` の値を使う。

```fish
mise exec -- rclone config show gdrive
```

crypt の設定を表示する。`password` と `password2` の値（難読化された値）を使う。

```fish
mise exec -- rclone config show gcrypt
```

## 6. `.env` に設定を書き足す

### 6.1 項目を追加する

`.env.example` の「Immich Backup to Google Drive」の項目を `.env` の末尾に追加する。

```fish
printf '%s\n' '' '#==================================' '# Immich Backup to Google Drive (独自)' '#==================================' 'COMPOSE_PROFILES=gdrive' 'GDRIVE_CLIENT_ID=' 'GDRIVE_CLIENT_SECRET=' 'GDRIVE_TOKEN=' 'GDRIVE_BACKUP_ROOT=immich-backup' 'GCRYPT_PASSWORD=' 'GCRYPT_PASSWORD2=' 'GDRIVE_BACKUP_MAX_TRANSFER=700G' 'KOKI_GDRIVE_BACKUP_CRON="45 3 * * *"' 'KOKI_GDRIVE_BACKUP_MODE=test' 'KOKI_GDRIVE_BACKUP_TEST_DEST=gcrypt:koki/2026' 'KOKI_GDRIVE_BACKUP_PROD_DEST=gcrypt:koki' 'KOKI_GDRIVE_BACKUP_DELETED_DIR=gcrypt:_deleted/koki' 'MIE_GDRIVE_BACKUP_CRON="15 4 * * *"' 'MIE_GDRIVE_BACKUP_MODE=test' 'MIE_GDRIVE_BACKUP_TEST_DEST=gcrypt:mie/2026' 'MIE_GDRIVE_BACKUP_PROD_DEST=gcrypt:mie' 'MIE_GDRIVE_BACKUP_DELETED_DIR=gcrypt:_deleted/mie' 'ESSENTIAL_GDRIVE_BACKUP_CRON="30 3 * * *"' >> .env
```

### 6.2 値を入れる

`.env` を vim で開く。

```fish
vim .env
```

vim で次のように入力する。

1. `/GDRIVE_CLIENT_ID=` と入力して Enter を押し、その行に移る
1. `A` を押して行末から入力を始め、5.4 の `client_id` の値を貼り付けて Esc を押す
1. 同じやり方で、次の表の値を入れる
1. `:wq` と入力して Enter を押し、保存して閉じる

| `.env` の項目 | 入れる値 | 例 |
| ------------- | -------- | -- |
| `GDRIVE_CLIENT_ID` | `rclone config show gdrive` の `client_id` | `1234-abcd.apps.googleusercontent.com` |
| `GDRIVE_CLIENT_SECRET` | 同じく `client_secret` | `GOCSPX-...` |
| `GDRIVE_TOKEN` | 同じく `token`。全体を `'` で囲む | `'{"access_token":"...","expiry":"..."}'` |
| `GCRYPT_PASSWORD` | `rclone config show gcrypt` の `password` | 難読化された文字列 |
| `GCRYPT_PASSWORD2` | 同じく `password2` | 難読化された文字列 |

### 6.3 設定を確かめる

Compose の設定にエラーがないかを確かめる（エラーが出なければ成功）。

```fish
docker compose config --quiet
```

Google Drive 用のコンテナが含まれていることを確かめる。

```fish
docker compose config --services
```

`immich-backup-gdrive-essential`、`immich-backup-gdrive-koki`、`immich-backup-gdrive-mie` が表示されれば成功。

## 7. `test` モードで試す

`test` モードでは、KOKI と MIE は 2026 年分だけを送る。

Google Drive 用のコンテナをビルドして起動する。

```fish
docker compose up -d --build immich-backup-gdrive-essential immich-backup-gdrive-koki immich-backup-gdrive-mie
```

KOKI の 2026 年分を送る。

```fish
docker compose exec immich-backup-gdrive-koki /app/backup.sh
```

最後に `KOKI (Google Drive) backup finished successfully` と表示されれば成功。

Mac から、送ったファイルが元の名前で見えるかを確かめる。

```fish
mise exec -- rclone lsf gcrypt:koki/2026
```

1 ファイルを復元して開けるかを確かめる。`<ファイルのパス>` は上の一覧に出たパスに置き換える。

```fish
mise exec -- rclone copy 'gcrypt:koki/2026/<ファイルのパス>' ~/Desktop/restore-test
```

`~/Desktop/restore-test` に写真が出てきて開ければ成功。

元のファイルと中身が一致するかを確かめる（`0 differences found` と出れば成功）。

```fish
mise exec -- rclone cryptcheck '<UPLOAD_LOCATION の値>/library/admin/2026' gcrypt:koki/2026
```

`<UPLOAD_LOCATION の値>` は `.env` の `UPLOAD_LOCATION` の値（外付け HDD のパス）に置き換える。

ブラウザで Google Drive を開き、`immich-backup` フォルダの中が読めない名前になっていることも確かめる。

## 8. `prod` モードに切り替えて全量を送る

### 8.1 モードを切り替える

`.env` を vim で開く。

```fish
vim .env
```

1. `/KOKI_GDRIVE_BACKUP_MODE=` で移動し、`test` を `prod` に書き換える
1. `/MIE_GDRIVE_BACKUP_MODE=` で移動し、`test` を `prod` に書き換える
1. `:wq` で保存して閉じる

設定を反映するため、コンテナを作り直す。

```fish
docker compose up -d --force-recreate immich-backup-gdrive-essential immich-backup-gdrive-koki immich-backup-gdrive-mie
```

### 8.2 初回は数日に分けて送る

Drive には 1 日 750GB のアップロード上限がある。1 回の同期は 700GB で止まり、ログに `max transfer limit reached` と出て `backup failed` で終わる。これは想定どおりの動きで、次の回に続きから送る。

| 日 | 実行するコマンド |
| -- | ---------------- |
| 1 日目 | essential を送る（下のコマンド 1）。続けて KOKI を送る（コマンド 2） |
| 2 日目以降 | 前の日に `max transfer limit reached` で止まったものを、もう一度実行する |
| すべて終わったら | MIE を送る（コマンド 3） |

コマンド 1。essential を送る。

```fish
docker compose exec immich-backup-gdrive-essential /app/backup.sh
```

コマンド 2。KOKI を送る。

```fish
docker compose exec immich-backup-gdrive-koki /app/backup.sh
```

コマンド 3。MIE を送る。

```fish
docker compose exec immich-backup-gdrive-mie /app/backup.sh
```

初回が終わるまでは、毎晩の自動実行も同じ上限を使う。手動で送った日の夜の自動実行が上限で止まっても問題ない。

### 8.3 ログを確かめる

```fish
docker compose logs -f immich-backup-gdrive-essential immich-backup-gdrive-koki immich-backup-gdrive-mie
```

## 9. 誤って消したファイルを戻す

同期で消えた・上書きされたファイルは、`gcrypt:_deleted/<対象>/<実行日>` に 14 日間残る。

消えた日のフォルダを一覧する。

```fish
mise exec -- rclone lsf gcrypt:_deleted/koki
```

その日に消えたファイルを一覧する。`2026-11-30` は上で表示された日付に置き換える。

```fish
mise exec -- rclone lsf -R gcrypt:_deleted/koki/2026-11-30
```

1 ファイルを Mac に戻す。`<ファイルのパス>` は上の一覧に出たパスに置き換える。

```fish
mise exec -- rclone copy 'gcrypt:_deleted/koki/2026-11-30/<ファイルのパス>' ~/Desktop/restore
```

## 10. 注意点

- crypt のパスワードとソルトをなくすと、Drive のバックアップは二度と復元できない
- Business Standard の 2TB は Gmail、Google フォト、Drive で共有している。容量がいっぱいになると Drive へのアップロードが止まる
- 14 日より古い `_deleted` のフォルダは `rclone purge` で消え、Drive のゴミ箱に入って 30 日後に完全に消える。その間も容量を使う
- `.env` の `GDRIVE_TOKEN` は、コンテナが更新したトークンを書き戻さない。リフレッシュトークンで動き続けるので、通常は書き換え不要。`invalid_grant` のエラーが出たら 5.1 からやり直す
