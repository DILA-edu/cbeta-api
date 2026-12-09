require 'my_cbeta_share'

namespace :import do  
  # 可以指定 某一部佛典
  # 例如： bundle exec rake 'import:layers[GA090n0089]'
  task :layers, [:arg1] => :environment do |_t, args|
    importer = ImportLayers.new
    importer.import args[:arg1]
  end
end

# Prerequisites:
#   * GitHub: CBETA 缺字資料, 異體字資料
#   * HTML for UI
#   * Model: JuanLine
class ImportLayers
  TERM_NOR = {
  #  '女蝸' => '女媧',
  #  '滄洲' => '滄州'
  }
  LOG = Rails.root.join('log', 'import-layers-log.htm')

  def initialize
    @layers = Rails.root.join('data-static', 'layers')
    @html_base = Rails.root.join('data', 'html')
    @out_base = Rails.root.join('data', 'html-with-layers')
    @xml_base = Rails.application.config.cbeta_xml

    FileUtils.rm_rf(@out_base)
    FileUtils.makedirs(@out_base)

    # 字位規則:依 CBETA 2025-07-24 決議,「□」「▆」視為一般文字(佔字位),
    # 與 HTML span.t 的 w 屬性(cbeta gem)一致。標點/全形空格不佔字位。
    @cs = CbetaString.new

    read_vars
    @gaijis = MyCbetaShare.get_cbeta_gaiji
  end

  def import(target_work)
    t1 = Time.now
    @target = target_work
    @count = { 'place' => 0, 'person' => 0 }
    @mismatch = 0
    @line_cache = {}
    @log = File.open(LOG, 'w')

    Dir.entries(@layers).each do |f|
      next if f.start_with? '.'
      @layer = f
      import_layer
    end

    if @mismatch == 0
      puts "成功，無差異。".colorize(:green)
      if @target.nil?
        puts "copy #{@out_base} => #{@html_base}"
        `cp -r #{@out_base}/* #{@html_base}`
      end
    else
      s = "文字不符筆數：#{@mismatch}\n"
      puts s.red
      puts "請查看 #{LOG}"
      @log.puts "<hr>\n"
      @log.puts s
    end
    
    @log.close
    puts @count
    puts ElapsedTime.label(t1)

    # 有不符就以非 0 結束，讓 quarterly runner 停在這裡，不要接著打包 HTML
    abort "import:layers 有 #{@mismatch} 筆文字不符" if @mismatch.positive?
  rescue CbetaError => e
    puts "Error code: #{e.code}"
    abort e.message
  end

  private

  def check_end(line_text, pos, row)
    # 取得該行 指定位置 前的文字
    text = line_text[0, pos]
    name = row['name']

    # 如果文字比較長，只取跟「名稱」相同長度的文字
    if text.size > name.size
      i = 0 - name.size
      text = text[i..-1]
    end

    # 比對時忽略異體字差異，所以先將異體字正規化
    name = TERM_NOR[name] if TERM_NOR.key?(name)

    if text.size < name.size
      flag = check_end_str(name, text)
    else
      flag = check_end_str(text, name)
    end

    unless flag
      @mismatch += 1
      @log_buf[:dirty] = true
      @log_buf[:text] << <<~HTML
        <hr>
        mismatch: #{@mismatch}<br>
        名稱結束處文字不符<br>
        #{@work}<br>\n
        #{row}<br>
      HTML
    end
  end

  def check_end_str(s1, s2)
    return true if s1.end_with?(s2)
    (1..s2.size).each do |i|
      next if check_var(s1[-i], s2[-i])
      return false
    end
    true
  end

  def check_start(line_text, pos, row)
    name = row['name']
    text = line_text[pos, name.size]
    name = name[0, text.size]

    name = TERM_NOR[name] if TERM_NOR.key?(name)

    @log_buf[:text] << "check_start, name: #{name}, text: #{text}<br>\n"
    if text.size < name.size
      flag = check_start_str(name, text)
    else
      flag = check_start_str(text, name)
    end
    unless flag
      @mismatch += 1
      @log_buf[:dirty] = true
      @log_buf[:text] << <<~HTML
        <hr>
        mismatch: #{@mismatch}<br>
        名稱起始處文字不符
        #{@work}<br>
        #{row}<br>
      HTML
    end
  end

  def check_start_str(s1, s2)
    return true if s1.start_with?(s2)
    (0..s2.size-1).each do |i|
      next if check_var(s1[i], s2[i])
      return false
    end
    true
  end

  # 比對用的是 CBETA XML 的行文字, 不是呼叫端累積的 HTML 文字 (_line_text 不使用)
  def check_text(_line_text, row)
    line_text = @cbeta_lines[row['lb']]
    i = row['position'].to_i
    if i > line_text.size
      @mismatch += 1
      @log_buf[:dirty] = true
      @log_buf[:text] << <<~MSG
        <hr>
        位置超出文字範圍<br>
        #{row}
      MSG
    end

    case row['type']
    when 'start'
      check_start(line_text, i-1, row)
    when 'end'
      check_end(line_text, i, row)
    else
      @mismatch += 1
      @log_buf[:dirty] = true
      @log_buf[:text] << <<~MSG
        <hr>
        mismatch: #{@mismatch}
        未知的 type: #{row['type']}
        key: #{row['key']}
      MSG
    end
  end

  # 「□」(U+25A1)「▆」(U+2586) 表示原書此處應有字但缺字或難以辨識,
  # 校對名稱與內文時視為 wildcard,可匹配任何字元。
  UNCLEAR_CHARS = ['□', '▆'].freeze

  def check_var(c1, c2)
    return true if c1 == c2
    return true if UNCLEAR_CHARS.include?(c1) || UNCLEAR_CHARS.include?(c2)
    return false unless @vars.key?(c1)
    vars = @vars[c1].gsub(/CB\d+/) do
      CBETA.pua($&)
    end
    vars.include?(c2)
  end

  def import_canon(parent_folder)
    puts "canon: #{@canon}"
    folder = File.join(parent_folder, @canon)
    Dir.entries(folder).sort.each do |f|
      next if f.start_with? '.'
      @vol = f
      path = File.join(folder, f)
      import_vol(path)
    end
  end

  def import_file(fn)
    @basename = File.basename(fn, '.csv')
    unless @target.nil?
      return unless @basename == @target
    end
    
    puts @basename
    read_cbeta_lines
    @current_juan = nil
    @html_doc = nil
    @html_fn = nil
    old_lb = nil
    puts "import file: #{fn}"
    CSV.foreach(fn, headers: true) do |row|
      next if row['lb'].start_with? 'f'

      begin
        # 同一行常有多筆 (例 GA010n0009: 21919 筆只有 4610 個行號)，查過的不再查
        line = (@line_cache[[@vol, row['lb']]] ||= Line.find_by_vol_lb(@vol, row['lb']))
        work = line.work
        juan = line.juan
      rescue => e
        puts '-' * 10
        puts e.message
        puts @basename
        abort row.to_s
      end

      unless juan == @current_juan
        save_html unless @current_juan.nil?
        fn = "%03d.html" % juan
        @html_fn = File.join(@html_base, @canon, work, fn)
        @html_out = File.join(@out_base, @canon, work, fn)
        abort "error #{__LINE__} 檔案不存在: #{@html_fn}" unless File.exist?(@html_fn)
        puts "read html file: #{@html_fn}"
        @html_doc = File.open(@html_fn) { |f| Nokogiri::HTML(f) }
        index_html_doc
        lb = @html_doc.at_xpath("//span[@class='lb']")
        # 由行首資訊取 XML 主檔名; 不能用 split('_'): 舊格式 T02n0142ap0863c17 沒有底線
        m = Linehead::PATTERN.match(lb['id'])
        abort "error #{__LINE__} 行首資訊格式錯誤: #{lb['id']}" if m.nil?
        @work = m[:file]
        @current_juan = juan
      end
      unless row['lb'] == old_lb
        old_lb = row['lb']
      end

      import_row(row)
    end
    save_html
  end

  def import_layer
    puts "layer: #{@layer}"
    folder = File.join(@layers, @layer)
    Dir.entries(folder).each do |f|
      next if f.start_with? '.'
      @canon = f
      import_canon(folder)
    end
  end

  def import_row(row)
    @row = row

    lb   = row['lb']
    type = row['type']
    tag  = row['tag']

    if type == 'start'
      @count[tag] += 1
      i = @count[tag]
      if (i % 100) == 0
        print "#{tag}: #{i}"        
        if @mismatch > 0
          puts ", mismatch: #{@mismatch}"
        else
          puts
        end
      end
    end

    @anchor = %(<a id="#{tag}_#{type}_#{@count[tag]}" class="#{tag}_#{type}" data-key="#{row['key']}"/>)
    @layer_pos = row['position'].to_i
    @line_text = ''
    id = Linehead.build(@work, lb)

    start_lb, first_t = @lb_index[id]
    if start_lb.nil?
      @mismatch += 1
      @log.puts "<hr>\n"
      @log.puts "mismatch: #{@mismatch}<br>\n"
      @log.puts "#{@work}<br>\n"
      @log.puts "[Line: #{__LINE__}] HTML 檔裡找不到 #{id}<br>"
      return
    end

    @log_buf = { dirty: false, text: '' }
    @log_buf[:text] << "<p>找到行號: #{start_lb}</p>"
    # 等同 start_lb.xpath("./following::span[@class='t']")，但不必每列都撈出整份文件之後的節點
    (first_t...@t_nodes.size).each do |i|
      node = @t_nodes[i]
      if node['l'] > lb
        puts '-' * 20
        puts "發生錯誤, id: #{id}, 程式行號: #{__LINE__}".red
        puts %(lb: #{lb}, <span class="t" l="#{node['l']}">)
        puts row.to_s # rubocop:disable Lint/RedundantStringCoercion -- CSV::Row 有 to_ary, 少了 to_s 會逐欄拆行
        abort
      end
      @html_pos = node['w'].to_i - 1
      break if import_row_traverse(node)
    end

    @log.puts @log_buf[:text] if @log_buf[:dirty]
  end

  # 每份 HTML 載入時建一次索引，取代每列都做的全文件 XPath:
  #   @lb_index: lb 的 id => [span.lb 節點, 它之後第一個 span.t 在 @t_nodes 的位置]
  #             同一 id 取文件中的第一個 (同 at_xpath)
  #   @t_nodes:  依文件順序排列的 span.t
  # 處理過程只會在 span.t 裡插入 anchor、替換文字節點，不會新增或移除
  # span.lb / span.t，所以索引在整份文件處理期間都有效。
  def index_html_doc
    @lb_index = {}
    @t_nodes = []
    pending = []
    @html_doc.xpath("//span[@class='lb' or @class='t']").each do |node|
      if node['class'] == 't'
        pending.each { |id| @lb_index[id][1] = @t_nodes.size }
        pending.clear
        @t_nodes << node
      elsif !@lb_index.key?(node['id'])
        @lb_index[node['id']] = [node, nil]
        pending << node['id']
      end
    end
    pending.each { |id| @lb_index[id][1] = @t_nodes.size }
  end

  def import_row_traverse(node)
    @log_buf[:text] << "import_row_traverse, l: #{node['l']}, w: #{node['w']}\n"
    @log_buf[:text] << "<blockquote>\n"
    r = false
    node.children.each do |c| 
      next '' if c.comment?

      @log_buf[:text] << "layer_pos: #{@layer_pos}, html_pos: #{@html_pos}<br>\n"
      if @row['type'] == 'start' and @html_pos > @layer_pos
        check_text(@line_text, @row)
        c.add_previous_sibling(@anchor)
        r = true
        break
      end

      if c.name == 'a'
        next if %w[person_start person_end place_start place_end].include?(c['class'])
      end

      if c.name == 'span'
        next if %w[pc person_start person_end place_start place_end].include?(c['class'])
      end

      if c.name == 'a' and c['class'] == 'gaijiAnchor'
        if import_row_gaiji(c)
          r = true
          break
        else
          next
        end
      end

      if c.text?
        if import_row_text(c)
          r = true
          break
        end
      else
        if import_row_traverse(c)
          r = true
          break
        end
      end
    end
    @log_buf[:text] << "</blockquote>\n"
    r
  end

  def import_row_gaiji(e)
    # 一個 gaijiAnchor(缺字)在字位系統裡只佔一個字位，與其顯示字串長度無關。
    # 早期版本以 text.size 計長度，顯示為組字式(多字元)或空字元的缺字會造成字位偏移。
    if @html_pos + 1 < @layer_pos
      @html_pos += 1
      @line_text << e.text
      return false
    end

    @html_pos += 1
    check_text(@line_text, @row)
    if @row['type'] == 'start'
      e.add_previous_sibling(@anchor)
    else
      e.add_next_sibling(@anchor)
    end
    true
  end

  def import_row_text(e)
    text = e.text
    @log_buf[:text] << "import_row_text, text: #{text}<br>\n"

    # 本 span 起始字位若已超過目標字位，表示資料異常
    if @html_pos >= @layer_pos
      puts "[#{__LINE__}] html_pos 已超過 layer_pos"
      puts @basename
      puts @row.to_s # rubocop:disable Lint/RedundantStringCoercion -- CSV::Row 有 to_ary, 少了 to_s 會逐欄拆行
      abort
    end

    # 逐字元計算字位：標點與全形空格不佔字位(依 CbetaString),
    # 「□」「▆」「○」等則視為一般文字佔字位，與 span 的 w 屬性一致。
    # 找到對應 @layer_pos 的字元後，start 標記插在該字之前、end 插在該字之後。
    pos = @html_pos
    split = nil
    text.each_char.with_index do |ch, idx|
      next if @cs.punc?(ch)
      pos += 1
      if pos == @layer_pos
        split = (@row['type'] == 'end') ? idx + 1 : idx
        break
      end
    end

    # @layer_pos 不在此 text node，累積文字後往下一個 node 繼續
    if split.nil?
      @html_pos = pos
      @line_text << text
      return false
    end

    s = text[0, split]
    @line_text << s
    check_text(@line_text, @row)
    s << @anchor
    s << text[split..-1] if text.size > split
    e.add_previous_sibling(s)
    e.remove
    true
  end

  def import_vol(folder)
    puts "vol: #{@vol}"
    Dir.entries(folder).sort.each do |f|
      next if f.start_with? '.'
      fn = File.join(folder, f)
      import_file(fn)
    end
  end

  def lb2linehead(lb)
    @basename + '_p' + lb
  end

  def read_cbeta_lines
    fn = File.join(@xml_base, @canon, @vol, "#{@basename}.xml")
    puts "read #{fn}"
    raw = CbetaLineReader.new(@gaijis).read(fn)
    # raw 行文字保留標點,這裡才依 CbetaString 剝除標點得到字位用文字。
    @cbeta_lines = raw.transform_values { |s| @cs.remove_puncs(s) }
  end

  def read_vars
    fn = File.join(Rails.configuration.cbeta_data, 'variants', 'vars-for-cbdata.json')
    @vars = JSON.parse(File.read(fn))

    fn = Rails.root.join('lib/tasks/layers-ignore.txt')
    File.foreach(fn) do |line|
      line.chomp!
      line.split(",").each do |t|
        if @vars.key?(t)
          @vars[t] << ",#{line}"
        else
          @vars[t] = line
        end
      end
    end
  end

  def save_html
    puts "write file #{@html_out}"
    FileUtils.makedirs(File.dirname(@html_out))
    File.write(@html_out, @html_doc.to_html)
  end
end
