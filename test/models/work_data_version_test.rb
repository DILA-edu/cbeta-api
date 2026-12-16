require 'test_helper'

class WorkDataVersionTest < ActiveSupport::TestCase
  def with_release(release)
    old = Rails.configuration.cb.r
    Rails.configuration.cb.r = release
    yield
  ensure
    Rails.configuration.cb.r = old
  end

  test '季號加上點號' do
    with_release('2026R3') { assert_equal '2026.R3', Work.data_version }
    with_release('2019Q2') { assert_equal '2019.Q2', Work.data_version }
  end

  test '無法辨識的季號原樣輸出' do
    with_release('2027.R1') { assert_equal '2027.R1', Work.data_version }
  end
end
