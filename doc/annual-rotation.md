# 年度輪替 checklist

每年 CBETA 資料更新（R1 → R2 → R3 …）時，會把 app slot 輪替一輪。
本文件記錄輪替要做的事，以及為什麼版控裡的檔案一行都不用改。

## 概念：角色 symlink 與 slot 解耦

伺服器 `sakya.dila.edu.tw` 上有三個實體 slot：

    /var/www/cbapi1
    /var/www/cbapi2
    /var/www/cbapi3

以及兩條「角色」symlink：

    /var/www/cbeta-api-production -> /var/www/cbapi?
    /var/www/cbeta-api-staging    -> /var/www/cbapi?

版控裡的 `config/deploy/production.rb`、`config/deploy/staging.rb` 與伺服器上
Apache 的 `Define stable_path` / `dev_path` **都只寫角色路徑**，不寫 slot 編號。
輪替時只改 symlink，兩邊自然同步，不會出現版控與 Apache 設定不一致的情形。

查詢目前的對應關係：

    cap production slot:which
    cap staging slot:which

（等同於在伺服器上 `readlink -f /var/www/cbeta-api-production`。）

## 掛載對應

| 掛載路徑 | 角色 symlink | PassengerAppEnv | PassengerAppGroupName |
|---|---|---|---|
| `/stable` | `/var/www/cbeta-api-production` | production | `cbdata_stable` |
| `/dev` | `/var/www/cbeta-api-staging` | staging | `cbdata_dev` |

Apache 設定在 `/etc/apache2/sites-available/cbdata-sub.conf`（由 `cbdata.conf`
與 `cbdata-le-ssl.conf` 以 `Include` 引入）：

```apache
Define stable_path /var/www/cbeta-api-production
Define dev_path    /var/www/cbeta-api-staging
```

`PassengerAppGroupName` 跟著**角色**而非 slot，維持不變。

## 輪替步驟

以「cbapi2 由 staging 升為 production、cbapi3 接手 staging」為例：

1. 確認 staging（cbapi2）測試通過。
2. `dev` branch merge 進 `main`。
3. 準備新的 staging slot（cbapi3）：
   - `mkdir -p /var/www/cbapi3/shared/config`
   - 放 `database.yml`、`cb.yml`、`master.key`（見 doc/staging.md）
   - ⚠️ `cb.yml` 必須含 `api_origin_allowlist`（Origin 白名單不進版控）。
     漏了在過渡期內不會有症狀，但過渡期一結束前端就全站 401。
   - ⚠️ `cb.yml` 必須含 `api_internal_ip_ranges`（校內 IP 範圍不進版控）。
     漏了不會有明顯症狀，只是校內退回 60/min 的匿名額度，
     不容易聯想到是設定沒讀到。見 doc/api-key-design.md 3.4。
   - 上面兩個 key 都要在部署後跑 `cap staging rake api_key:config`
     （或在機器上 `RAILS_ENV=staging bundle exec rake api_key:config`）確認。
   - ⚠️ `cb.yml` 必須含 `elasticsearch:` 區塊，且 `index_alias` 要與另一個角色不同
     （production 用 `cbeta_text_current`、staging 用 `cbeta_text_staging`）。
     兩個角色共用同一個 Elasticsearch 服務，alias 相同會讓 staging 重建 index
     直接影響 production。見 doc/elasticsearch-deploy.md。
   - `database.yml` 的 `staging:` 區塊：內容 DB 指新的（如 `cbdata3`）、
     analytics 指 `analytics_dev`、**accounts 指 `accounts_dev`**
   - `database.yml` 的 `production:` 區塊：analytics 指 `cb_analytics`、
     **accounts 指 `cb_accounts`**
   - ⚠️ `Capfile` 有 `capistrano/rails/migrations`，deploy 會跑 `db:migrate`，
     多 DB 下**任何一個 DB 連不上就整個 deploy 失敗**。確認 accounts DB 已存在：

     ```bash
     psql -U pgcbapi -h localhost -d postgres -c 'CREATE DATABASE accounts_dev OWNER pgcbapi;'
     ```

   - `.envrc` 設 `export RAILS_ENV=staging`，然後 `direnv allow`
     （舊 slot 卸任前是 production，這一行一定要改）
4. ⚠️ 切換 symlink **之前**，先把兩個 slot 現有 release 裡寫死的角色路徑改成實體路徑。

   Capistrano 的 `deploy_to` 是角色 symlink，所以以 staging 身分 deploy 的 release，
   下列路徑都寫成 `/var/www/cbeta-api-staging/...`，而不是 `/var/www/cbapi2/...`：

   - slot 的 `current`（指向 `/var/www/cbeta-api-staging/releases/<id>`）
   - release 內的 linked_files / linked_dirs（`config/database.yml`、`config/cb.yml`、
     `log`、`data`、`public/download` 等）
   - release 內 `.bundle/config` 的 `BUNDLE_PATH`

   symlink 一換，這些路徑就會指到另一個 slot：先是 Apache 回 403
   （`AH00037: Symbolic link not allowed or link target not accessible`），
   修好 `current` 後 Passenger 又因 Bundler 找不到 gem 而 500。
   2026-12-01 R3 切換時 `/stable` 因此中斷約 2 分鐘。

   以要升為 production 的 slot（例：cbapi2，原本是 staging）為例：

   ```bash
   S=/var/www/cbapi2; OLD=/var/www/cbeta-api-staging
   R=$(readlink -f $S/current)              # 在換 symlink 前取得實際 release
   R=$S/releases/$(basename $R)
   ln -sfn $R $S/current.tmp && mv -T $S/current.tmp $S/current
   cd $R && find . -maxdepth 3 -type l -lname "$OLD/*" | while read l; do
     t=$(readlink "$l"); ln -sfn "$S/${t#$OLD/}" "$l.tmp" && mv -T "$l.tmp" "$l"
   done
   sed -i "s#$OLD/shared/bundle#$S/shared/bundle#" $R/.bundle/config
   ```

   卸任 production 的 slot 同理（`OLD=/var/www/cbeta-api-production`）。
   切換完成後各自再 `cap production deploy` / `cap staging deploy` 一次，
   產生路徑正確的新 release。

