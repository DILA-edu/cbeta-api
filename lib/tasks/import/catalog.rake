namespace :import do
  desc "匯入部類目錄"
  task catalog: :environment do
    importer = ImportCatalog.new
    importer.import
  end
end

# 來源格式見 doc/catalog-format.md
#
# 匯入全部: rake import:catalog
# 只匯入某個目錄: rake import:catalog[Vol-L]
#
# input:
#   * cbeta xml p5a
#   * metadata catalog
#   * table: lines

require 'cgi'
require 'pp'

class ImportCatalog
  # 用於部分比對, 所以不加錨點。整個字串的比對請用 CBETA::WORK_ID / CBETA::CANON_ID
  WORK_REGEX = /#{CBETA::CANON}#{CBETA::WORK_PART}/ # T0001
  VOL_REGEX = /#{CBETA::CANON}\d{2,3}/ # T01

  # T0220_576
  # T0310_017..018
  JUAN_REGEX = /\A
    (#{WORK_REGEX})
    _(\d{3})
    (?:\.\.(\d{3}))?
  \z/x

  # cbeta 行首資訊, ex: T09n0262_p0056c02, T02n0142a_p0863c17 (新), T02n0142ap0863c17 (舊),
  # HC01n00001_p0001a01 (五碼經號)
  # 與 GotoService#linehead 接受的格式一致
  LINEHEAD_REGEX = /\A#{CBETA::CANON}\d{2,3}n.{5,6}p[a-z\d]\d{3}[a-z]\d+\z/

  def initialize
    @catalog_base = "https://raw.githubusercontent.com/heavenchou/cbwork-bin/refs/heads/master/cbreader2X"
    @xml_root = Rails.application.config.cbeta_xml
  end
  
  def import
    open_log
    # 包在 transaction 裡: 來源要從 GitHub 抓, 抓取失敗或中途 abort 時整個 rollback,
    # 不會留下目錄被清空或只匯入一半的狀態。
    ActiveRecord::Base.transaction do
      $stderr.puts "destroy old catalog entries"
      CatalogEntry.delete_all
      import_file("bulei/bulei.txt", "CBETA", label: "部類目錄")
      import_file("nav/advance_nav.txt", "orig", label: "原書目錄")
    end
  end
  
  private
  
  def import_file(rel_path, id, label:)
    @log.puts "<p>import_file: #{rel_path}</p>\n"
    $stderr.puts "import #{rel_path}"
    add_node(parent: "root", n: id, label:)

    @catalog = id
    @canon = nil
    @category = nil
    
    catalog_url = File.join(@catalog_base, rel_path)
    xml = read_catalog_text(catalog_url)
    @doc = Nokogiri::XML(xml)
    @level = 0
    traverse(@doc.root, id)
  end
  
  def read_catalog_text(catalog_url)
    puts "Get #{catalog_url}"
    response = Faraday.get(catalog_url)

    if response.status == 200
      bn = File.basename(catalog_url, ".*")
      dest = Rails.root.join("log", "catalog-#{bn}.txt")
      puts "write #{dest}"
      File.write(dest, response.body)
    else
      raise "Failed to fetch file: #{catalog_url}, response status: #{response.status}"
    end    

    xml = "<root>"
    @level = 0
    response.body.lines.each do |line|
      line.rstrip!
      line =~ /\A(\t*)(.*)\z/
      level = $1.size + 1
      # 缺字的 entity 換成 ●，其餘要 escape: 原本直接放進 attribute，遇到 " < & 時
      # Nokogiri 的 recover 模式會默默截斷資料
      text = CGI.escapeHTML($2.gsub(/&(CB|M)\d+;/, '●'))
      xml << close_node(level)
      prefix = "  " * level
      xml << %(\n#{prefix}<node text="#{text}">)
      @level += 1
    end
    xml << close_node(1)
    xml << "</root>"

    dest = Rails.root.join("log", "catalog-#{bn}.xml")
    puts "write #{dest}"
    File.write(dest, xml)
    xml
  end

  def add_alt(parent, alt, start)
    @log.puts "<p>add_alt, parent: #{parent}, alt: #{alt}, start: #{start}</p>"
    @log.puts "<blockquote>"
    data = { 
      parent: parent, 
      node_type: 'work', 
      n: serial_no(parent, start)
    }
    if alt.size <= 6
      work_id = alt
    else
      # 格式是 cbeta 行首資訊
      # 新舊格式都接受: T02n0142a_p0863c17 / T02n0142ap0863c17
      if alt.match(/^(#{CBETA::CANON})\d{2,3}n([A-Za-z\d]+?)_?p(\d{4}[a-z]\d\d)$/)
        work_id = $1 + $2
        lb = $3
        data[:lb] = lb
        line = Line.find_by(linehead: Linehead.to_stored(alt))
        unless line.nil?
          data[:juan_start] = line.juan 
          @log.puts "<p>juan: #{line.juan}</p>"
        end
      else
        abort "#{__LINE__} alt format error: #{alt}"
      end
    end
    data[:work] = work_id
    add_node(data)
    @log.puts "</blockquote>"
  end
  
  def add_alts(parent, alt)
    @log.puts "<p>add_alts parent: #{parent}, alt: #{alt}</p>"
    @log.puts "<blockquote>"
    alts = alt.split('+')
    i = 1
    alts.each do |a|
      add_alt(parent, a, i)
      i += 1
    end
    @log.puts "</blockquote>"
  end
  
  def add_node(data)
    @log.puts "<h3>add node, data: #{data}</h3>"
    @log.puts "<div>"
    if data.key? :label
      if data[:label].include? '(='
        unless data[:label].include? '+選錄'
          data[:node_type] = 'alt'
        end
      end
    end
    @log.puts "<p>create catalog entry, parent: #{data[:parent]}, n: #{data[:n]}</p>\n"
    @log.puts "<p>label: #{data[:label]}</p>\n" if data.key? :label
    @log.puts "<p>work: #{data[:work]}</p>\n" if data.key? :work
    begin
      CatalogEntry.create data
    rescue
      puts "Catalog Entry create error"
      puts data
      abort
    end
    @log.puts "</div>\n"
  end
    
  def add_work(parent, index, work_id, args)
    @log.puts "<h2>add work(parent: #{parent}, index: #{index}, work_id: #{work_id}</h2>"
    @log.puts "<div>"
    @log.puts "<p>args: %s</p>" % CGI.escapeHTML(args.to_s)

    if args.key? :work_object
      w = args[:work_object]
    else
      w = Work.find_by n: work_id
    end
    if w.nil?
      $stderr.puts "#{__LINE__} works table 找不到此編號：#{work_id}"
      @log.puts "<p>works table 找不到此編號：#{work_id}</p>"
      @log.puts "</div>\n"
      return
    end
    # 對照清單含有佛典本身 (例 JB214: X0615+...+JB214) 表示 CBETA 收錄其中一部分 (選錄)，
    # 視為一般佛典，不展開 (見 doc/catalog-format.md)
    alts = w.alt&.split('+')
    type = alts.nil? || alts.include?(w.n) ? 'work' : 'alt'

    data = { parent: parent }
    data[:n] = serial_no(parent, index)
    data[:sort] = index
    data[:node_type] = type
    
    if args.key? :catalog_entry
      node = args[:catalog_entry]
      if node.key? 'juan'
        juan = node['juan']
        if juan.include? '..'
          j1, j2 = juan.split '..'
          data[:juan_start] = j1.to_i
          data[:juan_end]   = j2.to_i
        else
          data[:juan_start] = juan.to_i
          data[:juan_end] = data[:juan_start]
        end
      end
      
      if node.key? 'file'
        data[:file] = node['file']
        if type == 'work'
          begin
            title = 
              if work_id.match(/^(LC|TX|Y)/)
                w.title
              else
                get_title_from_xml_file(node['file'])
              end
          rescue
            $stderr.puts "error: #{$!}"
            $stderr.puts "add_work: work_id:#{work_id}, node:#{node}"
            abort
          end
          data[:label] = "#{w.n} #{title}"
        end
      end
      if node.key? 'lb'
        data[:lb] = node['lb']
      end
    end
    
    if type == 'work'
      data[:work] = work_id
      add_node data
    else
      data[:label] = "#{w.n}(=#{w.alt}) #{w.title}"
      
      unless work_id.match(/^(LC|TX|Y)/)
        data[:label] << " (#{w.juan}卷)" unless w.juan.nil?
      end
      
      add_node data
      add_alts data[:n], w.alt
    end

    @log.puts "</div>\n"
  end  

  def get_title_from_xml_file(fn)
    if fn.match(/^(#{CBETA::CANON})(\d{2,3})n.*$/)
      canon = $1
      vol = $1 + $2
    end
    
    path = File.join(@xml_root, canon, vol, "#{fn}.xml")
    unless File.exist?(path)
      raise "檔案不存在：#{path}, import_catalog.rb, get_title_from_xml_file"
    end
    
    doc = File.open(path) { |f| Nokogiri::XML(f) }
    doc.remove_namespaces!
    node = doc.at_xpath("//title[@level='m']")
    if node.nil?
      node = doc.at_xpath("//title")
    end
    s = node.text
    s.split.last
  end

  def close_node(level)
    r = ""
    while level <= @level
      r << "</node>"
      @level -= 1
    end
    r
  end
  
  def open_log
    fn = Rails.root.join('log', 'import_catalog_log.html')
    puts "log: #{fn}"
    @log = File.open(fn, 'w')
    @log.puts %(<!DOCTYPE html>
<html lang="zh-TW">
<head>
<meta http-equiv="Content-Type" content="text/html; charset=UTF-8">
<style>
div { margin-left: 1em; }
</style>
</head>
<body>)
  end
  
  def serial_no(parent, i, node: nil)
    canon = nil

    # 原書目錄 各藏 第一層 要用 Vol-T, Vol-X 等等
    if node && @catalog == "orig" && @level < 4
      if node["text"] =~ /^(#{CBETA::CANON}) /
        canon = $1
      end
    end

    if canon
      "orig-#{canon}"
    else
      "#{parent}.%03d" % i  # 要根據編號排序，所以要補零
    end
  end
  
  def traverse(e, parent)
    @level += 1
    i = 1
    e.children.each do |c|
      next unless c.name == 'node'
      n = serial_no(parent, i, node: c)
      @category = c["text"].split[1] if parent=='CBETA'

      children_count = traverse(c, n)
      @log.puts "<p>children_count: #{children_count}</p>\n"

      if c.children.size > 0
        add_node(parent:, n:, label: c["text"], sort: i)
        i += 1
        next
      end

      case c["text"]
      when CBETA::CANON_ID
        i += handle_canon_node(parent, node: c, start: i)
      when / /
        s1, _, s2 = c["text"].partition(/ /)
        if s1.match?(/\.html?\z/)
          add_node(parent:, node_type: "html", file: s1, n:, label: s2, sort: i)
        elsif s1 =~ JUAN_REGEX
          handle_juan_node(parent, node: c, start: i)
        elsif s1.match?(LINEHEAD_REGEX)
          handle_linehead_node(parent, node: c, start: i)
        elsif s1.match?(CBETA::WORK_ID)
          # ex: T0002 七佛經1卷
          add_work(parent, i, s1, {})
        else
          raise "未知格式: #{c['text']}"
        end
        i += 1
      else
        i += handle_list(parent, node: c, start: i)
      end
    end
    @level -= 1
    i
  end

  def handle_canon_node(parent, node:, start:)
    canon = node["text"]
    i = 0
    Work.where(canon:).order(:n).each do |w|
      add_work(parent, start+i, w.n, work_object: w)
      i += 1
    end
    i
  end

  # T0220_576 T0220 (卷576) 大般若波羅蜜多經第8會那伽室利分
  # T0310_017..018 T0310 (卷17-18) 大寶積經無量壽如來會第五
  def handle_juan_node(parent, node:, start:)
    s1, _, label = node["text"].partition(/ /)

    if s1 =~ JUAN_REGEX
      work = $1
      j1 = $2.to_i
      j2 = $3 ? $3.to_i : j1 # 單卷 (T0220_576) 沒有 ..結束卷
    else
      raise "格式不符: #{node.to_xml}"
    end

    # node_type 用 'work' 的理由同 handle_linehead_node
    add_node(
      parent:,
      n: serial_no(parent, start),
      label:,
      node_type: 'work',
      work:,
      juan_start: j1,
      juan_end: j2,
      sort: start
    )
  end

  # 節點開頭是 cbeta 行首資訊, 例:
  # T09n0262_p0056c02 T0262 (卷7) 妙法蓮華經觀世音菩薩普門品
  #
  # node_type 用 'work', 與同層其他節點 (走 add_work) 一致,
  # 否則 catalog_entry API 不會輸出 work/category/creators,
  # scope_selector 也會把它當成沒有子節點的分類節點而略過。
  def handle_linehead_node(parent, node:, start:)
    linehead, _, label = node["text"].partition(/ /)

    r = GotoService.new.linehead(linehead:)
    if r.key?(:error)
      raise "#{linehead} #{r.dig(:error, :message)}"
    end

    add_node(
      parent:,
      n: serial_no(parent, start),
      label:,
      node_type: 'work',
      work: r[:work],
      file: r[:file],
      lb: r[:lb],
      juan_start: r[:juan],
      juan_end: r[:juan],
      sort: start
    )
  end

  def handle_list(parent, node:, start:)
    list = node["text"].split(",")
    i = 0
    list.each do |item|
      p1 = item
      p1, p2 = item.split("..") if item.include?("..") # 範圍
      if p1 =~ WORK_REGEX # T0262..T0277
        i += work_range(parent, p1, p2, start: start+i)
      elsif p1 =~ VOL_REGEX
        i += vol_range(parent, p1, p2, start: start+i)
      else
        raise "未知格式: #{p1}"
      end
    end
    i
  end

  def vol_range(parent, v1, v2, start:)
    i = 0
    v2 = v1 if v2.nil?

    Work.where(vol: v1..v2).order(:n).each do |w|
      add_work(parent, start+i, w.n, work_object: w)
      i += 1
    end

    i
  end

  def work_range(parent, w1, w2, start:)
    i = 0
    w2 = w1 if w2.nil?

    Work.where(n: w1..w2).order(:n).each do |w|
      add_work(parent, start+i, w.n, work_object: w)
      i += 1
    end

    i
  end
end
