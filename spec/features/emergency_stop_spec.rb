# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

# [ARCH.58] «Аварійна зупинка» — фізична дія, і людина мусить бачити її долю там, де натиснула. Нижче браузера цього не
# видно: стрім і броадкаст кожен окремо здорові, а цілі для нового наказу на сторінці могло й не бути.
RSpec.describe "Аварійна зупинка у справжньому браузері", :js do
  let(:organization) { create(:organization) }
  let(:actuator) { create(:actuator, gateway: create(:gateway, cluster: create(:cluster, organization: organization))) }
  let(:password) { "emergency-stop-1" }
  let!(:forester) { create(:user, :forester, organization: organization, password: password) }

  before { sign_in_as(forester, password: password) }

  def press_stop
    click_button(I18n.t("actuators.card.emergency_stop"))
    expect(page).to have_css("#actuator_#{actuator.id} [data-command-state=issued]")
    actuator.commands.last
  end

  # Королева мовчить, наказ протух: тривоги про це не буде — для наказу оператора свідком вважається саме цей бейдж.
  it "не лишає «Видано» над наказом, що провалився" do
    visit_ok "/actuators/#{actuator.id}"
    expect(page).to have_css("turbo-cable-stream-source[connected]", visible: :all)
    command = press_stop

    command.update_columns(status: ActuatorCommand.statuses[:failed])
    ActuatorCommandWorker.broadcast_command_state_static(command)

    expect(page).to have_no_css("[data-command-state=issued]")
    expect(page).to have_css("[data-command-state=failed]", count: 2) # картка й журнал
  end

  it "зі списку кластера веде туди, де долю наказу видно" do
    visit_ok "/clusters/#{actuator.gateway.cluster_id}/actuators"

    command = press_stop

    expect(page).to have_current_path("/actuators/#{actuator.id}")
    expect(page).to have_css("tbody #command_status_frame_#{command.id}")
  end
end
