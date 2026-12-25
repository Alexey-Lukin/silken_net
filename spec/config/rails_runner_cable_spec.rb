# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"
require "open3"

# 🔴 [SEC.25] Саме через `rails runner` оператор замикає людину з живого слота, а процес завершується одразу за своїм кодом.
# Писач Solid Cable асинхронний, тож незлита черга гинула б разом із ним, і вкладка замкненого тягла б телеметрію далі.
# Процес тут справжній: у процесі сюїти писач живе довше за приклад, і втрати не видно.
RSpec.describe "bin/rails runner" do # rubocop:disable RSpec/DescribeClass
  # Сигнал «перечитай себе» Turbo притримує на пів секунди у фоновій нитці: без нього колега й далі бачив би виконавцем
  # тривоги того, кого щойно понизили.
  it "hands over everything it broadcast, the delayed signal too, before it exits" do
    Dir.mktmpdir do |dir|
      written, delayed = %w[written delayed].map { |name| File.join(dir, name) }
      # Адаптер, нитка писача й притримування справжні; підставлено лише INSERT (таблиці кабелю в тестовій базі немає) і
      # постановку джоби.
      code = <<~RUBY
        ActionCable.server.config.cable = { "adapter" => "solid_cable" }
        SolidCable::Message.define_singleton_method(:broadcast_batch) { |batch| File.write(#{written.dump}, batch.map(&:channel).join) }
        Turbo::Streams::BroadcastStreamJob.define_singleton_method(:perform_later) { |stream, **| File.write(#{delayed.dump}, stream) }
        Turbo::StreamsChannel.broadcast_refresh_later_to("re-read")
        ActionCable.server.broadcast("lock-out", {})
      RUBY

      output, status = Open3.capture2e("bin/rails", "runner", code, chdir: Rails.root.to_s)

      expect(status).to be_success, output
      expect([ written, delayed ].map { |file| File.exist?(file) && File.read(file) }).to eq(%w[lock-out re-read])
    end
  end
end
