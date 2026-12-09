# frozen_string_literal: true

# CBETA 行首資訊 (linehead) 的組字與格式轉換。
#
# 2026-11-26 CBETA 會議決定: 不論經號幾碼、結尾是否為英文字母，
# 經號與頁碼之間一律加底線。
#
#   舊格式 (legacy):  T01n0001_p0001a01, T02n0142ap0863c17
#   新格式 (unified): T01n0001_p0001a01, T02n0142a_p0863c17, HC01n00001_p0001a01
#
# 兩者只差在「經號結尾是英文字母」時有沒有底線。
#
# 資料 (lines table、ES chunks、HTML、change log) 依季別整批重建，
# 而同一份 code 會同時跑在 production (舊季資料) 與 staging (新季資料)，
# 所以輸出/查詢用哪一種格式，依該 slot 的資料季別 (cb.yml 的 r) 決定，
# 不能依 code 版本決定。2027.R1 起的資料使用新格式。
#
# API 參數一律兩種格式都接受，查詢前先用 to_stored 轉成資料使用的格式。
module Linehead
  # 2027.R1 起使用新格式
  UNIFIED_SINCE = [ 2027, 1 ].freeze

  # 不用 CBETA::CANON / CBETA::WORK_PART: 轉換格式只看形狀，
  # 未來新增的藏經不必等 gem 更新就能辨識。
  #   藏經 ID: 1~2 個大寫字母
  #   冊號: 2~3 碼數字
  #   經號: 可有英文字母前綴 (JA041, ZWa073)、3~5 碼數字、可有英文字母後綴 (T0142a, T0150A)
  #   頁碼: 4 碼，第 1 碼可為英文字母 (Y01n0001_pa001a01)
  FILE = /[A-Z]{1,2}\d{2,3}n[A-Za-z]?\d{3,5}[A-Za-z]?/
  LB = /[a-z\d]\d{3}[a-z]\d+/
  PATTERN = /\A(?<file>#{FILE})(?<sep>_?)p(?<lb>#{LB})\z/

  module_function

  # 該季別的資料是否使用新格式
  # @param release [String] 季號，例: "2026R3", "2027R1", "2019Q2"
  def unified?(release = current_release)
    m = release.to_s.match(/(\d{4})[QR](\d)/)
    raise ArgumentError, "無法解析季號: #{release.inspect}" if m.nil?

    ([ m[1].to_i, m[2].to_i ] <=> UNIFIED_SINCE) >= 0
  end

  def current_release
    Rails.configuration.cb.r
  end

  # 由 XML 主檔名與 lb 組出行首資訊
  # @param file_basename [String] 例: "T01n0001", "T02n0142a", "T05n0220a"
  # @param lb [String] 例: "0001a01"
  def build(file_basename, lb, release: current_release)
    return nil if file_basename.nil?

    # T0220 分冊檔名 (T05n0220a...) 的行首資訊不帶結尾字母
    file = file_basename.sub(/\A(T\d\dn0220)[a-z]\z/, '\1')
    sep = unified?(release) || file.match?(/\d\z/) ? '_' : ''
    "#{file}#{sep}p#{lb}"
  end

  # 是否為行首資訊格式 (新舊皆可)
  def valid?(linehead)
    PATTERN.match?(linehead.to_s)
  end

  # 轉為新格式; 不是行首資訊格式則原樣傳回
  def to_unified(linehead)
    m = PATTERN.match(linehead.to_s)
    return linehead if m.nil?

    "#{m[:file]}_p#{m[:lb]}"
  end

  # 轉為舊格式; 不是行首資訊格式則原樣傳回
  def to_legacy(linehead)
    m = PATTERN.match(linehead.to_s)
    return linehead if m.nil?

    sep = m[:file].match?(/\d\z/) ? '_' : ''
    "#{m[:file]}#{sep}p#{m[:lb]}"
  end

  # 轉為該季資料使用的格式，用於查詢 lines table 等
  def to_stored(linehead, release: current_release)
    unified?(release) ? to_unified(linehead) : to_legacy(linehead)
  end
end
