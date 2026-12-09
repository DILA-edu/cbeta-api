class Changelog
  # normal 版每行開頭: 行首資訊 + '║'
  LINEHEAD_AT_BOL = /^([^║\n]+)║/

  # 把 folder 底下所有 normal 版文字檔的行首資訊就地轉為新格式 (見 Linehead)。
  # 只用在副本上。可重複執行; 只改寫有變動的檔案。
  # @return [Integer] 改寫的檔案數
  def self.unify_lineheads(folder)
    abort "資料夾不存在: #{folder}" unless Dir.exist?(folder)

    count = 0
    Dir.glob(File.join(folder, '**', '*')).sort.each do |fn|
      next unless File.file?(fn)

      s = File.read(fn, encoding: 'UTF-8')
      t = s.gsub(LINEHEAD_AT_BOL) { "#{Linehead.to_unified($1)}║" }
      next if t == s

      File.write(fn, t)
      count += 1
    end
    count
  end

  def initialize(config)
    @config = config
  end

  # diff 時代表上一季 (q1) 的 normal 版資料夾名稱 (相對於 change_log)。
  #
  # 2027.R1 起行首資訊統一加底線 (T02n0142ap0863c17 => T02n0142a_p0863c17)。
  # q1 是舊格式、q2 是新格式時，改用轉成新格式的副本，
  # 否則經號結尾是英文字母的典籍，每一行都會被當成變更。
  # 上一季的資料本身不可改寫。
  def old_normal_dir
    q1 = @config[:q1]
    dir = "cbeta-normal-#{q1}"
    return dir if !Linehead.unified?(@config[:q2]) || Linehead.unified?(q1)

    "#{dir}-unified"
  end

  # 準備 old_normal_dir: 需要副本時，由上一季 normal 版重新複製並轉成新格式。
  # @return [String] old_normal_dir
  def prepare_old_normal
    dir = old_normal_dir
    src = File.join(@config[:change_log], "cbeta-normal-#{@config[:q1]}")
    dest = File.join(@config[:change_log], dir)
    return dir if src == dest

    abort "資料夾不存在: #{src}" unless Dir.exist?(src)
    FileUtils.rm_rf(dest)
    FileUtils.cp_r(src, dest)
    n = self.class.unify_lineheads(dest)
    puts "#{src} 複製到 #{dest}，行首資訊轉為新格式，改寫 #{n} 個檔案"
    dir
  end

  def get_ignore_list
    {
      ignore_all:   read_file('ignore-all'),
      ignore_puncs: read_file('ignore-puncs')
    }
  end

  private

  def read_file(type)
    fn = File.join(@config[:change_log], "#{@config[:q2]}-#{type}.txt")
    unless File.exist?(fn)
      puts "忽略清單不存在: #{fn}".red
      return []
    end

    r = Set.new
    File.foreach(fn) do |line|
      r << line.split.first
    end
    r
  end
end
