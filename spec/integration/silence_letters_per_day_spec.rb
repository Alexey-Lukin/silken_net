# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

# Скільки листів дає мовчанка: кожна критична тривога — один лист на `billing_email`. Обидва сторожі разом, бо шторми
# народжувались саме між ними: поодинці кожен був правий. Кластер — 200 дерев; за двох Королев — порівну, і свої дерева
# кожна чує сама.
RSpec.describe "Листи про мовчанку за добами", type: :worker do
  include FleetClock

  let(:cluster) { create(:cluster) }
  let(:forester) { create(:user, :forester) }

  # [Королева, id її дерев] — почуто щойно.
  def fleet(queens)
    # Взірець стоїть в іншому кластері й ніколи не виходив в ефір, тож у лік не йде.
    template = create(:tree, last_seen_at: nil).attributes.except("id", "created_at", "updated_at").merge("cluster_id" => cluster.id)
    Array.new(queens) do |queen|
      dids = Array.new(200 / queens) { |index| format("SNET-%08X", (queen * 1000) + index + 1) }
      rows = Tree.insert_all(dids.map { |did| template.merge("did" => did, "last_seen_at" => Time.current) }, returning: :id)
      [ create(:gateway, cluster: cluster, state: :active, last_seen_at: Time.current), rows.pluck("id") ]
    end
  end

  # Флаш приносить до 50 записів CIFO.
  def flush(gateway, tree_ids)
    gateway.reload.heard!
    Tree.where(id: tree_ids).update_all(last_seen_at: Time.current)
  end

  def letters = EwsAlert.where(severity: :critical).count

  # Доба кроками; блок — що сталось на кроці, за ним обидва свіпи. Грубий крок лише відкладає лист, не додає й не губить.
  def day(step: 6.hours)
    before = letters
    (1.day / step).to_i.times do |index|
      time_passes(step)
      yield index
      GatewayStalenessSweepWorker.new.perform
      TreeStalenessSweepWorker.new.perform
    end
    letters - before
  end

  def silent_week(living, close_every_evening:)
    Array.new(7) do
      day { living.each { |gateway, trees| flush(gateway, trees) } }.tap do
        next unless close_every_evening

        EwsAlert.unresolved.alert_type_queen_offline.find_each { |alert| alert.resolve!(user: forester) }
      end
    end
  end

  # Історія → { Королев => листи за добами }.
  {
    "мовчить тиждень, тривогу ніхто не закриває" => { 1 => [ 1, 0, 0, 0, 0, 0, 0 ], 2 => [ 1, 0, 0, 0, 0, 0, 0 ] },
    # Щодоби — нагадування. За двох: сто дерев, яких чула лише вона, за добу після закриття питають про себе — раз.
    "мовчить тиждень, тривогу щовечора закривають" => { 1 => [ 1, 1, 1, 1, 1, 1, 1 ], 2 => [ 1, 101, 1, 1, 1, 1, 1 ] }
  }.each do |story, expected|
    expected.each do |queens, per_day|
      it "#{story} (Королев: #{queens})" do
        _silent, *living = fleet(queens)

        expect(silent_week(living, close_every_evening: story.include?("щовечора"))).to eq(per_day)
      end
    end
  end

  { 1 => 0, 2 => 0 }.each do |queens, per_day|
    it "повернулась після тижня із закритими тривогами (Королев: #{queens})" do
      (gateway, trees), *living = fleet(queens)
      silent_week(living, close_every_evening: true)

      returned = day(step: 2.hours) do |step|
        flush(gateway, trees.each_slice(50).to_a[step] || trees)
        living.each { |queen, her_trees| flush(queen, her_trees) }
      end

      expect(returned).to eq(per_day)
    end
  end

  # Кожен обрив, довший за вікно живості, — власна тривога: затримки на мерехтіння немає.
  { 1 => 12, 2 => 12 }.each do |queens, per_day|
    it "губить кожен другий годинний флаш (Королев: #{queens})" do
      (gateway, trees), *living = fleet(queens)

      flickering = day(step: 1.hour) do |hour|
        living.each { |queen, her_trees| flush(queen, her_trees) }
        if hour.odd? # дві години від минулого флашу: свіп устигає раніше за наступний
          GatewayStalenessSweepWorker.new.perform
          flush(gateway, trees)
        end
      end

      expect(flickering).to eq(per_day)
    end
  end

  { 1 => 0, 2 => 0 }.each do |queens, expected|
    it "база лежала годину, а батчі чекали в повторах (Королев: #{queens})" do
      queens_and_trees = fleet(queens)
      time_passes(2.hours) # останній записаний флаш — за годину до відмови
      queens_and_trees.each do |gateway, _trees|
        Sidekiq::RetrySet.new.schedule(4.minutes.from_now, {
          "class" => "UnpackTelemetryWorker", "jid" => SecureRandom.hex(12), "error_class" => "ActiveRecord::ConnectionNotEstablished",
          "args" => [ "AAAA", "10.0.0.1", gateway.uid, 50.minutes.ago.iso8601(6) ]
        })
      end

      GatewayStalenessSweepWorker.new.perform
      TreeStalenessSweepWorker.new.perform
      Sidekiq::RetrySet.new.clear
      queens_and_trees.each { |gateway, trees| flush(gateway, trees) }

      expect(letters + day { queens_and_trees.each { |gateway, trees| flush(gateway, trees) } }).to eq(expected)
    ensure
      Sidekiq::RetrySet.new.clear
    end
  end
end
