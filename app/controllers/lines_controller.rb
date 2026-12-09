class LinesController < ApplicationController  
  include ApiKeyAuthentication

  # 單次最多回傳行數。最大單卷 (B0170 第 3 卷) 約 1.65 萬行,
  # 取一整卷的請求不受影響; 防止 linehead_start..linehead_end 撈出整張表。
  MAX_LINES = 20_000

  def index
    t1 = Time.now

    result = []
    # 行首資訊新舊格式都接受 (T02n0142ap0863c17 / T02n0142a_p0863c17)，
    # 轉成資料使用的格式再查
    if params.key? :linehead
      lh = Linehead.to_stored(params[:linehead])
      before = line_count_param(:before)
      after = line_count_param(:after)
      if before # 取得前幾行
        get_previous_lines(lh, before, result)
      end
      lines = Line.where(linehead: lh)
      add_lines_to_result result, lines
      if after # 取得後幾行
        get_next_lines(lh, after, result)
      end
    elsif params.key? :linehead_start and params.key? :linehead_end
      lh_start = Linehead.to_stored(params[:linehead_start])
      lh_end = Linehead.to_stored(params[:linehead_end])
      lines = Line.where(linehead: lh_start..lh_end)
      # count 加 limit 會變成 subquery, 不必數完整個範圍
      if lines.limit(MAX_LINES + 1).count > MAX_LINES
        raise CbetaError.new(400), "linehead_start 到 linehead_end 的範圍不得超過 #{MAX_LINES} 行"
      end
      add_lines_to_result(result, lines)
    end
    result.sort! { |x,y| x[:linehead] <=> y[:linehead] }
    r = {
      num_found: result.size,
      time: Time.now - t1,
      results: result
    }
    my_render r
  end
  
  private

  # before / after 參數: 沒帶時回傳 nil。to_i 沿用舊行為 (非數字視為 0),
  # 但負數會讓 first(n) 丟 ArgumentError 變成 500, 改回 400。
  def line_count_param(key)
    return nil unless params[key]

    n = params[key].to_i
    if n.negative? || n > MAX_LINES
      raise CbetaError.new(400), "#{key} 參數必須介於 0 到 #{MAX_LINES}"
    end
    n
  end
  
  def add_lines_to_result(result, lines)
    lines.each do |line|
      data = {
        linehead: line.linehead,
        html: line.html
      }
      data[:notes] = JSON.parse(line.notes) unless line.notes.blank?
      result << data
    end
  end
  
  def get_next_lines(linehead, after, result)
    line = Line.find_by(linehead:)
    return if line.nil? # linehead 不存在: 不加前後行, 結果為空

    lines = Line.where("ser_no > ?", line.ser_no).order(:ser_no).first(after)
    add_lines_to_result result, lines
  end
  
  def get_previous_lines(linehead, before, result)
    line = Line.find_by(linehead:)
    return if line.nil? # linehead 不存在: 不加前後行, 結果為空

    lines = Line.where("ser_no < ?", line.ser_no).order(ser_no: :desc).first(before)
    add_lines_to_result result, lines
  end
end
