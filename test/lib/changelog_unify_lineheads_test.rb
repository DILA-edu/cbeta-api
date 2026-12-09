require 'test_helper'
require Rails.root.join('lib/tasks/quarterly/changelog').to_s

class ChangelogUnifyLineheadsTest < ActiveSupport::TestCase
  OLD_TEXT = "<juan 1>\nT02n0142ap0863c17║佛說玉耶女經\nT02n0142ap0863c18║失譯人名今附西晉錄║\n"
  NEW_TEXT = "<juan 1>\nT02n0142a_p0863c17║佛說玉耶女經\nT02n0142a_p0863c18║失譯人名今附西晉錄║\n"
  DIGIT_TEXT = "\nT02n0099_p0001a01║雜阿含經\n"

  test 'unify_lineheads 把舊格式行首資訊轉為新格式，可重複執行' do
    Dir.mktmpdir do |dir|
      a, b = write_normal(dir)

      assert_equal 1, Changelog.unify_lineheads(dir)
      assert_equal NEW_TEXT, File.read(a)
      assert_equal DIGIT_TEXT, File.read(b)
      assert_equal 0, Changelog.unify_lineheads(dir)
    end
  end

  test 'old_normal_dir: 只有 q1 舊格式、q2 新格式時才用副本' do
    assert_equal 'cbeta-normal-2026R3-unified', changelog('2026R3', '2027R1').old_normal_dir
    assert_equal 'cbeta-normal-2026R2', changelog('2026R2', '2026R3').old_normal_dir
    assert_equal 'cbeta-normal-2027R1', changelog('2027R1', '2027R2').old_normal_dir
  end

  test 'prepare_old_normal 產生新格式副本，上一季資料不改寫' do
    Dir.mktmpdir do |base|
      a, b = write_normal(File.join(base, 'cbeta-normal-2026R3'))
      stale = File.join(base, 'cbeta-normal-2026R3-unified', 'stale.txt')
      FileUtils.mkdir_p(File.dirname(stale))
      File.write(stale, 'x')

      dir = changelog('2026R3', '2027R1', base).prepare_old_normal

      assert_equal 'cbeta-normal-2026R3-unified', dir
      assert_equal OLD_TEXT, File.read(a)
      assert_equal DIGIT_TEXT, File.read(b)
      copy = File.join(base, dir, 'T', 'T02')
      assert_equal NEW_TEXT, File.read(File.join(copy, 'T02n0142a', '001.txt'))
      assert_equal DIGIT_TEXT, File.read(File.join(copy, 'T02n0099', '001.txt'))
      assert_not File.exist?(stale), '舊副本要整個重建'
    end
  end

  test 'prepare_old_normal: 不需要副本時不複製' do
    Dir.mktmpdir do |base|
      write_normal(File.join(base, 'cbeta-normal-2026R2'))

      assert_equal 'cbeta-normal-2026R2', changelog('2026R2', '2026R3', base).prepare_old_normal
      assert_equal [ 'cbeta-normal-2026R2' ], Dir.children(base)
    end
  end

  private

  def changelog(q1, q2, base = '/nonexistent')
    Changelog.new(q1:, q2:, change_log: base)
  end

  def write_normal(root)
    a = File.join(root, 'T', 'T02', 'T02n0142a', '001.txt')
    b = File.join(root, 'T', 'T02', 'T02n0099', '001.txt')
    [ a, b ].each { FileUtils.mkdir_p(File.dirname(it)) }
    File.write(a, OLD_TEXT)
    File.write(b, DIGIT_TEXT)
    [ a, b ]
  end
end
