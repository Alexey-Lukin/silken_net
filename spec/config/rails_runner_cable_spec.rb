# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"
require "open3"

# 🔴 [SEC.25] Саме через `rails runner` оператор замикає людину з живого слота, а процес завершується одразу за своїм кодом.
# Писач Solid Cable асинхронний, тож незлита черга гинула б разом із ним, і вкладка замкненого тягла б телеметрію далі.
# Процес тут справжній: у процесі сюїти писач живе довше за приклад, і втрати не видно.
RSpec.describe "bin/rails runner" do # rubocop:disable RSpec/DescribeClass
  it "hands everything it broadcast to the cable database before it exits" do
    Dir.mktmpdir do |dir|
      written = File.join(dir, "written")
      # Адаптер і його нитка справжні; підставлено лише INSERT — таблиці кабелю в тестовій базі немає.
      code = <<~RUBY
        ActionCable.server.config.cable = { "adapter" => "solid_cable" }
        SolidCable::Message.define_singleton_method(:broadcast_batch) { |batch| File.write(#{written.dump}, batch.map(&:channel).join) }
        ActionCable.server.broadcast("lock-out", {})
      RUBY

      output, status = Open3.capture2e("bin/rails", "runner", code, chdir: Rails.root.to_s)

      expect(status).to be_success, output
      expect(File.exist?(written) && File.read(written)).to eq("lock-out")
    end
  end
end
