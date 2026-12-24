# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

# 🔴 [INF.22] Слухач Solid Cable — єдине, що несе живі оновлення на відкриті екрани. Вичерпавши
# спроби, його нитка завершується без рядка в журналі, сокети лишаються «connected», а новий
# слухач не народжується до перезапуску процесу. Судить сам розбір гема: ціле число він читає як
# спроби БЕЗ пауз, тож бюджет — це сума пауз, а не їх кількість.
RSpec.describe "config/cable.yml (production)" do # rubocop:disable RSpec/DescribeClass
  let(:pauses) do
    SolidCable::Configuration.new(**Rails.application.config_for(:cable, env: "production")).reconnect_attempts
  end

  it "keeps the listener reconnecting through a day-long database outage" do
    expect(pauses.sum).to be >= 1.day
  end

  it "brings live updates back within seconds of the database" do
    expect(pauses.max).to be_between(1, 10)
  end
end
