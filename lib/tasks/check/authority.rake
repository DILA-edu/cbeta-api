require 'cbeta_p5a_share'

namespace :check do
  desc "檢查 Authority"
  task :authority => :environment do
    CheckAuthority.new.check
  end
end

class CheckAuthority
  def initialize(xml_root: Rails.configuration.cbeta_xml)
    @xml_root = xml_root
    @authority = AuthorityService.new
    @authority.read_catalog
    @authority.read_persons
  end

  # 有錯誤就 raise, 讓 quarterly 在檢查階段就停下來,
  # 不要等到 import:work_info 才發現 (2027R1 模擬時 G131 七部即是如此)。
  def check
    errors = missing_works + missing_contributors

    if errors.empty?
      puts "檢查 Authority 成功，無錯誤。".green
    else
      puts errors.join("\n").red
      raise "Check Authority 發現 #{errors.size} 個錯誤"
    end
  end

  # XML 有、Authority catalog 沒有的佛典; import:work_info 會因此 abort
  def missing_works
    works = Dir.glob("#{@xml_root}/**/*.xml").to_h do |f|
      basename = File.basename(f, '.xml')
      [ CBETA.get_work_id_from_file_basename(basename), f.delete_prefix("#{@xml_root}/") ]
    end

    works.except(*@authority.catalog.keys).sort.map do |work_id, path|
      "XML #{path} 的佛典 #{work_id} 在 Catalog Authority 中不存在"
    end
  end

  def missing_contributors
    errors = []
    @authority.catalog.each do |work_id, work|
      next unless work.key?('contributors')

      work['contributors'].each do |contributor|
        id = contributor['id']
        next if id.nil? || @authority.persons.key?(id)

        errors << "Catalog Authority #{work_id} contributor id #{id} 在 Person Authority 中不存在"
      end
    end
    errors
  end
end
