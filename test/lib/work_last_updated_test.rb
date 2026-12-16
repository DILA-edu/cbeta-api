require 'test_helper'

Rails.application.load_tasks unless defined?(WorkLastUpdated)

# works.last_updated: 所屬 XML 最後 commit 日期, 跨冊取最晚的
class WorkLastUpdatedTest < ActiveSupport::TestCase
  setup do
    @root = Dir.mktmpdir
    git(%w[init -q -b main])
    git(%w[config user.email t@example.com])
    git(%w[config user.name t])
  end

  teardown { FileUtils.rm_rf(@root) }

  def git(args, date: nil)
    env = date ? { 'GIT_AUTHOR_DATE' => date, 'GIT_COMMITTER_DATE' => date } : {}
    out, status = Open3.capture2e(env, 'git', '-C', @root, *args)
    assert status.success?, out
  end

  def commit(files, date)
    files.each do |f|
      path = File.join(@root, f)
      FileUtils.mkdir_p(File.dirname(path))
      File.write(path, date)
    end
    git(%w[add -A])
    git([ 'commit', '-q', '-m', date ], date:)
  end

  test '跨冊取最晚的日期, 不在 git 裡的檔案略過' do
    commit(%w[T/T05/T05n0220a.xml T/T06/T06n0220b.xml], '2026-01-01T10:00:00+08:00')
    commit(%w[T/T06/T06n0220b.xml], '2026-03-01T10:00:00+08:00')
    File.write(File.join(@root, 'T/T05/T05n0220z.xml'), 'untracked')

    w = WorkLastUpdated.new(@root)
    paths = %w[T/T05/T05n0220a.xml T/T06/T06n0220b.xml T/T05/T05n0220z.xml].map { File.join(@root, it) }
    capture_io { assert_equal Date.new(2026, 3, 1), w.for_files(paths) }
  end

  test 'backfill 依 XmlFile 更新 works, 沒有 XML 的佛典清成 nil' do
    commit(%w[T/T01/T01n0001.xml], '2026-02-03T10:00:00+08:00')
    XmlFile.delete_all
    XmlFile.create!(work: 'T0001', vol: 'T01', file: 'T01n0001')
    Work.where(n: 'T0262').update_all(last_updated: Date.new(2000, 1, 1))

    capture_io { WorkLastUpdated.new(@root).backfill }

    assert_equal Date.new(2026, 2, 3), Work.find_by!(n: 'T0001').last_updated
    assert_nil Work.find_by!(n: 'T0262').last_updated
  end
end
