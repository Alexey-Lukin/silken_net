# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"
require "rake"

# [SEC.20 · docs/06_06 §5.8] Номер контракту на вузлі — id рядка прошивки, і вузол бере лише строго вищий за
# застосований. Відкат бази повертає послідовність назад, тож наступне завантаження дістає номер, який ліс уже
# крутить з іншим вмістом: Солдат його відкине, а звіт каже «найновіший».
RSpec.describe "keys:bump_firmware_ids" do # rubocop:disable RSpec/DescribeClass
  def run_task(margin)
    previous = Rake.application
    Rake.application = Rake::Application.new
    Rake::Task.define_task(:environment)
    load Rails.root.join("lib/tasks/keys.rake").to_s
    ENV["MARGIN"] = margin
    Rake::Task["keys:bump_firmware_ids"].invoke
  ensure
    ENV.delete("MARGIN")
    Rake.application = previous
  end

  def restore_backup_taken_at(last_id)
    BioContractFirmware.where(id: (last_id + 1)..).delete_all
    ActiveRecord::Base.connection.execute("SELECT setval('bio_contract_firmwares_id_seq', #{last_id})")
  end

  it "moves the next upload past every number the forest may already run" do
    in_backup = create(:bio_contract_firmware).id
    deployed_after_it = create(:bio_contract_firmware).id

    restore_backup_taken_at(in_backup)
    expect(create(:bio_contract_firmware).id).to eq(deployed_after_it) # вада: той самий номер удруге

    restore_backup_taken_at(in_backup)
    expect { run_task("5") }.to output(/наступна дістане #{in_backup + 7}\b/).to_stdout
    expect(create(:bio_contract_firmware).id).to eq(in_backup + 7)
  end

  # CCM-звіт несе номер за модулем 128: ширший зсув міг би лягти рівно на залишок загубленого номера.
  it "refuses a shift the node's 7-bit report could not tell apart" do
    expect { run_task("127") }.to raise_error(SystemExit).and output(/1\.\.126/).to_stderr
  end
end
