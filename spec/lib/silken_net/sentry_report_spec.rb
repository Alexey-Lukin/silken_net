# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"
require "sentry/test_helper"

# [INF.17] Подію ловить тестовий ТРАНСПОРТ, а не стаб виклику: стаб був би зелений і на формі, яку Sentry відкидає
# ще до відправки, — так і жила діра.
RSpec.describe SilkenNet::SentryReport do
  include Sentry::TestHelper

  before { setup_sentry_test }
  after { teardown_sentry_test }

  # Чому клієнта вертають руками — `coap_gate_spec`, той самий блок.
  around do |example|
    client = Sentry.get_current_client
    example.run
    Sentry.get_main_hub.bind_client(client)
  end

  # Генерований, а не літерал: подія несе рядки коду навколо кадрів стека.
  let(:password) { SecureRandom.hex(8) }

  def lost_database
    raise PG::ConnectionBad, "server closed the connection unexpectedly"
  rescue PG::ConnectionBad
    begin
      raise ActiveRecord::ConnectionFailed, "postgres://silken:#{password}@10.0.0.3/silken_net"
    rescue ActiveRecord::ConnectionFailed => e
      e
    end
  end

  it "reaches a human even when the cause is on the exclusion list — by class, without the text" do
    Sentry.capture_exception(lost_database)
    expect(sentry_events).to be_empty # ліхтар: голий виклик справді мовчить

    described_class.capture(lost_database, extra: { did: "SNET-1" })

    expect(sentry_events.sole.message).to eq("ActiveRecord::ConnectionFailed")
    expect(sentry_events.sole.extra).to eq(did: "SNET-1")
    expect(sentry_events.sole.to_h.to_s).not_to include(password)
  end

  # Без DSN (dev, test) SDK не ініціалізовано: звіт мовчить, а не валить того, хто проковтнув помилку.
  it "stays silent where Sentry is not configured at all" do
    allow(Sentry).to receive(:configuration).and_return(nil)

    expect { described_class.capture(RuntimeError.new("битий кадр")) }.not_to raise_error

    allow(Sentry).to receive(:configuration).and_call_original # прибирання тестового транспорту питає її саме
  end

  it "leaves every other error an exception with its own stack" do
    described_class.capture(RuntimeError.new("битий кадр"))

    expect(extract_sentry_exceptions(sentry_events.sole).map(&:type)).to eq([ "RuntimeError" ])
  end

  # Місця, куди та сама помилка приходить із кожним запитом (500) чи пакетом (броадкаст).
  describe ".capture_once" do
    before { described_class::REPORTED_AT.clear }

    def error_from(place, message = "збій")
      RuntimeError.new(message).tap { |e| e.set_backtrace([ "/gems/pg/lib/pg.rb:1:in 'connect'", "#{Rails.root}/#{place}:in 'x'" ]) }
    end

    it "says the same thing from the same line of our code once an hour" do
      3.times { described_class.capture_once(error_from("app/a.rb:1")) }
      expect(sentry_events.size).to eq(1)

      travel_to((described_class::REPEAT_INTERVAL + 1.second).from_now) { described_class.capture_once(error_from("app/a.rb:1")) }
      expect(sentry_events.size).to eq(2)
    end

    # Перший кадр у всіх таких помилок спільний — рядок гема, тож судити за ним означало б ховати другу ваду за першою.
    it "lets another line of our code, or another class, speak at once" do
      described_class.capture_once(error_from("app/a.rb:1"))
      described_class.capture_once(error_from("app/b.rb:9"))
      described_class.capture_once(ArgumentError.new("збій").tap { |e| e.set_backtrace(error_from("app/a.rb:1").backtrace) })

      expect(sentry_events.size).to eq(3)
    end

    # Нитка гема (писач Solid Cable, пул Solid Cache) нашого рядка в стеку не має.
    it "tells the faults of gem threads apart, though none of them has a line of ours" do
      cable, cache = %w[solid_cable/message.rb:9 solid_cache/entry.rb:40].map do |frame|
        RuntimeError.new("збій").tap { |e| e.set_backtrace([ "/gems/pg/lib/pg.rb:1:in 'exec'", "/gems/#{frame}:in 'x'" ]) }
      end

      [ cable, cache, cable ].each { |error| described_class.capture_once(error) }
      expect(sentry_events.size).to eq(2)
    end
  end

  # Solid Cable, Solid Cache і пул ActiveRecord віддають проковтнуте в `Rails.error`.
  describe "errors libraries swallow" do
    before { described_class::REPORTED_AT.clear }

    # 🔴 Справжній писач, а не ручний `Rails.error.report`: `executor.wrap` усередині нього звітує першим, з
    # `handled: false`, а повторного звіту про ту саму помилку Rails уже не приймає.
    it "hears a live update the cable database refused" do
      stub_const("SolidCable::Message", Class.new { def self.broadcast_batch(*) = raise(ActiveRecord::ConnectionNotEstablished, "нема бази") })

      writer = SolidCable::BatchedBroadcaster.new
      writer.broadcast("stream", "payload")
      writer.shutdown

      expect(extract_sentry_exceptions(sentry_events.sole).map(&:type)).to eq([ "ActiveRecord::ConnectionNotEstablished" ])
    end

    it "hears an error reported as handled" do
      Rails.error.report(lost_database)

      expect(sentry_events.sole.message).to eq("ActiveRecord::ConnectionFailed")
    end

    # Їх беруть власні інтеграції Sentry, і список відсіяних там чинний: звідси він був би обійдений.
    it "leaves an unhandled job or request error to Sentry's own integrations" do
      %w[job.sidekiq application.action_dispatch application.action_cable].each do |source|
        Rails.error.report(RuntimeError.new("збій"), handled: false, source: source)
      end

      expect(sentry_events).to be_empty
    end
  end

  # Явний виклик у rescue каже «код пішов далі, скажіть людині» — і саме його список шуму глушив би мовчки.
  it "is the only way app and lib report an error they have swallowed" do
    home = Rails.root.join("lib/silken_net/sentry_report.rb")
    bare = Rails.root.glob("{app,lib}/**/*").select { |path| path.file? && path != home }
                .select { |path| path.binread.match?(/^[^#\n]*Sentry\.capture_exception/n) }

    expect(home.read).to include("Sentry.capture_exception") # ліхтар: форма, яку шукаємо, існує
    expect(bare.map { |path| path.relative_path_from(Rails.root).to_s }).to be_empty
  end
end