5. 切換角色 symlink：

   ```bash
   ln -sfn /var/www/cbapi2 /var/www/cbeta-api-production
   ln -sfn /var/www/cbapi3 /var/www/cbeta-api-staging
   ```

6. `sudo systemctl reload apache2`（若兩個角色的 Ruby 版本不同，先改 `cbdata-sub.conf` 對應 vhost 的 `PassengerRuby`，見下方注意事項）
7. Passenger 會 resolve realpath，改完 symlink 必須 restart：

   ```bash
   cap production deploy:restart
   cap staging deploy:restart
   ```

8. 把新 production 的 Elasticsearch alias 切到該季的 index（**四個 index 都要**）：

   ```sh
   cd /var/www/cbeta-api-production/current
   RAILS_ENV=production bundle exec rake elastic:info    # 先看各 alias 指向哪個 index

   RAILS_ENV=production bundle exec rake 'elastic:promote[text,cbeta_text_2026r3_003]'
   RAILS_ENV=production bundle exec rake 'elastic:promote[notes,cbeta_notes_2026r3_003]'
   RAILS_ENV=production bundle exec rake 'elastic:promote[titles,cbeta_titles_2026r3_003]'
   RAILS_ENV=production bundle exec rake 'elastic:promote[chunks,cbeta_chunks_2026r3_003]'
   ```

   為什麼需要這一步：ES 的 index 名帶**季號**、alias 帶**角色**。季度流程是在
   staging 跑的，新 index 當時被 promote 到 `cbeta_*_staging`；slot 升為
   production 後讀的是 `cbeta_*_current`，那些 alias 還指著上一季的 index。
   （這是原子操作，隨時可以 promote 回舊 index 退版。）

   index 名稱只帶種類、季號、序號，不帶角色（5.18.16 起；之前建的叫
   `cbeta_*_staging_<季號>_<序號>`）。實際名稱以 `rake elastic:info` 看到的
   staging alias 指向為準，2026R3 是 `_003`。
   promote 之後兩個角色指向同一個 index，在 staging 換到下一季之前不能重建它
   （`elastic:rebuild` 會擋，見 doc/elasticsearch-deploy.md「index 命名的改變」）。


9. 用 `cap production slot:which` / `cap staging slot:which` 驗證。

## accounts DB 不隨輪替搬移

內容 DB（primary）每年隨資料更新清掉重建，但**使用者與 API key 資料放在獨立的
accounts DB**，固定為：

| 環境 | accounts DB |
|---|---|
| production | `cb_accounts` |
| staging | `accounts_dev` |

做法是每個 slot 的 `shared/config/database.yml` 中，`production:` 區塊的 accounts
一律指 `cb_accounts`、`staging:` 區塊一律指 `accounts_dev`。切換 `PassengerAppEnv`
時就自動換過去，**輪替 checklist 不必多一步搬資料**。

附帶效果：staging 測試期間產生的帳號留在 `accounts_dev`，不會汙染 production。

Firebase 備份同理：每個 slot 的 `shared/config/cb.yml` 在 `production:` 與
`staging:` 區塊各自設好 `firebase_backup`，備份目標就跟著 `Rails.env` 切換；
cron 用角色 symlink 路徑，也不必改。見 [accounts-backup.md](accounts-backup.md)。

## 注意事項

- `cbdata-sub.conf` 的 `PassengerRuby` 寫死 Ruby 版本路徑，production 與 staging 的
  vhost 各一行。`Gemfile` 有指定 `ruby` 版本，所以升為 production 的 slot 若用了較新的
  Ruby，必須在 reload 前把 production vhost 那一行改成同一版，否則 app 起不來。
  （2026-12-01 R3 切換時 production 由 4.0.9 改為 4.0.10。）

- Capistrano 的 `deploy_to` 指向 symlink 完全正常，`releases/` 與 `shared/`
  都建在實體目錄內。
- `api.cbetaonline.cn` 已於 2026-08-21 廢棄（`cn` 環境與 `cbdata-cn.conf`
  一併退場），輪替時不必再確認那一份 vhost。
- 代價：「現在誰是 production」在版控裡看不到，只能問伺服器
  （`cap production slot:which`）。這是刻意的取捨 —— 換來的是輪替時不必改版控。

## 沿革

- 2026-09-07：本方案**首次實際套用**於伺服器。在此之前 `/var/www` 上並沒有
  角色 symlink，Apache 的 `stable_path` / `dev_path` 都直接寫 `cbapi2`。
  這次建立兩條 symlink（production → cbapi2、staging → cbapi3）、把 Apache
  改成引用 symlink，並把 cbapi3 準備為 2026R3 測試環境。
