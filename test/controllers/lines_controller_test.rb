require 'test_helper'

class LinesControllerTest < ActionController::TestCase
  test 'linehead 不存在又帶 before/after 時回空結果, 不回 500' do
    get :index, params: { linehead: 'T01n0001_p9999a99', before: 0, after: 2 }

    assert_response :success
    assert_equal 0, response.parsed_body['num_found']
  end

  test 'linehead 存在時 after 會帶出後續行' do
    get :index, params: { linehead: 'T01n0001_p0001a01', before: 0, after: 1 }

    assert_response :success
    assert_equal %w[T01n0001_p0001a01 T01n0001_p0001a02],
                 response.parsed_body['results'].map { it['linehead'] }
  end

  test '經號結尾是英文字母: 新舊格式的 linehead 都查得到 (舊格式資料)' do
    with_cb_release('2026R3') do
      %w[T02n0142ap0863c17 T02n0142a_p0863c17].each do |lh|
        get :index, params: { linehead: lh, after: 1 }

        assert_equal %w[T02n0142ap0863c17 T02n0142ap0863c18],
                     response.parsed_body['results'].map { it['linehead'] }, lh
      end

      get :index, params: { linehead_start: 'T02n0142a_p0863c17', linehead_end: 'T02n0142ap0863c18' }
      assert_equal 2, response.parsed_body['num_found']
    end
  end

  test '經號結尾是英文字母: 新舊格式的 linehead 都查得到 (新格式資料)' do
    Line.find_each { it.update_columns(linehead: Linehead.to_unified(it.linehead)) }

    with_cb_release('2027R1') do
      %w[T02n0142ap0863c17 T02n0142a_p0863c17].each do |lh|
        get :index, params: { linehead: lh, before: 1 }

        assert_equal %w[T02n0142a_p0863c17 T09n0262_p0056c02],
                     response.parsed_body['results'].map { it['linehead'] }.sort, lh
      end

      get :index, params: { linehead_start: 'T02n0142ap0863c17', linehead_end: 'T02n0142a_p0863c18' }
      assert_equal 2, response.parsed_body['num_found']
    end
  end
end
