require 'test_helper'
require 'tmpdir'
require 'zip'

# 鎖住 xml4docx 轉 docx 的 package 結構, 重點在 <graphic> 的圖片嵌入。
class XmlToDocxConverterTest < ActiveSupport::TestCase
  FIXTURES = Rails.root.join('test/fixtures/files')
  SAMPLE_XML = FIXTURES.join('xml4docx/sample.xml').to_s
  FIGURES = FIXTURES.join('figures').to_s

  test "圖片嵌入 word/media 並建立 relationship" do
    with_docx(SAMPLE_XML, figures_dir: FIGURES) do |docx, _warnings|
      # 同一張圖用了三次 (body 兩次 + footnote 一次), 只存一份 media
      assert_equal ['word/media/image1.gif'], docx.keys.grep(%r{\Aword/media/})
      assert_equal File.binread(File.join(FIGURES, 'T/sample.gif')), docx['word/media/image1.gif']

      assert_includes docx['[Content_Types].xml'], '<Default Extension="gif" ContentType="image/gif"/>'
      assert_includes docx['word/_rels/document.xml.rels'], 'Id="rIdImg1"'
      assert_includes docx['word/_rels/document.xml.rels'], 'Target="media/image1.gif"'
      assert_equal 2, docx['word/document.xml'].scan('r:embed="rIdImg1"').size
    end
  end

  test "中文字型只套用在 eastAsia, 西文用 Times New Roman" do
    with_docx(SAMPLE_XML, figures_dir: FIGURES) do |docx, _warnings|
      assert_includes docx['word/styles.xml'],
                      '<w:rFonts w:ascii="Times New Roman" w:hAnsi="Times New Roman" ' \
                      'w:eastAsia="新細明體" w:cs="Times New Roman"/>'
      # 西文字型也要進 fontTable
      assert_includes docx['word/fontTable.xml'], '<w:font w:name="Times New Roman">'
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

      with_docx(path) do |docx, _warnings|
        assert_includes docx['word/styles.xml'],
                        '<w:rFonts w:ascii="Arial" w:hAnsi="Arial" w:eastAsia="Arial" w:cs="Arial"/>'
      end
    end
  end

  test "font name 簡稱換成實際字型名稱" do
    Dir.mktmpdir do |dir|
      path = write_xml(dir, %(<p><font name="cbeta">\u{20001}</font></p>))

      with_docx(path) do |docx, _warnings|
        assert_includes docx['word/document.xml'], 'w:eastAsia="CBETA Supplement"'
        assert_includes docx['word/fontTable.xml'], '<w:font w:name="CBETA Supplement">'
        assert_not_includes docx['word/fontTable.xml'], 'w:name="cbeta"'
      end
    end
  end

  test "關閉拼字與文法檢查, 避免 Word 畫紅色波浪線" do
    with_docx(SAMPLE_XML, figures_dir: FIGURES) do |docx, _warnings|
      assert_includes docx['word/settings.xml'], '<w:hideSpellingErrors/>'
      assert_includes docx['word/settings.xml'], '<w:hideGrammaticalErrors/>'
      # docDefaults 一次關掉全文的校訂標記
      assert_includes docx['word/styles.xml'], '<w:noProof/>'
    end
  end

  test "settings.xml 標明 compatibilityMode 15, Word 才不會用相容模式開啟" do
    with_docx(SAMPLE_XML, figures_dir: FIGURES) do |docx, _warnings|
      assert_includes docx['word/settings.xml'],
                      '<w:compatSetting w:name="compatibilityMode" ' \
                      'w:uri="http://schemas.microsoft.com/office/word" w:val="15"/>'
    end
  end

  test "註腳裡的圖用 footnotes.xml 自己的 relationship" do
    with_docx(SAMPLE_XML, figures_dir: FIGURES) do |docx, _warnings|
      assert_includes docx['word/_rels/footnotes.xml.rels'], 'Id="rIdFnImg1"'
      assert_includes docx['word/_rels/footnotes.xml.rels'], 'Target="media/image1.gif"'
      assert_includes docx['word/footnotes.xml'], 'r:embed="rIdFnImg1"'
      # footnotes.xml 用到 r:embed, 必須宣告 r namespace
      assert_includes docx['word/footnotes.xml'], "xmlns:r=\"#{XmlToDocxConverter::R_NS}\""
    end
  end

  test "圖片以 96 DPI 換算 EMU" do
    with_docx(SAMPLE_XML, figures_dir: FIGURES) do |docx, _warnings|
      # sample.gif 是 44x35 px
      cx = 44 * XmlToDocxConverter::EMU_PER_PIXEL
      cy = 35 * XmlToDocxConverter::EMU_PER_PIXEL
      assert_includes docx['word/document.xml'], "<wp:extent cx=\"#{cx}\" cy=\"#{cy}\"/>"
    end
  end

  test "超出版面的圖等比縮小" do
    Dir.mktmpdir do |figures|
      write_gif_header(File.join(figures, 'T/huge.gif'), 900, 1722)
      xml = write_xml(figures, '<p><graphic url="T/huge.gif"/></p>')

      with_docx(xml, figures_dir: figures) do |docx, _warnings|
        cx, cy = docx['word/document.xml'].match(/<wp:extent cx="(\d+)" cy="(\d+)"\/>/).captures.map(&:to_i)

        assert_operator cx, :<=, XmlToDocxConverter::MAX_IMAGE_WIDTH_EMU
        assert_operator cy, :<=, XmlToDocxConverter::MAX_IMAGE_HEIGHT_EMU
        assert_in_delta 900.0 / 1722, cx.to_f / cy, 0.001 # 維持長寬比
      end
    end
  end

  test "找不到圖檔時退回文字佔位符" do
    with_docx(SAMPLE_XML, figures_dir: FIGURES) do |docx, warnings|
      assert_includes docx['word/document.xml'], '[image: T/missing.gif]'
      assert_includes warnings, 'Missing image file: T/missing.gif'
    end
  end

  test "未指定 figures_dir 時所有圖都是文字佔位符" do
    with_docx(SAMPLE_XML) do |docx, warnings|
      assert_empty docx.keys.grep(%r{\Aword/media/})
      assert_not_includes docx['[Content_Types].xml'], 'image/gif'
      assert_not_includes docx.keys, 'word/_rels/footnotes.xml.rels'
      assert_includes docx['word/document.xml'], '[image: T/sample.gif]'
      assert_includes warnings, 'figures_dir is not set; graphics are rendered as text placeholders.'
    end
  end

  test "註腳裡的 table 拆成獨立的 w:tbl" do
    Dir.mktmpdir do |dir|
      body = '<p>本文<footnote>註腳說明<table cols="2"><row><cell>甲</cell><cell>乙</cell></row></table>表格後的字</footnote></p>'
      with_docx(write_xml(dir, body)) do |docx, _warnings|
        footnotes = Nokogiri::XML(docx['word/footnotes.xml'])
        note = footnotes.xpath('//w:footnote[@w:id="1"]').first

        # w:tbl 不能包在 w:p 裡
        assert_equal 1, note.xpath('.//w:tbl').size
        assert_empty note.xpath('.//w:p//w:tbl')

        # 註腳編號在第一個段落, 表格前後都有段落
        kinds = note.element_children.map(&:name)
        assert_equal %w[p tbl p], kinds
        assert_equal 1, note.element_children.first.xpath('.//w:footnoteRef').size
        assert_includes note.element_children.first.text, '註腳說明'
        assert_includes note.element_children.last.text, '表格後的字'
      end
    end
  end

  test "table 預設有框線, style 寫 border:none 時不畫" do
    Dir.mktmpdir do |dir|
      body = '<table cols="1"><row><cell>甲</cell></row></table>' \
             '<table cols="2" style="border:none"><row><cell>乙</cell></row></table>'
      with_docx(write_xml(dir, body)) do |docx, _warnings|
        bordered, borderless = Nokogiri::XML(docx['word/document.xml']).xpath('//w:tbl')

        assert_equal %w[single], border_values(bordered).uniq
        assert_equal %w[none], border_values(borderless).uniq
        assert_equal 6, border_values(borderless).size
      end
    end
  end

  test "table 預設佔滿整頁, style 寫 width:auto 時依內容調寬並靠左" do
    Dir.mktmpdir do |dir|
      body = '<table cols="1"><row><cell>甲</cell></row></table>' \
             '<p>本文</p>' \
             '<table style="width:auto"><row><cell>乙</cell><cell>丙丙丙丙</cell></row></table>'
      with_docx(write_xml(dir, body)) do |docx, _warnings|
        full, fitted = Nokogiri::XML(docx['word/document.xml']).xpath('//w:tbl')

        assert_equal 'fixed', full.at_xpath('w:tblPr/w:tblLayout')['w:type']
        assert_nil full.at_xpath('w:tblPr/w:jc')
        assert_equal %w[9000], grid_widths(full)

        assert_equal 'autofit', fitted.at_xpath('w:tblPr/w:tblLayout')['w:type']
        assert_equal 'left', fitted.at_xpath('w:tblPr/w:jc')['w:val']
        assert_equal %w[tblW jc tblBorders tblLayout tblCellMar], fitted.at_xpath('w:tblPr').element_children.map(&:name)
        # 欄寬依內容估算: 字數多的欄比較寬, 總寬遠小於整頁
        narrow, wide = grid_widths(fitted).map(&:to_i)
        assert_operator narrow, :<, wide
        assert_operator narrow + wide, :<, 4000
      end
    end
  end

  test "相鄰的 table 之間一律插入空段落, 避免被合併成同一個 table" do
    Dir.mktmpdir do |dir|
      body = '<table cols="1"><row><cell>甲</cell></row></table>' \
             '<table cols="2"><row><cell>乙</cell><cell>丙</cell></row></table>' \
             '<table style="width:auto"><row><cell>丁</cell></row></table>' \
             '<table style="width:auto"><row><cell>戊</cell><cell>己</cell></row></table>'
      with_docx(write_xml(dir, body)) do |docx, _warnings|
        blocks = Nokogiri::XML(docx['word/document.xml']).xpath('//w:body/*').map(&:name)

        assert_equal %w[tbl p tbl p tbl p tbl sectPr], blocks
      end
    end
  end

  test "註腳開頭就是 table 時仍保有註腳編號" do
    Dir.mktmpdir do |dir|
      body = '<p>本文<footnote><table cols="1"><row><cell>甲</cell></row></table></footnote></p>'
      with_docx(write_xml(dir, body)) do |docx, _warnings|
        note = Nokogiri::XML(docx['word/footnotes.xml']).xpath('//w:footnote[@w:id="1"]').first

        assert_equal %w[p tbl p], note.element_children.map(&:name)
        assert_equal 1, note.xpath('.//w:footnoteRef').size
      end
    end
  end

  test "注標的字級跟著後面被注的內容" do
    Dir.mktmpdir do |dir|
      body = '<p style="font-size:24"><footnote>註一</footnote>標題' \
             '<footnote>註二</footnote><lb/><seg style="font-size:10">(夾注)</seg></p>'
      path = write_xml(dir, body)

      with_docx(path) do |docx, _warnings|
        document = Nokogiri::XML(docx['word/document.xml'])
        assert_equal '48', footnote_reference_size(document, 1)
        assert_equal '20', footnote_reference_size(document, 2)
      end
    end
  end

  test "後面是無數字 glyph 的字型時, 注標只跟字級不跟字型" do
    Dir.mktmpdir do |dir|
      body = '<p style="font-size:24"><footnote>註一</footnote>' \
             '<font name="sidd" style="font-size:10">先</font></p>'
      path = write_xml(dir, body)

      with_docx(path) do |docx, _warnings|
        document = Nokogiri::XML(docx['word/document.xml'])
        assert_equal '20', footnote_reference_size(document, 1)
        assert_nil footnote_reference_font(document, 1)
        # 被注的內容本身還是要用 Siddam
        assert_includes docx['word/document.xml'], 'w:eastAsia="Siddam"'
      end
    end
  end

  test "margin-left 與 text-indent 依段落字級換算成 w:ind" do
    styles = '<style name="m1">margin-left:1em</style>' \
             '<style name="h">font-size:18;margin-left:2em;text-align:center</style>'
    body = '<p rend="m1">a</p>' \
           '<p style="margin-left:2em;text-indent:-1em">b</p>' \
           '<p style="margin-left:0;text-indent:2em">c</p>' \
           '<p rend="h">d</p>' \
           '<list level="1" type="none"><item><p rend="m1">e</p></item></list>'

    Dir.mktmpdir do |dir|
      with_docx(write_xml(dir, body, styles: styles)) do |docx, _warnings|
        document = docx['word/document.xml']
        assert_includes document, '<w:pStyle w:val="m1"/><w:ind w:left="240"/>'
        assert_includes document, '<w:ind w:left="480" w:hanging="240"/>'
        assert_includes document, '<w:ind w:left="0" w:firstLine="480"/>'
        # em 以段落自己的字級 18pt 為準; w:ind 要排在 w:jc 前面
        assert_includes document, '<w:ind w:left="720"/><w:jc w:val="center"/>'
        # list 縮排 720 加上段落的 240, 只能有一個 w:ind
        assert_includes document, '<w:ind w:left="960"/>'
      end
    end
  end

  test "list 層級很深時縮小每層縮排, 不會排到版面外" do
    depth = 35
    body = (1..depth).map { |level| %(<list level="#{level}" type="none"><item><p>#{level}</p>) }.join +
           ('</item></list>' * depth)

    Dir.mktmpdir do |dir|
      with_docx(write_xml(dir, body)) do |docx, _warnings|
        indents = docx['word/document.xml'].scan(/<w:ind w:left="(\d+)"/).flatten.map(&:to_i)
        assert_equal depth, indents.size
        # 逐層遞增, 最深一層落在上限 270pt
        assert_equal indents.uniq.sort, indents
        assert_equal 5400, indents.last
      end
    end
  end

  test "list 自己的 margin-left 累加到底下各層段落" do
    styles = '<style name="m1">margin-left:1em</style>'
    body = '<list level="1" rend="m1"><item><p>a</p>' \
           '<list level="2" rend="m1"><item><p>b</p></item></list>' \
           '<list level="2" type="none"><item><p rend="m1">c</p></item></list>' \
           '</item></list>'

    Dir.mktmpdir do |dir|
      with_docx(write_xml(dir, body, styles: styles)) do |docx, _warnings|
        document = docx['word/document.xml']
        # level 1: 720 + list m1 240
        assert_includes document, '<w:ind w:left="960"/>'
        # level 2 兩段: 1440 + 外層 m1 240 + 內層 list 或段落的 m1 240
        assert_equal 2, document.scan('<w:ind w:left="1920"/>').size
      end
    end
  end

  test "package 各 part 都是合法 XML" do
    with_docx(SAMPLE_XML, figures_dir: FIGURES) do |docx, _warnings|
      docx.each do |name, content|
        next unless name.end_with?('.xml', '.rels')

        errors = Nokogiri::XML(content).errors
        assert_empty errors, "#{name} 不是合法 XML"
      end
    end
  end

  private

  # 轉出 docx 並把 zip 內容讀成 { part 名稱 => 內容 }
  def with_docx(xml_path, figures_dir: nil)
    Dir.mktmpdir do |dir|
      path = File.join(dir, 'out.docx')
      warnings = XmlToDocxConverter.new(xml_path, figures_dir: figures_dir).convert(path)
      parts = {}
      Zip::File.open(path) do |zip|
        zip.each do |entry|
          data = entry.get_input_stream.read
          # zip 讀出來是 BINARY, 要比對中文字串的 xml part 先標回 UTF-8
          data.force_encoding('UTF-8') if entry.name.end_with?('.xml', '.rels')
          parts[entry.name] = data
        end
      end
      yield parts, warnings
    end
  end

  def border_values(table)
    table.xpath('./w:tblPr/w:tblBorders/*').map { it['w:val'] }
  end

  def grid_widths(table)
    table.xpath('./w:tblGrid/w:gridCol').map { it['w:w'] }
  end

  # 注標所在 run 的字級 (half-point)
  def footnote_reference_size(document, id)
    run = document.at_xpath("//w:r[w:footnoteReference[@w:id=\'#{id}\']]")
    run.at_xpath('./w:rPr/w:sz').attribute('val').value
  end

  # 注標所在 run 的字型, 沒指定時回 nil
  def footnote_reference_font(document, id)
    run = document.at_xpath("//w:r[w:footnoteReference[@w:id=\'#{id}\']]")
    run.at_xpath('./w:rPr/w:rFonts')&.attribute('eastAsia')&.value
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
        <settings><styles><style name="default">font-size:12</style>#{styles}</styles></settings>
        <body>#{body}</body>
      </document>
    XML
    path
  end
end
