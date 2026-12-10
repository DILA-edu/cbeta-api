require 'test_helper'

# CheckAuthority 定義在 lib/tasks/check/authority.rake 裡
Rails.application.load_tasks unless defined?(CheckAuthority)

class CheckAuthorityTest < ActiveSupport::TestCase
  FakeAuthority = Struct.new(:catalog, :persons)

  setup do
    @xml_root = Dir.mktmpdir
    %w[T/T01/T01n0001.xml G/G131/G131n2386.xml].each do |path|
      FileUtils.mkdir_p(File.join(@xml_root, File.dirname(path)))
      File.write(File.join(@xml_root, path), '')
    end
  end

  teardown { FileUtils.remove_entry(@xml_root) }

  # 不讀真正的 Authority 檔案
  def checker(catalog, persons = {})
    CheckAuthority.allocate.tap do |c|
      c.instance_variable_set(:@xml_root, @xml_root)
      c.instance_variable_set(:@authority, FakeAuthority.new(catalog, persons))
    end
  end

  test 'XML 有、catalog 沒有的佛典列為錯誤並 raise' do
    c = checker({ 'T0001' => {} })

    assert_equal [ 'XML G/G131/G131n2386.xml 的佛典 G2386 在 Catalog Authority 中不存在' ], c.missing_works
    error = capture_io { assert_raises(RuntimeError) { c.check } }
    assert_match 'G2386', error.first
  end

  test 'contributor id 不在 Person Authority 列為錯誤' do
    catalog = { 'T0001' => { 'contributors' => [ { 'id' => 'A001' }, { 'id' => 'A002' }, { 'name' => '無 id' } ] },
                'G2386' => {} }
    c = checker(catalog, { 'A001' => {} })

    assert_equal [ 'Catalog Authority T0001 contributor id A002 在 Person Authority 中不存在' ], c.missing_contributors
  end

  test '全部都有時不 raise' do
    c = checker({ 'T0001' => {}, 'G2386' => {} })

    out, = capture_io { c.check }
    assert_match '無錯誤', out
  end
end
