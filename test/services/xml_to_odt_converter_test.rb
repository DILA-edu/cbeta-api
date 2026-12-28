# frozen_string_literal: true

require 'test_helper'
require 'tmpdir'
require 'zip'

# 鎖住 xml4docx 轉 odt 的 package 結構, 重點在 ODF 特有的規則:
# mimetype 不壓縮、automatic style、covered cell、manifest。
class XmlToOdtConverterTest < ActiveSupport::TestCase
  FIXTURES = Rails.root.join('test/fixtures/files')
  SAMPLE_XML = FIXTURES.join('xml4docx/sample.xml').to_s
  FIGURES = FIXTURES.join('figures').to_s

  test "mimetype 是第一個 entry 且不壓縮" do
    Dir.mktmpdir do |dir|
      path = File.join(dir, 'out.odt')
      XmlToOdtConverter.new(SAMPLE_XML).convert(path)

      Zip::File.open(path) do |zip|
        first = zip.entries.first
        assert_equal 'mimetype', first.name
        assert_equal Zip::Entry::STORED, first.compression_method
        assert_equal XmlToOdtConverter::MIMETYPE, first.get_input_stream.read
      end
    end
  end

  # ODF 規定 mimetype 不得有 extra field; 工具靠 offset 38 的 magic 判斷是 odt。
  # rubyzip 3 預設會加 Zip64 extra field, 把 mimetype 字串往後推
  test "mimetype 的 local header 沒有 extra field" do
    Dir.mktmpdir do |dir|
      path = File.join(dir, 'out.odt')
      XmlToOdtConverter.new(SAMPLE_XML).convert(path)

      header = File.binread(path, 38 + XmlToOdtConverter::MIMETYPE.bytesize)
      assert_equal 0, header[28, 2].unpack1('v'), 'extra field length'
      assert_equal "mimetype#{XmlToOdtConverter::MIMETYPE}", header[30..]
    end
  end

  test "圖片存進 Pictures 並登記在 manifest" do
    with_odt(SAMPLE_XML, figures_dir: FIGURES) do |odt, _warnings|
      # 同一張圖用了三次 (body 兩次 + footnote 一次), 只存一份
      assert_equal ['Pictures/image1.gif'], odt.keys.grep(%r{\APictures/})
      assert_equal File.binread(File.join(FIGURES, 'T/sample.gif')), odt['Pictures/image1.gif']

      assert_includes odt['META-INF/manifest.xml'],
                      '<manifest:file-entry manifest:full-path="Pictures/image1.gif" manifest:media-type="image/gif"/>'
      assert_equal 3, odt['content.xml'].scan('xlink:href="Pictures/image1.gif"').size
    end
  end

  test "圖片以 96 DPI 換算 cm" do
    with_odt(SAMPLE_XML, figures_dir: FIGURES) do |odt, _warnings|
      # sample.gif 是 44x35 px
      assert_includes odt['content.xml'], 'svg:width="1.164cm" svg:height="0.926cm"'
    end
  end

  test "超出版面的圖等比縮小" do
    Dir.mktmpdir do |figures|
      write_gif_header(File.join(figures, 'T/huge.gif'), 900, 1722)
      xml = write_xml(figures, '<p><graphic url="T/huge.gif"/></p>')

      with_odt(xml, figures_dir: figures) do |odt, _warnings|
        width, height = odt['content.xml'].match(/svg:width="([\d.]+)cm" svg:height="([\d.]+)cm"/).captures.map(&:to_f)

        # 輸出只保留 3 位小數, 比較時用同樣的精度
        assert_operator width, :<=, XmlToOdtConverter::MAX_IMAGE_WIDTH_CM.round(3)
        assert_operator height, :<=, XmlToOdtConverter::MAX_IMAGE_HEIGHT_CM.round(3)
        assert_in_delta 900.0 / 1722, width / height, 0.001 # 維持長寬比
      end
    end
  end

  test "找不到圖檔時退回文字佔位符" do
    with_odt(SAMPLE_XML, figures_dir: FIGURES) do |odt, warnings|
      assert_includes odt['content.xml'], '[image: T/missing.gif]'
      assert_includes warnings, 'Missing image file: T/missing.gif'
    end
  end

  test "未指定 figures_dir 時所有圖都是文字佔位符" do
    with_odt(SAMPLE_XML) do |odt, warnings|
      assert_empty odt.keys.grep(%r{\APictures/})
      assert_not_includes odt['META-INF/manifest.xml'], 'image/gif'
      assert_includes odt['content.xml'], '[image: T/sample.gif]'
      assert_includes warnings, 'figures_dir is not set; graphics are rendered as text placeholders.'
    end
  end

  test "相同格式共用一個 automatic style" do
    Dir.mktmpdir do |dir|
      body = '<p><seg style="font-weight:bold">甲</seg>乙<seg style="font-weight:bold">丙</seg></p>'
      with_odt(write_xml(dir, body)) do |odt, _warnings|
        content = odt['content.xml']
        names = content.scan(/<text:span text:style-name="(T\d+)">/).flatten

        assert_equal %w[T1 T1], names
        assert_equal 1, content.scan('style:family="text"').size
        # 與 default 相同的「乙」不需要 span
        assert_includes content, '</text:span>乙<text:span'
      end
    end
  end

  test "跨欄跨列的儲存格補上 covered cell" do
    Dir.mktmpdir do |dir|
      body = <<~XML
        <table cols="3">
          <row><cell cols="2" rows="2">甲</cell><cell>乙</cell></row>
          <row><cell>丙</cell></row>
        </table>
      XML
      with_odt(write_xml(dir, body)) do |odt, _warnings|
        table = Nokogiri::XML(odt['content.xml']).at_xpath('//table:table')
        rows = table.xpath('./table:table-row')

        # 每列都要湊滿 3 欄
        assert_equal([3, 3], rows.map { |row| row.element_children.size })
        assert_equal 3, table.xpath('.//table:covered-table-cell').size

        merged = rows.first.element_children.first
        assert_equal '2', merged['table:number-columns-spanned']
        assert_equal '2', merged['table:number-rows-spanned']
      end
    end
  end

  test "欄寬平均分配到版面寬度" do
    Dir.mktmpdir do |dir|
      body = '<table cols="4"><row><cell>甲</cell><cell>乙</cell><cell>丙</cell><cell>丁</cell></row></table>'
      with_odt(write_xml(dir, body)) do |odt, _warnings|
        content = odt['content.xml']
        column = Nokogiri::XML(content).at_xpath('//table:table-column')
        assert_equal '4', column['table:number-columns-repeated']

        width = content.match(/style:column-width="([\d.]+)cm"/)[1].to_f
        assert_in_delta XmlToOdtConverter::CONTENT_WIDTH_CM / 4, width, 0.01
      end
    end
  end

  test "style 寫 width:auto 時依內容估欄寬, table 寬度為各欄總和" do
    Dir.mktmpdir do |dir|
      body = '<table style="width:auto"><row><cell>乙</cell><cell>丙丙丙丙</cell></row></table>'
      with_odt(write_xml(dir, body)) do |odt, _warnings|
        content = odt['content.xml']
        doc = Nokogiri::XML(content)
        columns = doc.xpath('//table:table-column')
        assert_equal 2, columns.size

        widths = columns.map do |column|
          content.match(/style:name="#{column['table:style-name']}".*?style:column-width="([\d.]+)cm"/m)[1].to_f
        end
        narrow, wide = widths
        assert_operator narrow, :<, wide
        assert_operator narrow + wide, :<, 7

        table_style = doc.at_xpath('//table:table')['table:style-name']
        table_width = content.match(/style:name="#{table_style}".*?style:width="([\d.]+)cm"/m)[1].to_f
        assert_in_delta narrow + wide, table_width, 0.01
      end
    end
  end

  test "連續的 table 之間一律留距離" do
    Dir.mktmpdir do |dir|
      body = '<table cols="1"><row><cell>甲</cell></row></table>' \
             '<table cols="1"><row><cell>乙</cell></row></table>' \
             '<table style="width:auto"><row><cell>丙</cell></row></table>' \
             '<table style="width:auto"><row><cell>丁</cell></row></table>'
      with_odt(write_xml(dir, body)) do |odt, _warnings|
        content = odt['content.xml']
        margins = Nokogiri::XML(content).xpath('//table:table').map do |table|
          content.match(/style:name="#{table['table:style-name']}".*?<style:table-properties([^>]*)>/m)[1][/fo:margin-top="([^"]+)"/, 1]
        end

        assert_equal [nil, '0.3cm', '0.3cm', '0.3cm'], margins
      end
    end
  end

  test "width:auto table 的 row 不可跨頁分割, 一般 table 不限制" do
    Dir.mktmpdir do |dir|
      body = '<table cols="1"><row><cell>甲</cell></row></table>' \
             '<table style="width:auto"><row><cell>乙</cell></row><row><cell>丙</cell></row></table>'
      with_odt(write_xml(dir, body)) do |odt, _warnings|
        doc = Nokogiri::XML(odt['content.xml'])
        keep_together = doc.xpath('//table:table').map do |table|
          table.xpath('./table:table-row').map do |row|
            name = row['table:style-name']
            name && doc.at_xpath(%(//style:style[@style:name="#{name}"]/style:table-row-properties))&.[]('fo:keep-together')
          end
        end

        assert_equal [[nil], %w[always always]], keep_together
      end
    end
  end

  test "table 預設有框線, style 寫 border:none 時連補位的空 cell 都不畫" do
    Dir.mktmpdir do |dir|
      body = '<table cols="1"><row><cell>甲</cell></row></table>' \
             '<table cols="2" style="border:none">' \
             '<row><cell>乙</cell><cell rows="2">丙</cell></row><row/></table>'
      with_odt(write_xml(dir, body)) do |odt, _warnings|
        doc = Nokogiri::XML(odt['content.xml'])
        border_of = lambda do |cell|
          doc.at_xpath(%(//style:style[@style:name="#{cell['table:style-name']}"]/style:table-cell-properties))['fo:border']
        end
        bordered, borderless = doc.xpath('//table:table')

        assert_equal XmlToOdtConverter::TABLE_BORDER, border_of.call(bordered.at_xpath('.//table:table-cell'))
        # 第二列的第一欄沒有 cell, 會補一個空 cell
        cells = borderless.xpath('.//table:table-cell')
        assert_equal 3, cells.size
        assert_equal %w[none], cells.map { border_of.call(it) }.uniq
      end
    end
  end

  test "註腳就地展開, 不需要獨立的 part" do
    Dir.mktmpdir do |dir|
      body = '<p>本文<footnote>註腳說明</footnote></p>'
      with_odt(write_xml(dir, body)) do |odt, _warnings|
        note = Nokogiri::XML(odt['content.xml']).at_xpath('//text:note')

        assert_equal 'footnote', note['text:note-class']
        assert_equal '1', note.at_xpath('./text:note-citation').text
        assert_includes note.at_xpath('./text:note-body').text, '註腳說明'
      end
    end
  end

  test "註腳裡的 table 拆成獨立的 table:table" do
    Dir.mktmpdir do |dir|
      body = '<p>本文<footnote>註腳說明<table cols="2"><row><cell>甲</cell><cell>乙</cell></row></table>表格後的字</footnote></p>'
      with_odt(write_xml(dir, body)) do |odt, _warnings|
        note_body = Nokogiri::XML(odt['content.xml']).at_xpath('//text:note/text:note-body')

        # table 不能包在 text:p 裡
        assert_equal 1, note_body.xpath('./table:table').size
        assert_empty note_body.xpath('.//text:p//table:table')
        assert_equal %w[p table p], note_body.element_children.map(&:name)
      end
    end
  end

  test "標題 style 轉成 text:h 並帶 outline level" do
    Dir.mktmpdir do |dir|
      path = File.join(dir, 'input.xml')
      File.write(path, <<~XML)
        <?xml version="1.0" encoding="UTF-8"?>
        <document>
          <settings>
            <styles>
              <style name="default">font-size:12</style>
              <style name="標題 2">font-size:16;font-weight:bold</style>
            </styles>
          </settings>
          <body><p rend="標題 2">卷一</p></body>
        </document>
      XML

      with_odt(path) do |odt, _warnings|
        heading = Nokogiri::XML(odt['content.xml']).at_xpath('//text:h')
        assert_equal '2', heading['text:outline-level']
        assert_equal '卷一', heading.text

        # style:name 不能有空白, 原名放 display-name
        assert_includes odt['styles.xml'], 'style:display-name="標題 2"'
        assert_includes odt['styles.xml'], 'style:default-outline-level="2"'
      end
    end
  end

  test "footer 的頁碼變成 ODF 的頁碼欄位" do
    with_odt(SAMPLE_XML) do |odt, _warnings|
      footer = Nokogiri::XML(odt['styles.xml']).at_xpath('//style:master-page/style:footer')

      assert_equal 1, footer.xpath('.//text:page-number').size
      assert_equal 1, footer.xpath('.//text:page-count').size
      assert_includes footer.text, '頁'
    end
  end

  test "連續空白用 text:s 保留" do
    Dir.mktmpdir do |dir|
      with_odt(write_xml(dir, '<p>甲   乙</p>')) do |odt, _warnings|
        assert_includes odt['content.xml'], '甲 <text:s text:c="2"/>乙'
      end
    end
  end

  test "title 與 byline 寫進 meta.xml" do
    with_odt(SAMPLE_XML) do |odt, _warnings|
      assert_includes odt['meta.xml'], '<dc:title>圖片測試</dc:title>'
      assert_includes odt['meta.xml'], '<meta:initial-creator>測試</meta:initial-creator>'
    end
  end

  test "package 各 part 都是合法 XML" do
    with_odt(SAMPLE_XML, figures_dir: FIGURES) do |odt, _warnings|
      odt.each do |name, content|
        next unless name.end_with?('.xml')

        assert_empty Nokogiri::XML(content).errors, "#{name} 不是合法 XML"
      end
    end
  end

  test "font name 簡稱換成實際字型名稱" do
    Dir.mktmpdir do |dir|
      path = write_xml(dir, %(<p><font name="cbeta">\u{20001}</font></p>))

      with_odt(path) do |odt, _warnings|
        # 含空白的字型名稱要加單引號, 單引號在 XML attribute 裡是 &#39;
        assert_includes odt['content.xml'], 'style:font-family-asian="&#39;CBETA Supplement&#39;"'
        assert_not_includes odt['content.xml'], 'cbeta'
      end
    end
  end

  test "注標的字級跟著後面被注的內容" do
    Dir.mktmpdir do |dir|
      body = '<p style="font-size:24"><footnote>註一</footnote>標題' \
             '<footnote>註二</footnote><lb/><seg style="font-size:10">(夾注)</seg></p>'
      path = write_xml(dir, body)

      with_odt(path) do |odt, _warnings|
        content = Nokogiri::XML(odt['content.xml'])
        assert_equal '24pt', footnote_citation_size(content, 'ftn1')
        assert_equal '10pt', footnote_citation_size(content, 'ftn2')
      end
    end
  end

  test "後面是無數字 glyph 的字型時, 注標只跟字級不跟字型" do
    Dir.mktmpdir do |dir|
      body = '<p style="font-size:24"><footnote>註一</footnote>' \
             '<font name="sidd" style="font-size:10">先</font></p>'
      path = write_xml(dir, body)

      with_odt(path) do |odt, _warnings|
        content = Nokogiri::XML(odt['content.xml'])
        assert_equal '10pt', footnote_citation_size(content, 'ftn1')
        assert_nil footnote_citation_font(content, 'ftn1')
        # 被注的內容本身還是要用 Siddam
        assert_includes odt['content.xml'], 'style:font-family-asian="Siddam"'
      end
    end
  end

  private

  # 轉出 odt 並把 zip 內容讀成 { part 名稱 => 內容 }
  test "中文字型只套用在 asian, 西文用 Times New Roman" do
    with_odt(SAMPLE_XML, figures_dir: FIGURES) do |odt, _warnings|
      assert_includes odt['styles.xml'],
                      %(fo:font-family="&#39;Times New Roman&#39;" style:font-family-asian="新細明體" ) +
                      %(style:font-family-complex="&#39;Times New Roman&#39;")
    end
  end

  test "非中文字型維持原字型, 不改成 Times New Roman" do
    Dir.mktmpdir do |dir|
      path = File.join(dir, 'input.xml')
      File.write(path, <<~XML)
        <?xml version="1.0" encoding="UTF-8"?>
        <document>
          <settings><styles><style name="default">font-family:Arial;font-size:12</style></styles></settings>
          <body><p>test</p></body>
        </document>
      XML

      with_odt(path) do |odt, _warnings|
        assert_includes odt['styles.xml'],
                        %(fo:font-family="Arial" style:font-family-asian="Arial" style:font-family-complex="Arial")
      end
    end
  end

  test "margin-left 與 text-indent 依段落字級換算成 cm" do
    styles = '<style name="m1">margin-left:1em</style>'
    body = '<p rend="m1">a</p>' \
           '<p style="margin-left:2em;text-indent:-1em">b</p>' \
           '<p style="font-size:18;margin-left:2em">c</p>' \
           '<list level="1" type="none"><item><p rend="m1">d</p></item></list>'

    Dir.mktmpdir do |dir|
      with_odt(write_xml(dir, body, styles: styles)) do |odt, _warnings|
        content = odt['content.xml']
        # 12pt = 0.423cm
        assert_includes content, 'fo:margin-left="0.423cm"'
        assert_includes content, 'fo:margin-left="0.847cm" fo:text-indent="-0.423cm"'
        assert_includes content, 'fo:margin-left="1.27cm"'
        # list 縮排 1.27cm 加上段落的 0.423cm
        assert_includes content, 'fo:margin-left="1.693cm"'
      end
    end
  end

  test "list 層級很深時縮小每層縮排, 不會排到版面外" do
    depth = 35
    body = (1..depth).map { |level| %(<list level="#{level}" type="none"><item><p>#{level}</p>) }.join +
           ('</item></list>' * depth)

    Dir.mktmpdir do |dir|
      with_odt(write_xml(dir, body)) do |odt, _warnings|
        indents = odt['content.xml'].scan(/fo:margin-left="([\d.]+)cm"/).flatten.map(&:to_f)
        assert_equal depth, indents.size
        # 逐層遞增, 最深一層落在上限 270pt
        assert_equal indents.uniq.sort, indents
        assert_equal 9.525, indents.last
      end
    end
  end

  test "list 自己的 margin-left 累加到底下各層段落" do
    styles = '<style name="m1">margin-left:1em</style>'
    body = '<list level="1" rend="m1"><item><p>a</p>' \
           '<list level="2" rend="m1"><item><p>b</p></item></list>' \
           '</item></list>'

    Dir.mktmpdir do |dir|
      with_odt(write_xml(dir, body, styles: styles)) do |odt, _warnings|
        content = odt['content.xml']
        # level 1: 1.27cm + 0.423cm; level 2: 2.54cm + 0.423cm × 2
        assert_includes content, 'fo:margin-left="1.693cm"'
        assert_includes content, 'fo:margin-left="3.387cm"'
      end
    end
  end

  test "語言標成 zxx, LibreOffice 就不會做拼字與文法檢查" do
    with_odt(SAMPLE_XML, figures_dir: FIGURES) do |odt, _warnings|
      assert_includes odt['styles.xml'], 'fo:language="zxx" fo:country="none"'
      assert_includes odt['styles.xml'], 'style:language-asian="zxx" style:country-asian="none"'
      assert_includes odt['styles.xml'], 'style:language-complex="zxx" style:country-complex="none"'
      # 只設在 default-style, 不該汙染每個 run 的 automatic style
      assert_not_includes odt['content.xml'], 'fo:language="zxx"'
    end
  end

  def with_odt(xml_path, figures_dir: nil)
    Dir.mktmpdir do |dir|
      path = File.join(dir, 'out.odt')
      warnings = XmlToOdtConverter.new(xml_path, figures_dir: figures_dir).convert(path)
      parts = {}
      Zip::File.open(path) do |zip|
        zip.each do |entry|
          content = entry.get_input_stream.read
          # 圖片保持 binary, 其餘都是 UTF-8 文字
          parts[entry.name] = entry.name.start_with?('Pictures/') ? content : content.force_encoding('UTF-8')
        end
      end
      yield parts, warnings
    end
  end

  # 包住註腳的 text:span 所用的字級
  def footnote_citation_size(content, note_id)
    footnote_citation_properties(content, note_id).attribute('font-size').value
  end

  # 包住註腳的 text:span 所用的字型, 沒指定時回 nil
  def footnote_citation_font(content, note_id)
    footnote_citation_properties(content, note_id).attribute('font-family-asian')&.value
  end

  def footnote_citation_properties(content, note_id)
    span = content.at_xpath("//text:span[text:note[@text:id='#{note_id}']]")
    name = span.attribute('style-name').value
    content.at_xpath("//style:style[@style:name='#{name}']/style:text-properties")
  end

  # 只要 header 正確就能讀出尺寸, 測縮放不需要完整的圖片資料
  def write_gif_header(path, width, height)
    FileUtils.mkdir_p(File.dirname(path))
    File.binwrite(path, "GIF89a".b + [width, height].pack('v2') + "\x00\x00\x00".b)
  end

  def write_xml(dir, body, styles: '')
    path = File.join(dir, 'input.xml')
    File.write(path, <<~XML)
      <?xml version="1.0" encoding="UTF-8"?>
      <document>
        <settings>
          <footer>第 {Page} 頁／共 {NumPages} 頁</footer>
          <styles><style name="default">font-size:12</style>#{styles}</styles>
        </settings>
        <body>#{body}</body>
      </document>
    XML
    path
  end
end
