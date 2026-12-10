# lines / toc_nodes / works 的 id 在 schema.rb 裡是 `id: :integer, default: nil`
# (2026-02 從 local SQLite dump 出來時, 這三張表的 id 沒有 AUTOINCREMENT)。
# 用 db:schema:load 建立的新 PostgreSQL DB 因此缺 id sequence, 匯入時 id 為 NULL 而失敗
# (2026-12 staging 新建 cbdata1 模擬 2027R1 時發現)。
#
# - PostgreSQL: id 沒有 default 時補上 sequence (既有的 production DB 已有, 不會變動)
# - SQLite: 把 id 改回一般的 primary key, 之後 dump 出來的 schema.rb 才會正確
class RestoreIdDefaults < ActiveRecord::Migration[8.1]
  TABLES = %w[lines toc_nodes works].freeze

  def up
    TABLES.each do |table|
      case connection.adapter_name
      when /postgres/i then restore_pg_sequence(table)
      when /sqlite/i   then restore_sqlite_primary_key(table)
      end
    end
  end

  def down
    # 不還原: 缺 id default 本來就是錯的
  end

  private

  def restore_pg_sequence(table)
    return if id_default(table).present?

    seq = "#{table}_id_seq"
    execute "CREATE SEQUENCE IF NOT EXISTS #{seq} OWNED BY #{table}.id"
    execute "SELECT setval('#{seq}', COALESCE((SELECT MAX(id) FROM #{table}), 0) + 1, false)"
    execute "ALTER TABLE #{table} ALTER COLUMN id SET DEFAULT nextval('#{seq}')"
  end

  def id_default(table)
    select_value(<<~SQL.squish)
      SELECT column_default FROM information_schema.columns
      WHERE table_schema = current_schema() AND table_name = #{quote(table)} AND column_name = 'id'
    SQL
  end

  def restore_sqlite_primary_key(table)
    sql = select_value("SELECT sql FROM sqlite_master WHERE type = 'table' AND name = #{quote(table)}")
    return if sql.nil? || sql.match?(/AUTOINCREMENT/i)

    change_column table, :id, :primary_key
  end
end
