ENV['RAILS_ENV'] ||= 'test'
require File.expand_path('../../config/environment', __FILE__)
require 'rails/test_help'

class ActiveSupport::TestCase
  # test 環境使用獨立的 db/test.sqlite3 與 fixtures,不碰真實的 CBETA 資料。
  # 針對真實資料/線上 API 的測試放在 test_remote/ (rake remote:test)。
  fixtures :all

  # 暫時改變資料季別 (cb.yml 的 r)。行首資訊格式依季別而定，見 Linehead。
  def with_cb_release(release)
    cb = Rails.configuration.cb
    original = cb[:r]
    cb[:r] = release
    yield
  ensure
    cb[:r] = original
  end
end
