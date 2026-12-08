# Immich to Backblaze B2 自動バックアップシステム 構築覚書

> B2 へのバックアップは 2026-12 にやめ、送り先を Google Drive だけにした。B2 向けのコンテナは `docker-compose.yml` から外してある。今の手順は [docs/backup-gdrive.md](../docs/backup-gdrive.md) を見る。この文書は B2 を使っていたときの記録として残す。
>
> B2 に戻すときは、B2 をやめた [PR 6](https://github.com/melumuccu/immich/pull/6) を参考にする。この PR を `git revert` すれば、B2 向けのコンテナと `.env.example` の B2 の設定が元に戻る。バケットと鍵は消してあるので、「4. Backblaze B2 側の事前設定」から作り直す。

## 1. 概要

セルフホストしている写真管理アプリ「Immich」の復旧に必須なデータを、オブジェクトストレージ「Backblaze B2」へ毎日深夜に自動同期（`rclone sync`）するDockerコンテナ環境の構築手順。

---

## 2. システム構成・仕様

### 基本仕様

- **実行環境**: Dockerコンテナ（Alpine Linuxベース、タイムゾーンは `Asia/Tokyo`）。
- **サービス構成**: 同じ `immich-backup` ソースから、`immich-backup-koki`、`immich-backup-mie`、`immich-backup-essential` を起動。Google Drive 向けの `immich-backup-gdrive-*` も同じソースから起動する（[手順](../docs/backup-gdrive.md)）。
- **スケジュール**: `.env` の `*_BACKUP_CRON` で指定。起動時にコンテナ内の `cron` へ反映。
- **同期の性質**: `rclone sync --delete-after` による片方向同期（Immich側で削除されたファイルはB2側でも自動削除）。
- **ポータビリティ**: ホスト側の `rclone.conf` は不使用。設定はすべて `.env`（環境変数）経由でコンテナへ注入。

### セキュリティ・安全対策

- **マウント権限**: ホスト側の元データ破損を防ぐため、すべてのボリュームを読み込み専用（`Read-Only :ro`）でマウント。
- **バケット暗号化**: B2バケット側で「Default Encryption: Enable（SSE-B2）」を設定。Webブラウザからの直接ダウンロードを制限し、セキュリティを担保。
- **誤削除対策（重要）**: B2側のライフサイクルルールで「削除後14日間のバージョン保持」を設定。誤同期発生時も2週間以内なら復元可能な「ゴミ箱機能」を実装。

---

## 3. ディレクトリ構造とボリュームマウント

### パスマッピング

ホスト側の各データをコンテナ内の `/data` 配下に読み込み専用でマウント。

| 対象データ | ホスト側ソースパス（Mac環境） | コンテナ内マウントパス |
| ---------- | ----------------------------- | ---------------------- |
| KOKI/MIE オリジナルアセット | `${UPLOAD_LOCATION}/library` | `/data/library:ro` |
| アップロード中または未整理のオリジナルアセット | `${UPLOAD_LOCATION}/upload` | `/data/upload:ro` |
| プロフィール画像 | `${PROFILE_LOCATION}` | `/data/profile:ro` |
| データベースダンプ | `${BACKUP_LOCATION}` | `/data/backups:ro` |

`immich-backup-koki` と `immich-backup-mie` は `/data/library` のみをマウントする。`immich-backup-essential` は `/data/backups`、`/data/upload`、`/data/profile` のみをマウントする。

同期対象は `.env` の `KOKI_BACKUP_*` / `MIE_BACKUP_*` / `ESSENTIAL_BACKUP_*` で指定。

サムネイル画像とエンコード済み動画は再生成可能なデータ。`thumbs` と `encoded-video` はバックアップ対象外。

macOS が作る `.DS_Store` と `._*`（AppleDouble）は送らない。同期先にすでにあるものは消さない。

### バックアップモード

KOKI/MIE の写真データは `*_BACKUP_MODE` で実行対象を選ぶ。

| 値 | 使用する同期元・同期先 |
| -- | ---------------------- |
| `test` | `*_BACKUP_TEST_SOURCE` / `*_BACKUP_TEST_DEST` |
| `prod` | `*_BACKUP_PROD_SOURCE` / `*_BACKUP_PROD_DEST` |

`immich-backup-essential` は `ESSENTIAL_BACKUP_TARGETS` で `backups,upload,profile` を同期する。`*_BACKUP_MODE` は使わない。

### スケジュール

| サービス | 環境変数 | 既定値 |
| -------- | -------- | ------ |
| `immich-backup-essential` | `ESSENTIAL_BACKUP_CRON` | `15 2 * * *` |
| `immich-backup-koki` | `KOKI_BACKUP_CRON` | `30 2 * * *` |
| `immich-backup-mie` | `MIE_BACKUP_CRON` | `0 3 * * *` |

`immich-backup-essential` は Immich の DB ダンプ（既定は毎日 2:00）が終わったあとに動かす。ダンプを書き込んでいる途中のファイルを同期しないためと、Immich の推奨どおり DB を写真より先にバックアップするため。Immich 側でダンプの時刻を変えたときは、この時刻も合わせて変える。

### 消えたファイルを日付ごとのフォルダに残す（任意）

`*_DELETED_DIR` を設定すると、同期で消える・上書きされるファイルを同期先から削除せず、`<*_DELETED_DIR>/<実行日>` に移す（`rclone sync --backup-dir`）。空なら従来どおり削除する。

この機能は使わないこともできる。使わないときは `*_DELETED_DIR` を空のままにする（既定は空）。B2 向けのコンテナはこの機能を使わない想定で、消えたファイルは B2 のライフサイクルルールで残す。

| 環境変数 | 対象 |
| -------- | ---- |
| `KOKI_BACKUP_TEST_DELETED_DIR` / `KOKI_BACKUP_PROD_DELETED_DIR` | KOKI の写真 |
| `MIE_BACKUP_TEST_DELETED_DIR` / `MIE_BACKUP_PROD_DELETED_DIR` | MIE の写真 |
| `ESSENTIAL_BACKUP_BACKUPS_DELETED_DIR` / `ESSENTIAL_BACKUP_UPLOAD_DELETED_DIR` / `ESSENTIAL_BACKUP_PROFILE_DELETED_DIR` | DB ダンプ、`upload`、`profile` |
| `BACKUP_DELETED_RETENTION_DAYS` | 残す日数（既定 `14`）。これより古い日付のフォルダは同期のあとに `rclone purge` で消す |

- `*_DELETED_DIR` は同期先と同じリモートで、同期先と重ならないパスにする（例: 同期先 `gcrypt:koki`、`*_DELETED_DIR` は `gcrypt:_deleted/koki`）。
- 消す対象は `YYYY-MM-DD` の名前のフォルダだけ。ほかの名前のフォルダには触れない。
- Immich の DB ダンプは古い世代が毎日消えるので、`ESSENTIAL_BACKUP_BACKUPS_DELETED_DIR` を設定するとダンプが保持日数ぶん余分に残る。
- B2 はライフサイクルルールで旧バージョンを残しているので、B2 向けには設定しない。

---

## 4. Backblaze B2 側の事前設定

### バケットの作成

以下の設定でバケットを個別作成。

1. **`immich-koki`** （KOKIの写真用）
1. **`immich-mie`** （MIEの写真用）
1. **`immich-settings`** （`backups`、`upload`、`profile` 用）

- **共通オプション設定**:
- Files in Bucket are: `Private`
- Default Encryption: `Enable`
- Object Lock: `Disable`（※`rclone sync` による削除連動を通すため必須）

### ライフサイクルルールの設定（誤削除対策）

各バケットの「Lifecycle Settings」を以下に変更。

- **設定値**: `Keep prior versions for this number of days` ＞ **`14`**
- **挙動**: `rclone sync` で削除されたファイルに非表示マーカー（`*`）が付与され、14日間保持されたのちに自動で物理完全消去。

### 認証キー（Application Key）の取得

「Application Keys」からバックアップ専用キーを新規発行。画面に一度だけ表示される以下の値を控える。

- `keyID`（`.env`の `B2_KEY_ID` に使用）
- `applicationKey`（`.env`の `B2_APPLICATION_KEY` に使用）

---

## 6. 運用・検証コマンド

### コンテナの起動・ビルド

```bash
docker compose up -d --build

```

### コンテナの再ビルド

```bash
docker compose stop immich-backup-koki immich-backup-mie immich-backup-essential
docker compose rm -f immich-backup-koki immich-backup-mie immich-backup-essential
docker compose up -d --build immich-backup-koki immich-backup-mie immich-backup-essential

```

### 即時実行（手動強制実行）

深夜のcronを待たずに、コンテナ内のスクリプトを直接叩いてバックアップを実行。

```bash
docker compose exec immich-backup-koki /app/backup.sh
docker compose exec immich-backup-mie /app/backup.sh
docker compose exec immich-backup-essential /app/backup.sh

```

### ログの確認

同期の進捗、削除されたファイルのステータス（`Deleted`）などをリアルタイム監視。

```bash
docker compose logs -f immich-backup-koki immich-backup-mie immich-backup-essential

```

### データの復元（リストア）方法

B2側で暗号化（SSE-B2）されているため、Web管理画面からの直接ダウンロードは不可。復元時はホスト側またはコンテナ側から `rclone copy` を使用。

```bash
rclone copy b2:immich-koki/admin/2026/06-10 /Users/fujisawakoki/Desktop/restore -v

```
