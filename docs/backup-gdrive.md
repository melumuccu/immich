# Google Drive へのバックアップ

Immich のバックアップを Google Drive（Google Workspace）に送る手順。2026-12 までは Backblaze B2 に送っていたが、B2 はやめて Google Drive だけにした（[PR 6](https://github.com/melumuccu/immich/pull/6)。B2 に戻すときはこの PR と [immich-backup/README.md](../immich-backup/README.md) を見る）。ファイルは rclone crypt で名前も中身も暗号化してから送る。

## 1. 全体の流れ

| 段階 | やること | 場所 |
| ---- | -------- | ---- |
| 1 | Google Cloud で OAuth クライアントを作る | ブラウザ |
| 2 | Mac の rclone で Google Drive と crypt の設定を作る | Mac のターミナル |
| 3 | `.env` に設定を書き足す | Mac のターミナル |
| 4 | essential だけを手動で送り、復元できるか確かめる | Mac のターミナル |
| 5 | 毎晩の自動実行に任せて、全量を数日かけて送る | 自動 |
| 6 | 送り終わったら、消えたファイルが残るかを確かめる | Mac のターミナル |
| 7 | B2 と並行して動かし、復元を確かめてから B2 を止める | 済み（2026-12） |

## 2. 仕組み

| 項目 | 内容 |
| ---- | ---- |
| コンテナ | `immich-backup-gdrive-essential`、`immich-backup-gdrive-koki`、`immich-backup-gdrive-mie`（`immich-backup/` のイメージ） |
| 起動の条件 | `.env` の `COMPOSE_PROFILES=gdrive` のときだけ起動する |
| 保存先 | Google Drive のマイドライブの `_BACKUP/immich-backup` フォルダ（`GDRIVE_BACKUP_ROOT` で変更可。Mac の rclone の `gcrypt` も同じ場所にする） |
| 暗号化 | rclone crypt。Drive の画面では名前も中身も読めない |
| 消えたファイル | `gcrypt:_deleted/<対象>/<実行日>` に移し、14 日より古い日付のフォルダを消す |
| 実行時刻 | essential 3:30、koki 3:45、mie 4:15 |
| 送らないもの | macOS が作る `.DS_Store` と `._*` |
| 1 日の上限 | Drive は 1 日 750GB まで。1 回で送る量を 700GB で止める |

Drive の中は次の構成になる（rclone で見たときの名前）。

```text
_BACKUP/immich-backup/    ← Drive の画面ではこのフォルダまでの名前だけ読める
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

`<パスワード>` と `<ソルト>` を 5.2 で作った値に置き換えて実行する。`--obscure` を付けると、rclone が値を必ず難読化して保存する（付けないと、元の値のまま保存されることがある）。

```fish
mise exec -- rclone config create gcrypt crypt remote gdrive:_BACKUP/immich-backup password '<パスワード>' password2 '<ソルト>' --obscure
```

### 5.4 `.env` に書く値を表示する

Google Drive の設定を表示する。`client_id`、`client_secret`、`token` の値を使う。

```fish
mise exec -- rclone config show gdrive
```

`.env` に書く暗号化のパスワードは難読化した値にする（`rclone config show` では `*** ENCRYPTED ***` と隠されて見えない）。`<パスワード>` を 5.2 で作ったパスワードに置き換えて実行し、表示された値を控える。

```fish
mise exec -- rclone obscure '<パスワード>'
```

`<ソルト>` を 5.2 で作ったソルトに置き換えて実行し、表示された値を控える。

```fish
mise exec -- rclone obscure '<ソルト>'
```

難読化した値は実行するたびに変わるが、どれも同じパスワードとして使える。

## 6. `.env` に設定を書き足す

### 6.1 項目を追加する

`.env.example` の「Immich Backup to Google Drive」の項目を `.env` の末尾に追加する。

```fish
printf '%s\n' '' '#==================================' '# Immich Backup to Google Drive (独自)' '#==================================' 'COMPOSE_PROFILES=gdrive' 'GDRIVE_CLIENT_ID=' 'GDRIVE_CLIENT_SECRET=' 'GDRIVE_TOKEN=' 'GDRIVE_BACKUP_ROOT=_BACKUP/immich-backup' 'GCRYPT_PASSWORD=' 'GCRYPT_PASSWORD2=' 'GDRIVE_BACKUP_MAX_TRANSFER=700G' 'KOKI_GDRIVE_BACKUP_CRON="45 3 * * *"' 'KOKI_GDRIVE_BACKUP_MODE=prod' 'KOKI_GDRIVE_BACKUP_TEST_DEST=gcrypt:koki/2026' 'KOKI_GDRIVE_BACKUP_PROD_DEST=gcrypt:koki' 'KOKI_GDRIVE_BACKUP_DELETED_DIR=gcrypt:_deleted/koki' 'MIE_GDRIVE_BACKUP_CRON="15 4 * * *"' 'MIE_GDRIVE_BACKUP_MODE=prod' 'MIE_GDRIVE_BACKUP_TEST_DEST=gcrypt:mie/2026' 'MIE_GDRIVE_BACKUP_PROD_DEST=gcrypt:mie' 'MIE_GDRIVE_BACKUP_DELETED_DIR=gcrypt:_deleted/mie' 'ESSENTIAL_GDRIVE_BACKUP_CRON="30 3 * * *"' >> .env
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
| `GCRYPT_PASSWORD` | `rclone obscure '<パスワード>'` の結果 | 難読化された文字列 |
| `GCRYPT_PASSWORD2` | `rclone obscure '<ソルト>'` の結果 | 難読化された文字列 |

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

## 7. essential だけで試す

写真（KOKI と MIE）は量が多いので、先に量の少ない essential（DB ダンプ、`upload`、`profile`）だけを手動で送り、送れることと復元できることを確かめる。

Google Drive 用のコンテナをビルドして起動する。

```fish
docker compose up -d --build immich-backup-gdrive-essential immich-backup-gdrive-koki immich-backup-gdrive-mie
```

essential を送る。

```fish
docker compose exec immich-backup-gdrive-essential /app/backup.sh
```

最後に `ESSENTIAL (Google Drive) backup finished successfully` と表示されれば成功。

Mac から、送った DB ダンプが元の名前で見えるかを確かめる。

```fish
mise exec -- rclone lsf gcrypt:settings/backups
```

DB ダンプを 1 つ Mac に復元する。`<ファイル名>` は上の一覧に出た名前に置き換える。

```fish
mise exec -- rclone copy 'gcrypt:settings/backups/<ファイル名>' ~/Desktop/restore-test
```

`~/Desktop/restore-test` にファイルができていれば成功。

元のファイルと中身が一致するかを確かめる。`<BACKUP_LOCATION の値>` は `.env` の `BACKUP_LOCATION` の値に置き換える。

```fish
mise exec -- rclone cryptcheck '<BACKUP_LOCATION の値>' gcrypt:settings/backups
```

`0 differences found` と出れば成功。

ブラウザで Google Drive を開き、`_BACKUP/immich-backup` フォルダの中が読めない名前になっていることも確かめる。

## 8. 毎晩の自動実行に任せて全量を送る

### 8.1 そのまま待つ

7 章で起動したコンテナは毎晩次の時刻に自動で動く。何もしなくてよい。

| 時刻 | コンテナ | 送るもの |
| ---- | -------- | -------- |
| 3:30 | `immich-backup-gdrive-essential` | DB ダンプ、`upload`、`profile` |
| 3:45 | `immich-backup-gdrive-koki` | KOKI の写真 |
| 4:15 | `immich-backup-gdrive-mie` | MIE の写真 |

初回は量が多いので、数日かかる。途中で次のことが起きるが、どれも想定どおりの動きで、次の晩に続きから送る。

| ログの表示 | 意味 |
| ---------- | ---- |
| `max transfer limit reached` のあと `backup failed` | 1 回で送る量の上限（700GB）に達した |
| `upload limit` を含むエラーのあと `backup failed` | Google Drive の 1 日 750GB の上限に達した |
| `backup skipped: previous run ... is still in progress` | 前の晩の送信がまだ続いているので、この晩は動かさなかった |

### 8.2 Mac をスリープさせない

夜間に Mac がスリープすると止まる。

1. 画面左上のアップルメニューから「システム設定」を開く
1. 左のメニューで「エネルギー」を開く
1. 「ディスプレイがオフのときに自動でスリープさせない」をオンにする

### 8.3 進み具合を確かめる

ログを見る（`Ctrl+C` で抜ける）。

```fish
docker compose logs --since 24h immich-backup-gdrive-essential immich-backup-gdrive-koki immich-backup-gdrive-mie
```

KOKI の写真を Drive にどれだけ送れたかを見る。

```fish
mise exec -- rclone size gcrypt:koki
```

MIE の写真を Drive にどれだけ送れたかを見る。

```fish
mise exec -- rclone size gcrypt:mie
```

3 つのコンテナのログがどれも `backup finished successfully` で終わった晩があれば、初回の送信は終わり。

### 8.4 消えたファイルが残るかを確かめる

初回の送信が終わってから行う。

1. Immich にテスト用の画像を 1 枚アップロードする
1. 次の晩の自動実行を待つ（翌朝、ログで KOKI が `backup finished successfully` になっていることを確かめる）
1. Immich でその画像を削除し、ゴミ箱から「完全に削除」する
1. 次の晩の自動実行を待つ

消えたファイルのフォルダを一覧する。

```fish
mise exec -- rclone lsf -R gcrypt:_deleted/koki
```

削除した日の翌日の日付のフォルダに、その画像が入っていれば成功。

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
