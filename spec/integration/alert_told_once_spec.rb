# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

# [ARCH.75] Ці писачі питають «чи вже сказано?», а тоді пишуть. Унікального індексу такий дедуп не має: вісь лежить у
# `message_params` і в кожного своя. Тож без замка другий потік, що спитав між питанням і записом першого, казав те саме
# вдруге — друга критична тривога й другий лист. Зʼєднання тут справжні: транзакційна фікстура ділить одне на всі потоки.
RSpec.describe "Two threads with the same thing to tell" do
  self.use_transactional_tests = false

  let!(:cluster) { create(:cluster) }
  let(:threads) { [] }

  before { Prosopite.pause if defined?(Prosopite) } # два писачі й очікування замка, а не один запит

  # Гард `rails_helper` вимагає порожньої бази на старті сюїти.
  after do
    Prosopite.resume if defined?(Prosopite)
    threads.each(&:join)
  ensure
    conn = ActiveRecord::Base.connection
    children = conn.select_values("SELECT inhrelid::regclass::text FROM pg_inherits")
    tables = conn.tables - children - %w[spatial_ref_sys ar_internal_metadata schema_migrations]
    conn.execute("TRUNCATE #{tables.map { conn.quote_table_name(_1) }.join(', ')} CASCADE")
  end

  # Другий писач стартує рівно між питанням і записом першого; перший пише далі, щойно другий закінчив або став за ним.
  def tell_with_a_rival(first, rival)
    started = false
    allow(EwsAlert).to receive(:create!).and_wrap_original do |create, *args, **row|
      unless started
        started = true
        thread = Thread.new { ActiveRecord::Base.connection_pool.with_connection { rival.call } }
        threads << thread
        wait_until_done_or_behind_us(thread)
      end
      create.call(*args, **row)
    end
    first.call
    threads.each(&:value)
    expect(started).to be(true) # ліхтар: перший справді дійшов до запису
  end

  def wait_until_done_or_behind_us(thread)
    connection = EwsAlert.connection
    behind = "SELECT EXISTS (SELECT 1 FROM pg_stat_activity WHERE pg_backend_pid() = ANY(pg_blocking_pids(pid)))"
    500.times do
      break unless thread.alive?
      break if connection.uncached { connection.select_value(behind) }

      sleep(0.01)
    end
  end

  it "says once that nobody can carry out a step, though two trees of the cluster burn at the same time" do
    fires = Array.new(2) { create(:ews_alert, :fire, cluster: cluster, tree: create(:tree, cluster: cluster)) }

    tell_with_a_rival(*fires.map { |fire| -> { EmergencyResponseService.call(fire) } })

    told = EwsAlert.alert_type_emergency_response_undeliverable.where(message_key: "emergency_response_no_actuator")
    expect(told.pluck(Arel.sql("message_params ->> 'device_type'")).tally.values).to all(eq(1))
    expect(told).to be_present
  end

  it "says once that a Queen lost her uplink, though she cried twice" do
    queen = create(:gateway, cluster: cluster, helium_dev_eui: "0011223344556677")
    cry = Base64.strict_encode64([ queen.uid.delete_prefix("SNET-Q-").hex, 11_800, 1, 0, 0, 9, 0, 0 ].pack("N n C C3 C C"))
    cry_out = -> { HeliumSosWorker.new.perform("0011223344556677", cry) }

    tell_with_a_rival(cry_out, cry_out)

    expect(EwsAlert.alert_type_queen_uplink_lost.count).to eq(1)
  end

  # Семплер іде кожні 15 хв найнижчою чергою: за довгої пожежі стають два й біжать разом.
  it "says once that the anchor wallet runs dry, though two samplers read it at the same time" do
    dry = -> { EwsAlert.oracle_balance_low!(network: "ethereum", signer: "anchor", balance: "0.001", threshold: "0.009") }

    tell_with_a_rival(dry, dry)

    expect(EwsAlert.where(message_key: EwsAlert::ORACLE_BALANCE_LOW_KEY).count).to eq(1)
  end

  it "says once that a Queen hears the network badly, though a late pulse is handled beside a newer one" do
    queen = create(:gateway, cluster: cluster, last_seen_at: 1.hour.ago)
    pulse = lambda do |at|
      -> { GatewayTelemetryWorker.new.perform(queen.uid, { "uptime_min" => 600, "cifo_fill" => 1, "cellular_signal_csq" => 2 }, at.utc.iso8601(6)) }
    end

    tell_with_a_rival(pulse.call(Time.current), pulse.call(2.hours.ago))

    expect(EwsAlert.where(message_key: "gateway_weak_signal").count).to eq(1)
  end
end
