require 'test_helper'

# `ImportCatalog` 定義在 lib/tasks/import/catalog.rake 裡,
# 透過 load_tasks 載入 rake 檔即可取得該 class 常數。
Rails.application.load_tasks unless defined?(ImportCatalog)

# advance_nav.txt 有一種節點格式是「cbeta 行首資訊 + 標題」, 例如:
#   T09n0262_p0056c02 T0262 (卷7) 妙法蓮華經觀世音菩薩普門品
#
# 行首資訊要交給 GotoService 解析, 把 work / file / juan / lb
# 填進 CatalogEntry。
class ImportCatalogTest < ActiveSupport::TestCase
  setup do
    @importer = ImportCatalog.new
    @importer.instance_variable_set(:@log, StringIO.new)
  end

  test "LINEHEAD_REGEX 只吃行首資訊格式" do
    assert_match ImportCatalog::LINEHEAD_REGEX, "T09n0262_p0056c02"
    assert_match ImportCatalog::LINEHEAD_REGEX, "T02n0142a_p0863c17"
    assert_match ImportCatalog::LINEHEAD_REGEX, "T02n0142ap0863c17"
    assert_match ImportCatalog::LINEHEAD_REGEX, "HC01n00001_p0001a01"
    assert_no_match ImportCatalog::LINEHEAD_REGEX, "T0262"       # 一般典籍編號
    assert_no_match ImportCatalog::LINEHEAD_REGEX, "T0220_576"   # 卷號節點
    assert_no_match ImportCatalog::LINEHEAD_REGEX, "bulei.html"
  end

  test "行首資訊節點填入 CatalogEntry 各欄位" do
    node = build_node("T09n0262_p0056c02 T0262 (卷7) 妙法蓮華經觀世音菩薩普門品")

    @importer.send(:handle_linehead_node, "orig-T.001", node: node, start: 3)

    entry = CatalogEntry.last
    assert_equal "orig-T.001.003", entry.n
    assert_equal "T0262 (卷7) 妙法蓮華經觀世音菩薩普門品", entry.label
    assert_equal "work", entry.node_type
    assert_equal "T0262", entry.work
    assert_equal "T09n0262", entry.file
    assert_equal "0056c02", entry.lb
    assert_equal 7, entry.juan_start
    assert_equal 7, entry.juan_end
    assert_equal 3, entry.sort
  end

  test "卷號範圍節點填入起訖卷與 node_type" do
    node = build_node("T0220_001..400 T0220 (卷1-400) 大般若波羅蜜多經第1會")

    @importer.send(:handle_juan_node, "CBETA.003.001", node: node, start: 1)

    entry = CatalogEntry.last
    assert_equal "T0220 (卷1-400) 大般若波羅蜜多經第1會", entry.label
    assert_equal "work", entry.node_type
    assert_equal "T0220", entry.work
    assert_equal 1, entry.juan_start
    assert_equal 400, entry.juan_end
  end

  test "單卷節點的起訖卷相同" do
    node = build_node("T0220_576 T0220 (卷576) 大般若波羅蜜多經第8會那伽室利分")

    @importer.send(:handle_juan_node, "CBETA.003.008", node: node, start: 1)

    entry = CatalogEntry.last
    assert_equal 576, entry.juan_start
    assert_equal 576, entry.juan_end
  end

  test "沒有全文的佛典依 works.alt 展開對照" do
    Work.create!(n: 'X0002', canon: 'X', title: '父子合集經', alt: 'T0320')

    @importer.send(:add_work, "CBETA.001", 1, 'X0002', {})

    entry = CatalogEntry.find_by(n: "CBETA.001.001")
    assert_equal "alt", entry.node_type
    assert_equal %w[T0320], CatalogEntry.where(parent: entry.n).pluck(:work)
  end

  # 對照清單含有佛典本身 = CBETA 收錄其中一部分 (選錄)
  test "works.alt 含有佛典本身時視為一般佛典，不展開" do
    Work.create!(n: 'JB214', canon: 'J', title: '蕅益大師佛學十種', alt: 'X0615+X60n1123_p0540a16+JB214')

    @importer.send(:add_work, "orig-J.027.013", 9, 'JB214', {})

    entry = CatalogEntry.find_by(n: "orig-J.027.013.009")
    assert_equal "work", entry.node_type
    assert_equal "JB214", entry.work
    assert_equal 0, CatalogEntry.where(parent: entry.n).count
  end

  test "行首資訊在 CBETA 裡找不到就中止匯入" do
    node = build_node("T09n0262_p9999a01 T0262 不存在的行")

    e = assert_raises(RuntimeError) do
      @importer.send(:handle_linehead_node, "orig-T.001", node: node, start: 1)
    end
    assert_match "T09n0262_p9999a01", e.message
    assert_equal 0, CatalogEntry.count
  end

  test '來源文字含 " < & 時完整保留, 不被截斷' do
    response = Struct.new(:status, :body).new(200, %(部類\n\tA "B" <C> & D &CB00001;\n))
    Faraday.define_singleton_method(:get) { |*| response }

    xml = @importer.send(:read_catalog_text, 'https://example.org/test.txt')
    texts = Nokogiri::XML(xml).xpath('//node').map { it['text'] }

    assert_equal [ '部類', 'A "B" <C> & D ●' ], texts
  ensure
    Faraday.singleton_class.remove_method(:get)
    FileUtils.rm_f(%w[txt xml].map { Rails.root.join('log', "catalog-test.#{it}") })
  end

  test '匯入中途失敗時整個 rollback, 舊目錄保持完整' do
    CatalogEntry.create!(n: 'CBETA.001', parent: 'CBETA', label: '舊的部類', sort: 1)
    @importer.define_singleton_method(:open_log) { @log = StringIO.new }
    @importer.define_singleton_method(:import_file) { |*, **| raise 'Failed to fetch file' }

    assert_raises(RuntimeError) { capture_io { @importer.import } }
    assert CatalogEntry.exists?(n: 'CBETA.001')
  end

  private

  def build_node(text)
    Nokogiri::XML(%(<root><node text="#{text}"/></root>)).at_xpath("//node")
  end
end
