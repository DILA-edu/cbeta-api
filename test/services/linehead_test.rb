require 'test_helper'

class LineheadTest < ActiveSupport::TestCase
  test 'unified? 依季別判斷，2027.R1 起為新格式' do
    assert_not Linehead.unified?('2026R3')
    assert_not Linehead.unified?('2019Q2')
    assert Linehead.unified?('2027R1')
    assert Linehead.unified?('2027R2')
    assert Linehead.unified?('2028R1')
    assert_raises(ArgumentError) { Linehead.unified?(nil) }
  end

  test 'build: 舊格式只有經號結尾是數字才加底線' do
    r = '2026R3'
    assert_equal 'T01n0001_p0001a01', Linehead.build('T01n0001', '0001a01', release: r)
    assert_equal 'T02n0142ap0863c17', Linehead.build('T02n0142a', '0863c17', release: r)
    assert_equal 'J31nA041_p0001a01', Linehead.build('J31nA041', '0001a01', release: r)
  end

  test 'build: 新格式一律加底線' do
    r = '2027R1'
    assert_equal 'T01n0001_p0001a01', Linehead.build('T01n0001', '0001a01', release: r)
    assert_equal 'T02n0142a_p0863c17', Linehead.build('T02n0142a', '0863c17', release: r)
    assert_equal 'T15n0598A_p0001a01', Linehead.build('T15n0598A', '0001a01', release: r)
    assert_equal 'HC01n00001_p0001a01', Linehead.build('HC01n00001', '0001a01', release: r)
  end

  test 'build: T0220 分冊檔名不帶結尾字母' do
    %w[2026R3 2027R1].each do |r|
      assert_equal 'T05n0220_p0001a01', Linehead.build('T05n0220a', '0001a01', release: r)
    end
  end

  test 'build: 檔名是 nil 時回傳 nil' do
    assert_nil Linehead.build(nil, '0001a01', release: '2027R1')
  end

  test 'to_unified / to_legacy 可互轉，且可重複套用' do
    {
      'T02n0142ap0863c17' => 'T02n0142a_p0863c17',
      'T01n0001_p0001a01' => 'T01n0001_p0001a01',
      'Y01n0001_pa001a01' => 'Y01n0001_pa001a01',
      'ZW01na001_p0001a01' => 'ZW01na001_p0001a01',
      'HC01n00001_p0001a01' => 'HC01n00001_p0001a01'
    }.each do |legacy, unified|
      assert_equal unified, Linehead.to_unified(legacy)
      assert_equal unified, Linehead.to_unified(unified)
      assert_equal legacy, Linehead.to_legacy(unified)
      assert_equal legacy, Linehead.to_legacy(legacy)
    end
  end

  test '不是行首資訊格式則原樣傳回' do
    [ 'CBETA, T01, no. 1, p. 1, a1', 'T0001', '' ].each do |s|
      assert_equal s, Linehead.to_unified(s)
      assert_equal s, Linehead.to_legacy(s)
      assert_not Linehead.valid?(s)
    end
    assert_nil Linehead.to_unified(nil)
    assert_not Linehead.valid?(nil)
  end

  test 'to_stored 依季別轉成資料使用的格式' do
    %w[T02n0142ap0863c17 T02n0142a_p0863c17].each do |lh|
      assert_equal 'T02n0142ap0863c17', Linehead.to_stored(lh, release: '2026R3')
      assert_equal 'T02n0142a_p0863c17', Linehead.to_stored(lh, release: '2027R1')
    end
  end
end
