# frozen_string_literal: true

require 'cgi/escape'

# xml4docx 中間格式的共用處理: style 解析、table 跨欄跨列計算、圖片讀取。
# 由 XmlToDocxConverter 與 XmlToOdtConverter 共用。
#
# include 的 class 必須在 initialize 準備好這些 ivar:
#   @xml (Nokogiri::XML::Document)、@figures_dir、@images ({})、@warnings ([])
module Xml4docxSupport
  GIF_SIGNATURES = ['GIF87a'.b, 'GIF89a'.b].freeze
  PNG_SIGNATURE = "\x89PNG\r\n\x1a\n".b.freeze
  JPEG_SIGNATURE = "\xff\xd8".b.freeze

  IMAGE_CONTENT_TYPES = {
    'gif' => 'image/gif',
    'png' => 'image/png',
    'jpg' => 'image/jpeg',
    'jpeg' => 'image/jpeg'
  }.freeze

  # xml4docx 中間格式的 <font name> 是簡稱, 對應實際字型名稱
  # 簡稱由 lib/tasks/convert/xml4docx1.rake 產生
  FONT_NAME_MAP = {
    'cbeta' => 'CBETA Supplement',
    'sidd' => 'Siddam',
    'ranj' => 'Ranjana'
  }.freeze

  # 這些特殊字型沒有數字 glyph, 註號若套上去, 在 MS Word 會變成空白
  FONTS_WITHOUT_DIGITS = ['CBETA Supplement', 'Siddam', 'Ranjana'].freeze

  # 估算 width:auto table 欄寬用 (單位 twips)。
  # cell 左右內距各約 80 (docx 的 tblCellMar、odt 的 0.141cm), 再加估算誤差的餘裕 (約一個 12pt 字寬);
  # 估得太窄 LibreOffice 會把字擠到下一行
  TABLE_CELL_PADDING_TWIPS = 160 + 240
  # 估算欄寬時算一個字寬的字元: 中日韓、全形標點、私用區 (悉曇等特殊字型的造字); 其餘算半個字寬
  FULL_WIDTH_CHAR = /[\u2E80-\uFFFF\u{20000}-\u{3FFFF}]/

  # list 每層縮排 36pt (docx 720 twips、odt 1.27cm)
  LIST_INDENT_POINTS = 36
  # list 縮排的上限, 約為版心寬 (A4 左右各留 2.54cm, 約 451pt) 的 60%。
  # 科判的 list 可深達 35 層, 固定每層 36pt 會排到版面外
  MAX_LIST_INDENT_POINTS = 270

  private

  # --- docx / odt 共用的走訪骨架 ---
  # 兩個 converter 原本各有一份逐字相同的實作; 裡面呼叫的 paragraph_xml、table_xml、
  # row_xml 等由各 converter 自行實作, 輸出各自格式的 XML。

  def block_xml(node, list_context = nil)
    case node.name
    when 'p'
      paragraph_xml(node, list_context: list_context)
    when 'list'
      list_xml(node)
    when 'table'
      table_xml(node)
    else
      warn_once("Skipping unsupported block element <#{node.name}>.")
      ''
    end
  end

  # list 自己的 margin-left (例如 rend="m1") 跟 CSS 一樣會累加到底下各層:
  # parent_margin 是外層 list 累積下來的 point 數
  def list_xml(node, parent_margin = 0)
    level = positive_integer(node['level'], 1)
    type = node['type'].to_s.empty? ? 'bullet' : node['type'].to_s
    margin = parent_margin + (paragraph_indents_points(style_for(node))[:left] || 0)

    node.xpath('./item').each_with_index.map do |item, index|
      item_xml(item, { level: level, type: type, margin: margin }, index)
    end.join
  end

  def item_xml(item, list_context, index)
    type = list_context[:type]
    marker = list_marker(type, index)

    item.element_children.map.with_index do |child, child_index|
      case child.name
      when 'p'
        paragraph_xml(child, list_context: list_context, prefix: child_index.zero? ? marker : nil)
      when 'list'
        list_xml(child, list_context[:margin])
      when 'seg'
        synthetic = Nokogiri::XML::Node.new('p', @xml)
        synthetic.add_child(child.dup)
        paragraph_xml(synthetic, list_context: list_context, prefix: child_index.zero? ? marker : nil)
      else
        warn_once("Skipping unsupported list item element <#{child.name}>.")
        ''
      end
    end.join
  end

  def table_rows_xml(rows, table_style)
    active_spans = {}

    rows.map { |row| row_xml(row, table_style, active_spans) }.join
  end

  # 把註腳子節點切成 [:inline, nodes] 與 [:table, node] 兩種區段
  def footnote_groups(children)
    children.each_with_object([]) do |child, groups|
      if child.element? && child.name == 'table'
        groups << [:table, child]
      elsif groups.last&.first == :inline
        groups.last[1] << child
      else
        groups << [:inline, [child]]
      end
    end
  end

  # --- style ---

  def read_styles
    @xml.xpath('/document/settings/styles/style').each_with_object({}) do |style_node, styles|
      styles[style_node['name'].to_s] = parse_style(style_node.text)
    end
  end

  def style_for(node)
    merge_styles(named_style(node['rend']), parse_style(node['style']))
  end

  def named_style(name)
    return {} if name.nil? || name.empty?
    return @styles[name] if @styles.key?(name)

    name.split(/\s+/).each_with_object({}) do |part, style|
      style.merge!(@styles[part]) if @styles.key?(part)
    end
  end

  def parse_style(value)
    value.to_s.split(';').each_with_object({}) do |declaration, style|
      key, property_value = declaration.split(':', 2).map { |part| part&.strip }
      next if key.nil? || key.empty? || property_value.nil? || property_value.empty?

      style[key.downcase] = property_value
    end
  end

  def merge_styles(*styles)
    styles.compact.each_with_object({}) { |style, merged| merged.merge!(style) }
  end

  # table 的 style 寫 border:none (例如 table_tt、no-border_table) 時不畫框線
  def borderless?(style)
    %w[none 0].include?(style['border'].to_s.strip.downcase)
  end

  # table 的 style 寫 width:auto (例如 table_tt) 時依內容調整寬度, 不佔滿整頁
  def auto_width?(style)
    style['width'].to_s.strip.downcase == 'auto'
  end

  # rend 可能是多個名稱, 取第一個有定義的當段落 style
  def paragraph_style_name(node)
    rend = node['rend'].to_s.strip
    return rend if @styles.key?(rend)

    rend.split(/\s+/).find { |part| @styles.key?(part) }
  end

  # --- width:auto table 的欄寬估算 ---
  # Word 會依內容重算 autofit table 的欄寬, 但 LibreOffice 直接採用 docx 的 w:tblGrid,
  # odt 也只認絕對欄寬, 所以兩種格式都先從內容估出欄寬 (twips)。
  # 有跨欄跨列時欄位對不準, 回傳 nil 改用平均欄寬。總寬超過 max_width 時等比縮小。
  def estimated_column_widths(rows, column_count, table_style, max_width)
    cells = rows.map { |row| row.xpath('./cell').to_a }
    return nil if cells.flatten.any? { |cell| positive_integer(cell['cols'], 1) > 1 || positive_integer(cell['rows'], 1) > 1 }

    widths = Array.new(column_count, 0)
    cells.each do |row_cells|
      row_cells.each_with_index do |cell, column|
        lines = text_line_widths(cell.children, merge_styles(table_style, style_for(cell)))
        widths[column] = [widths[column], (lines.max * 1.1).ceil + TABLE_CELL_PADDING_TWIPS].max
      end
    end

    total = widths.sum
    return widths if total <= max_width

    widths.map { |width| width * max_width / total }
  end

  # 依 <lb/> 分行, 回傳每行估計寬度 (twips)
  def text_line_widths(nodes, style, lines = [0])
    font_size = font_size_points(merge_styles(@default_style, style)['font-size']) || 12

    nodes.each do |node|
      if node.text?
        lines[-1] += normalize_text(node.text).each_char.sum { |char| char.match?(FULL_WIDTH_CHAR) ? 20 : 10 } * font_size
      elsif node.element?
        case node.name
        when 'lb' then lines << 0
        when 'footnote' then lines[-1] += 20 * font_size
        when 'seg', 'font', 'p' then text_line_widths(node.children, merge_styles(style, style_for(node)), lines)
        end
      end
    end

    lines
  end

  # --- table 跨欄跨列 ---

  def table_column_count(node, rows)
    explicit = positive_integer(node['cols'], 0)
    inferred = inferred_table_column_count(rows)

    [explicit, inferred, 1].max
  end

  def inferred_table_column_count(rows)
    active_spans = {}

    rows.map do |row|
      measure_row_column_count(row, active_spans)
    end.max || 1
  end

  def measure_row_column_count(node, active_spans)
    source_cells = node.xpath('./cell').to_a
    cell_index = 0
    column = 0

    while cell_index < source_cells.length || active_span_at_or_after?(active_spans, column)
      if (span = active_spans[column])
        span[:remaining_rows] -= 1
        active_spans.delete(column) if span[:remaining_rows].zero?
        column += span[:cols]
        next
      end

      if cell_index < source_cells.length
        cell = source_cells[cell_index]
        cols = positive_integer(cell['cols'], 1)
        rows = positive_integer(cell['rows'], 1)

        active_spans[column] = { cols: cols, remaining_rows: rows - 1 } if rows > 1
        column += cols
        cell_index += 1
        next
      end

      column += 1
    end

    column
  end

  def active_span_at_or_after?(active_spans, column)
    active_spans.keys.any? { |active_column| active_column >= column }
  end

  # --- 圖片 ---

  # 讀不到的圖片也快取為 nil, 避免同一份 XML 重複讀檔
  def image_for(url)
    return @images[url] if @images.key?(url)

    @images[url] = read_image(url)
  end

  def read_image(url)
    if @figures_dir.nil?
      warn_once('figures_dir is not set; graphics are rendered as text placeholders.')
      return nil
    end

    path = File.join(@figures_dir, url)
    unless File.file?(path)
      warn_once("Missing image file: #{url}")
      return nil
    end

    data = File.binread(path)
    size = image_pixel_size(data)
    extension = File.extname(url).downcase.delete_prefix('.')
    unless size && IMAGE_CONTENT_TYPES.key?(extension)
      warn_once("Unsupported image format: #{url}")
      return nil
    end

    { data: data, width: size[0], height: size[1], extension: extension }
  end

  def image_pixel_size(data)
    if GIF_SIGNATURES.any? { |signature| data.start_with?(signature) }
      data[6, 4].unpack('v2')
    elsif data.start_with?(PNG_SIGNATURE)
      data[16, 8].unpack('N2')
    elsif data.start_with?(JPEG_SIGNATURE)
      jpeg_pixel_size(data)
    end
  end

  # 掃 JPEG 的 SOFn marker 取得尺寸
  def jpeg_pixel_size(data)
    offset = 2

    while offset < data.bytesize - 9
      break unless data.getbyte(offset) == 0xff

      marker = data.getbyte(offset + 1)
      length = data[offset + 2, 2].unpack1('n').to_i
      # SOF0..SOF15, 但不含 DHT(c4) / JPGA(c8) / DAC(cc)
      return data[offset + 5, 4].unpack('n2').reverse if (0xc0..0xcf).cover?(marker) && ![0xc4, 0xc8, 0xcc].include?(marker)

      offset += 2 + length
    end

    nil
  end

  # --- 註腳 ---

  # CBETA 的註腳錨點放在被注內容之前, 注標的字級/字型跟著後面的內容走,
  # 否則夾注小字的注標會被段落標題的大字撐大。
  # 例外: 後面的內容若是無數字 glyph 的特殊字型, 字型就不跟著走, 只跟字級
  def footnote_reference_style(node, inherited_style)
    sibling = node.next_sibling
    sibling = sibling.next_sibling while skip_before_footnote_reference?(sibling)
    return inherited_style unless sibling&.element?

    style = merge_styles(inherited_style, style_for(sibling))
    if sibling.name == 'font' && sibling['name'].present?
      style = merge_styles(style, 'font-family' => font_name_for(sibling['name']))
    end

    drop_digitless_font(style, inherited_style)
  end

  # 註腳錨點不會出現在 <font> 裡面, inherited_style 的字型一定有數字, 可以安心退回去
  def drop_digitless_font(style, inherited_style)
    return style unless FONTS_WITHOUT_DIGITS.include?(style['font-family'])

    merge_styles(style.except('font-family'), inherited_style.slice('font-family'))
  end

  # 找被注內容時跳過 comment、空白、換行, 以及連續的註腳
  def skip_before_footnote_reference?(node)
    return false if node.nil?
    return true if node.comment? || node.processing_instruction?
    return true if node.text? && normalize_text(node.text).strip.empty?

    node.element? && %w[footnote lb].include?(node.name)
  end

  # --- list ---

  # list 段落的左縮排 (point): 層級縮排、list 累積的 margin-left、段落自己的 margin-left 相加,
  # 總和不超過 MAX_LIST_INDENT_POINTS
  def list_indent_points(list_context, paragraph_margin)
    level = [list_context[:level], 1].max
    left = (level * list_level_indent_points) + list_context[:margin] + (paragraph_margin || 0)

    [left, MAX_LIST_INDENT_POINTS].min
  end

  # 層級太深時縮小每層的縮排量, 讓最深一層剛好落在上限; 同一份文件每層一致
  def list_level_indent_points
    @list_level_indent_points ||= begin
      max_level = @xml.xpath('//list/@level').map { |level| level.value.to_i }.max || 1
      [LIST_INDENT_POINTS, MAX_LIST_INDENT_POINTS / [max_level, 1].max.to_f].min
    end
  end

  def list_marker(type, index)
    case type
    when 'none'
      nil
    when 'decimal', 'number', 'ordered'
      "#{index + 1}. "
    else
      '• '
    end
  end

  # --- 其他 ---

  def normalize_text(text)
    text.gsub(/\r?\n[ \t]*/, '')
  end

  def text_at(xpath)
    @xml.at_xpath(xpath)&.text.to_s
  end

  def positive_integer(value, fallback)
    integer = value.to_i
    integer.positive? ? integer : fallback
  end

  def alignment_value(value)
    case value.to_s.downcase
    when 'center', 'centre'
      'center'
    when 'right', 'end'
      'right'
    when 'left', 'start'
      'left'
    end
  end

  def font_size_points(value)
    return nil if value.nil? || value.to_s.empty?

    points = Float(value)
    points.positive? ? points : nil
  rescue ArgumentError
    nil
  end

  # margin-left / text-indent 只會出現 Nem 或 0 (例如 1em、-1em、-0em、0), 回傳 em 數;
  # 其他單位不支援, 回傳 nil
  def em_length(value)
    match = value.to_s.strip.match(/\A(-?\d+(?:\.\d+)?)(em)?\z/)
    return nil unless match
    return nil if match[2].nil? && match[1].to_f.nonzero?

    match[1].to_f
  end

  # 段落的 em 以該段落自己的字級為準 (同 CSS), 沒指定就用 default 的字級
  def paragraph_indents_points(style)
    font_size = font_size_points(merge_styles(@default_style, style)['font-size']) || 12
    margin = em_length(style['margin-left'])
    indent = em_length(style['text-indent'])

    { left: margin && margin * font_size, first_line: indent && indent * font_size }
  end

  def bold?(value)
    %w[bold 700 800 900].include?(value.to_s.downcase)
  end

  # 回傳 6 碼大寫 hex, 不含 #
  def color_value(value)
    color = value.to_s.strip.delete_prefix('#')
    return nil unless color.match?(/\A[0-9a-fA-F]{6}\z/)

    color.upcase
  end

  def percentage_value(value)
    return nil unless value.to_s.end_with?('%')

    pct = Float(value.to_s.chomp('%'))
    pct.negative? ? nil : pct
  rescue ArgumentError
    nil
  end

  def collect_fonts
    fonts = @styles.values.filter_map { |style| style['font-family'] }
    fonts += @xml.xpath('//font[@name]').map { |node| font_name_for(node['name']) }
    fonts.uniq
  end

  def font_name_for(name)
    FONT_NAME_MAP.fetch(name, name)
  end

  def escape_xml(value)
    CGI.escapeHTML(value.to_s)
  end

  def xml_decl(body)
    %(<?xml version="1.0" encoding="UTF-8"?>\n#{body})
  end

  def warn_once(message)
    @warnings << message
  end
end
