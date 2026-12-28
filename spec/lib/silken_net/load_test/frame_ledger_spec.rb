# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"
require "tempfile"

RSpec.describe SilkenNet::LoadTest::FrameLedger do
  let(:file)   { Tempfile.new("forest_ledger") }
  let(:ledger) { described_class.new(file.path) }
  let(:tree)   { create(:tree) }
  let(:start)  { Time.utc(2026, 12, 25, 12) }

  after { file.close! }

  def frame(number = 1, **overrides)
    described_class::Frame.new(queen_uid: "SNET-Q-00000001", did: tree.did, rssi: -61, air: format("%060x", number), **overrides)
  end

  def land(frame, at:)
    create(:telemetry_log, :ccm_leaf, tree: tree, created_at: at, queen_uid: frame.queen_uid, rssi: frame.rssi,
                                      raw_record: [ frame.air ].pack("H*"))
  end

  def send_frames(*frames, at: start, acknowledged: true)
    ledger.append(frames, sent_at: at, acknowledged: acknowledged)
  end

  def verdict(now: start + 1.hour) = ledger.reconcile(now: now)

  it "зелений, коли кожен підтверджений кадр ліг, і називає найповільніший рядок" do
    send_frames(frame, frame(2))
    land(frame, at: start + 1)
    land(frame(2), at: start + 7)

    expect(verdict).to have_attributes(proven?: true, judged: 2, missing: 0, trees: 1, slowest_landing_s: 7.0)
    expect(verdict.to_s).to start_with("✅ кожен із 2 підтверджених кадрів є в базі")
  end

  it "червоний на одному незнайденому кадрі й називає його" do
    send_frames(frame, frame(2))
    land(frame, at: start + 1)

    expect(verdict).to have_attributes(proven?: false, judged: 2, missing: 1)
    expect(verdict.to_s).to include("⛔ із 2 підтверджених кадрів немає в базі 1",
                                    "⛔ немає в базі: 2026-12-25 12:00:00 SNET-Q-00000001 #{tree.did} -61 #{format('%060x', 2)}")
  end

  it "рядок з іншою силою сигналу чи без сирого кадру — не той кадр" do
    send_frames(frame)
    land(frame(rssi: -62), at: start + 1)
    create(:telemetry_log, tree: tree, created_at: start + 1, queen_uid: "SNET-Q-00000001", rssi: -61)

    expect(verdict.missing).to eq(1)
  end

  it "рядок від іншої Королеви чи іншого дерева — не той кадр" do
    send_frames(frame(queen_uid: "SNET-Q-00000002"), frame(did: create(:tree).did))
    2.times { |i| land(frame, at: start + 1 + i) }

    expect(verdict.missing).to eq(2)
  end

  it "рядок, старший за прогін, кадру не закриває" do
    send_frames(frame)
    land(frame, at: start - 1)

    expect(verdict.missing).to eq(1)
  end

  it "щойно підтверджених не судить, а називає, скільки їх" do
    send_frames(frame)
    land(frame, at: start + 1)
    send_frames(frame(2), at: start + 55.minutes)

    expect(verdict).to have_attributes(proven?: true, judged: 1, in_flight: 1)
  end

  # Приймач підтверджує батч до розпакування, а Sidekiq після відмови бази повторює його до 17,6 години.
  it "про свіжий незнайдений кадр каже, що батч ще може бути в повторах, але зеленим його не робить" do
    send_frames(frame)

    expect(verdict).to have_attributes(proven?: false, missing: 1, may_still_land: 1)
    expect(verdict(now: start + 17.hours).to_s).to include("1 з них молодші за 18 год")
    expect(verdict(now: start + 19.hours).to_s).to start_with("⛔ із 1 підтверджених кадрів немає в базі 1\n")
  end

  it "обірваного запису не склеює з наступним, але й зеленим через нього не стає" do
    File.write(file.path, "2026-12-25T11:59:00.000000Z,true,SNET-Q-00000001,SNET-00")
    send_frames(frame)
    land(frame, at: start + 1)

    expect(verdict).to have_attributes(proven?: false, judged: 1, missing: 0, torn: 1)
    expect(verdict.to_s).to start_with("⛔ кадри, що читаються, є в базі всі (1), але обірваних записів у переліку — 1")
  end

  it "рядок, обірваний посеред самого кадру, — теж обірваний, а не втрата сервера" do
    send_frames(frame)
    whole = File.read(file.path)
    File.write(file.path, whole.chomp[0..-7])
    send_frames(frame(2))
    [ frame, frame(2) ].each { |landed| land(landed, at: start + 1) }

    expect(verdict).to have_attributes(proven?: false, judged: 1, missing: 0, torn: 1)
  end

  describe "#last_counters" do
    def numbered(counter, did: tree.did) = frame(did: did, air: "#{did.delete_prefix('SNET-').downcase}00#{format('%06x', counter)}#{'ab' * 22}")

    it "пам'ятає найвищий надісланий номер кожного дерева — і непідтверджений теж" do
      other = create(:tree).did
      send_frames(numbered(70_000), numbered(5, did: other))
      send_frames(numbered(70_001), acknowledged: false)
      send_frames(numbered(3))

      expect(ledger.last_counters).to eq(tree.did => 70_001, other => 5)
    end

    it "без файла — порожньо" do
      expect(described_class.new("#{file.path}.немає").last_counters).to eq({})
    end
  end

  it "дерево, що озвалося раз, не ховається за рештою: найтихіше названо поіменно" do
    once = create(:tree)
    send_frames(frame(did: once.did))
    [ 0, 1, 2 ].each { |hour| send_frames(frame, at: start + hour.hours) }

    expect(verdict(now: start + 1.day).silences.last)
      .to eq(voice: "найтихіше дерево #{once.did}", since: start, upto: start + 2.hours)
  end

  it "порожній перелік і самі непідтверджені кадри — не доказ" do
    expect(verdict).to have_attributes(proven?: false, judged: 0, missing: 0)
    expect(verdict.to_s).to start_with("⛔ судити нічого")

    send_frames(frame, acknowledged: false)
    expect(verdict).to have_attributes(proven?: false, judged: 0, unacknowledged: 1)
  end

  # Без цього сервер, що мовчав півдня, дав би «кожен підтверджений кадр ліг» — і був би правий.
  it "показує тишу кожної Королеви — і тієї, що не повернулась до кінця прогону, — і всього лісу" do
    returned = "SNET-Q-0000000A"
    gone     = "SNET-Q-0000000B"
    [ [ returned, 0 ], [ gone, 1 ], [ returned, 12 ], [ gone, nil ], [ returned, 24 ] ].each do |queen, hour|
      sent = frame(queen_uid: queen)
      next send_frames(sent, at: start + 12.hours, acknowledged: false) if hour.nil?

      send_frames(sent, at: start + hour.hours)
      land(sent, at: start + hour.hours + 1)
    end

    report = verdict(now: start + 2.days)
    expect(report).to be_proven
    expect(report.silences).to contain_exactly(
      { voice: returned, since: start, upto: start + 12.hours },
      { voice: gone, since: start + 1.hour, upto: start + 24.hours },
      { voice: "увесь ліс", since: start + 12.hours, upto: start + 24.hours },
      { voice: "найтихіше дерево #{tree.did}", since: start + 12.hours, upto: start + 24.hours }
    )
    expect(report.to_s).to include("найдовша тиша, #{gone}: 23 hours (від 2026-12-25 13:00:00)")
  end
end
