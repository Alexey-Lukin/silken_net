# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

# [SEC.20] Наказ пакує кампанію кожному кластеру й тримає рядки, доки не закінчить, а поруч живуть інші процеси: демон
# закриває кампанію за луною Королеви, сторож знімає залиплу, і кожна тривога просить рядок кластера по зовнішньому
# ключу. Зʼєднання тут справжні: транзакційна фікстура ділить одне на всі потоки, і чекати на чужий замок у ній нікому.
RSpec.describe "An OTA order beside the other writers of the same Queens" do
  self.use_transactional_tests = false

  let!(:organization) { create(:organization) }
  let!(:cluster) { create(:cluster, organization: organization) }
  let!(:actor) { create(:user, :admin, organization: organization) }
  let!(:older) { create(:bio_contract_firmware) }
  let!(:newer) { create(:bio_contract_firmware) }

  let(:threads) { [] }

  # Гард `rails_helper` вимагає порожньої бази на старті сюїти, а потік, що ще пише, наслідив би вже після прибирання.
  after do
    threads.each(&:join)
  ensure
    [ EwsAlert, AuditLog, GatewayTelemetryLog, HardwareKey, Gateway, BioContractFirmware, Cluster, User, Organization ]
      .each(&:delete_all)
  end

  def queen(seen: Time.current, **attrs)
    create(:gateway, cluster: cluster, last_seen_at: seen, **attrs).tap do |gateway|
      create(:gateway_telemetry_log, gateway: gateway, created_at: seen)
    end
  end

  def order!(firmware)
    Ota::DeploymentDispatcherService.call(firmware: firmware, organization: organization, actor: actor)
  end

  def elsewhere(&)
    Thread.new { ActiveRecord::Base.connection_pool.with_connection(&) }.tap { |thread| threads << thread }
  end

  # Блок біжить, доки рядки шлюзів уже переписано наказом, але ще не закомічено: коміт чекає, поки хтось не стане за ним.
  def while_the_order_is_open(firmware)
    rewritten = Concurrent::Event.new
    allow(AuditLog).to receive(:create!).and_wrap_original do |create, **row|
      rewritten.set
      connection = AuditLog.connection
      waiting = "SELECT EXISTS (SELECT 1 FROM pg_stat_activity WHERE pg_backend_pid() = ANY(pg_blocking_pids(pid)))"
      500.times { connection.uncached { connection.select_value(waiting) } ? break : sleep(0.01) }
      create.call(**row)
    end
    order = elsewhere { order!(firmware) }
    rewritten.wait(5)
    yield
  ensure
    order&.value
  end

  # Чекала б — сирена й лист запізнились би на все пакування, а сторож, що тримає рядок шлюзу, і наказ, що тримає рядок
  # кластера, стали б навхрест: Postgres обриває одного з двох.
  it "lets an alarm about a Queen of the cluster land while the campaign is still being packaged" do
    queen(seen: 10.hours.ago)
    landed = nil
    allow(Ota::PackageStore).to receive(:warm!).and_wrap_original do |pack, *args|
      landed = elsewhere { GatewayStalenessSweepWorker.new.perform }.join(5)
      pack.call(*args)
    end

    order!(newer)

    expect(landed).to be_present
    expect(EwsAlert.sole.message_key).to eq("queen_silent")
    expect(Gateway.sole).to have_attributes(state: "faulty", pending_firmware_id: newer.id)
  end

  # Друга межа того самого замка: без нього старіша версія, прочитавши кластер до коміту першої, лягла б поверх неї.
  it "makes a second order wait, and judges it by the version the first one burned" do
    gateway = queen
    second = nil

    while_the_order_is_open(newer) { second = order!(older) }

    expect(second.skipped_clusters.map(&:reason)).to eq([ "rollback" ])
    expect(gateway.reload.pending_firmware_id).to eq(newer.id)
  end

  # `updating` тут ставить лише hint нової, тож він поїхав цим самим poll-ом.
  it "makes the poll that closes the older campaign wait, and leaves the newer one standing" do
    gateway = queen(state: :active, pending_firmware_id: older.id, ota_started_at: 2.hours.ago)
    create(:hardware_key, device_uid: gateway.uid)

    while_the_order_is_open(newer) do
      Downlink::PendingQueueService.poll_reply(gateway: Gateway.find(gateway.id), query: { "fw" => older.id.to_s })
    end

    expect(gateway.reload).to have_attributes(pending_firmware_id: newer.id, state: "updating",
                                              ota_started_at: be_within(1.minute).of(Time.current))
  end

  it "makes the watchdog wait, and it finds no stuck campaign any more" do
    gateway = queen(state: :active, pending_firmware_id: older.id, ota_started_at: 30.hours.ago)

    while_the_order_is_open(newer) { GatewayStalenessSweepWorker.new.perform }

    expect(gateway.reload.pending_firmware_id).to eq(newer.id)
    expect(EwsAlert.count).to eq(0)
  end
end
