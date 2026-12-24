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

  def close_queen_alerts = EwsAlert.unresolved.alert_type_queen_offline.find_each { |alert| alert.resolve!(user: forester) }

  def silent_week(living, close_every_evening:)
    Array.new(7) do
      day { living.each { |gateway, trees| flush(gateway, trees) } }.tap { close_queen_alerts if close_every_evening }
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

  # Кластер довго не чув ніхто, а тоді озвалась Королева. Перший флаш несе 50 записів із 200, тож решта дерев діставала
  # повістки одним проходом — за час, коли слухати їх не було кому.
  describe "глухий кластер знову чути" do
    let(:summons) { EwsAlert.alert_type_field_audit }

    # Королеви замовкли разом, тривоги про них людина закрила за дві години, і минула ще доба з лишком.
    def fall_silent_and_close(queens)
      fleet(queens).tap do
        time_passes(80.minutes)
        GatewayStalenessSweepWorker.new.perform
        time_passes(40.minutes)
        close_queen_alerts
        2.times { day { nil } }
      end
    end

    { "флашем" => 50, "самим пульсом" => 0 }.each do |first_word, trees_in_it|
      it "на місці замовклої Королеви озвалась інша — #{first_word}" do
        ((_dead, (stolen, *living)),) = fall_silent_and_close(1)
        heir = create(:gateway, cluster: cluster, last_seen_at: nil)

        flush(heir, living.first(trees_in_it))
        TreeStalenessSweepWorker.new.perform
        expect(summons.count).to eq(0)

        # Сторож не осліп: за поріг від першого слова наступниці питає про вкрадене.
        day(step: 1.hour) { flush(heir, living) }
        expect(summons.sole.tree_id).to eq(stolen)
      end
    end

    # Мітку живості переведена здобула деінде: тут її ще не чув ніхто, тож до першого її слова кластер глухий.
    { "щойно" => 1.minute, "вчора" => 1.day }.each do |heard_there, ago|
      it "на місце замовклої перевели Королеву, яку інший кластер чув #{heard_there}" do
        ((_dead, living),) = fall_silent_and_close(1)
        heir = create(:gateway, last_seen_at: ago.ago)
        heir.update!(cluster: cluster)

        TreeStalenessSweepWorker.new.perform
        expect(summons.count).to eq(0)

        flush(heir, living.first(50))
        TreeStalenessSweepWorker.new.perform
        expect(summons.count).to eq(0)
      end
    end

    it "лежав увесь стек, і мовчанку свіп помітив уже на старті" do
      ((gateway, (stolen, *living)),) = fleet(1)
      time_passes(30.hours)
      GatewayStalenessSweepWorker.new.perform

      flush(gateway, living.first(50))
      TreeStalenessSweepWorker.new.perform
      expect(summons.count).to eq(0)

      day(step: 1.hour) { flush(gateway, living) }
      expect(summons.sole.tree_id).to eq(stolen)
    end

    # Голос першої кінчає глухоту кластера, але не мовчанку другої: її дерев та не чує.
    it "дві Королеви повернулись нарізно, з різницею мало не в поріг" do
      (first, her_trees), (second, trees_of_second) = fall_silent_and_close(2)
      day(step: 1.hour) { |hour| flush(first, her_trees) if hour.positive? }

      3.times do
        flush(first, her_trees)
        flush(second, trees_of_second.first(50))
        TreeStalenessSweepWorker.new.perform
        time_passes(1.hour)
      end

      expect(summons.count).to eq(0)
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
