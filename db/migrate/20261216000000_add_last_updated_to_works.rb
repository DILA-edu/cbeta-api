# 佛典最後更新日期: 所屬 XML 檔最後一次 commit 的日期 (跨冊取最晚的),
# 與下載檔【版本記錄】的「最後更新」同一來源。
# 欄位不取名 updated_at / updated_on: Rails 會在 save 時自動蓋成現在時間。
class AddLastUpdatedToWorks < ActiveRecord::Migration[8.1]
  def change
    add_column :works, :last_updated, :date
  end
end
