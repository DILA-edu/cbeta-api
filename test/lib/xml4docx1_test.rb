# frozen_string_literal: true

require 'test_helper'

Rails.application.load_tasks unless defined?(XMLForDocx1)

class XMLForDocx1Test < ActiveSupport::TestCase
  test '獨立成段的夾注 list 每個 item 一段, 小括號只在頭尾' do
    # T50n2054_p0286b20
    out = convert_note(<<~XML)
      <div><note place="inline"><list rend="no-marker">
        <item>首座師雅</item>
        <item>監院會真</item>
        <item>師正</item>
      </list></note></div>
    XML

    list = Nokogiri::XML("<root>#{out}</root>").at_xpath('/root/list')
    assert_equal 'none', list['type']
    assert_equal 'inlinenote', list['rend']
    assert_equal %w[(首座師雅 監院會真 師正)], list.xpath('item/p[@rend="inlinenote_p"]').map(&:text)
  end

  test 'p 裡面的夾注 list 維持攤平, 因為 schema 不允許 p 包 list' do
    out = convert_note('<p><note place="inline"><list><item>甲</item><item>乙</item></list></note></p>')

    assert_not_includes out, '<list'
    assert_includes out, '(甲　乙)'
  end

  test '【經文資訊】的罕用字用原字並指定字型' do
    obj = converter
    obj.instance_variable_set(:@canon, 'T')
    obj.instance_variable_set(:@canon_name, '大正新脩大藏經')
    obj.instance_variable_set(:@declare_titles, { 'T2857' => '索法號義𮗿諷誦文' })
    obj.instance_variable_set(:@works, {
      'T2857' => { 'title' => '索法號義[(工*刀)/言]諷誦文', 'source_desc' => '', 'contributors' => '',
                   'juans_vol' => { 1 => [ 'T85' ] } }
    })

    out = obj.send(:write_juan_copyright, 'T2857', 1)
    assert_includes out, 'No. 2857 索法號義<font name="cbeta">𮗿</font>諷誦文'
  end

  private

  def converter
    obj = XMLForDocx1.allocate
    {
      log: File.open(File::NULL, 'w'), in_corr: [ false ], inline_note: [ false ], pre: [ false ],
      list_level: 0, div_level: 0, work: 'T2054', juan: 1, style_lb: {}, mod_notes: {}, notes: {},
      juan_styles: { 'T2054' => { 1 => Set.new } }
    }.each { |k, v| obj.instance_variable_set("@#{k}", v) }
    obj
  end

  def convert_note(xml)
    converter.send(:traverse, Nokogiri::XML(xml))
  end
end
