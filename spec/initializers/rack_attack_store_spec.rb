# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

# [INF.22] Носій прод-гілки cache-store'у Rack::Attack.
#
# 🔴 Чому цей файл існує окремо: до 2026-08-30 на цю гілку не стояло НІЧОГО.
# `rack_attack_spec.rb` пінить лише те, що в test-середовищі береться MemoryStore,
# тобто рівно ту гілку, яка в проді не виконується. Наслідок був виміряний, не
# теоретичний: store адресував `/2`, Upstash має рівно одну логічну базу, і
# `write`/`read`/`increment` тихо віддавали `nil` — throttle не рахував, поріг
# fail2ban не досягався, лог лишався порожнім. Дефект прожив стільки, скільки
# прожила відсутність цієї спеки.
#
# ⚠️ Оголошена стеля: прод-гілку не можна виконати під RSpec (`Rails.env.test?`
# бере MemoryStore, а CI не має Upstash — валкі-сервіс має всі 16 баз, тож
# відтворити відмову інтеграційно неможливо ЗА ПОБУДОВОЮ). Тому вісь ФОРМИ
# судиться статично — читанням самого ініціалізатора, — а вісь ПОВЕДІНКИ
# поведінково, через винесену константу `RACK_ATTACK_STORE_ERROR_HANDLER`.
# Гейт судить наявність механізму, ніколи його доречність у бою.
RSpec.describe "Rack::Attack cache store [INF.22]" do # rubocop:disable RSpec/DescribeClass
  let(:source) { Rails.root.join("config/initializers/rack_attack.rb").read }

  describe "форма прод-гілки (статично)" do
    it "не адресує ненульовий індекс Redis-бази — на Upstash його не існує" do
      # Ловить і колишню форму (`uri.path = "/2"`), і будь-яке повернення до неї
      # через URL-суфікс. Нульовий індекс легальний: він єдиний, що існує.
      offenders = source.lines.grep(%r{(uri\.path\s*=|:6379)/[1-9]})

      expect(offenders).to be_empty,
        "Прод-гілка адресує ненульову Redis-базу — Upstash віддасть " \
        "`ERR Only 0th database is supported!`, а RedisCacheStore проковтне це в nil:\n" \
        "#{offenders.join}"
    end

    it "розводить ключі namespace'ом, бо база тепер спільна" do
      expect(RACK_ATTACK_STORE_OPTIONS[:namespace]).to eq("rack-attack")
    end

    it "дротує error_handler у сам store, а не лише оголошує його" do
      expect(source).to match(/RedisCacheStore\.new\(.*?\*\*RACK_ATTACK_STORE_OPTIONS\s*\)/m)
      expect(RACK_ATTACK_STORE_OPTIONS[:error_handler]).to be(RACK_ATTACK_STORE_ERROR_HANDLER)
    end
  end

  # 🔴 Мовчазний Redis гірший за мертвий: відмова приходить одразу, а тиша тримала б кожного чужого відвідувача
  # ще до застосунку, якому Redis для сторінки не потрібен. Кілька таких запитів — і потоки Puma скінчились.
  describe "Redis, що приймає зʼєднання й мовчить" do
    let(:silent) { TCPServer.new("127.0.0.1", 0) }
    let(:app) { Rack::Attack.new(->(_env) { [ 200, {}, [] ] }) }

    around do |example|
      original = Rack::Attack.cache.store
      example.run
    ensure
      Rack::Attack.cache.store = original
      silent.close
    end

    def seconds_for(visits)
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      visits.times { app.call(Rack::MockRequest.env_for("/login", "REMOTE_ADDR" => "203.0.113.5")) }
      Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
    end

    it "costs the first visitor a moment and the next ones nothing" do
      Rack::Attack.cache.store =
        ActiveSupport::Cache::RedisCacheStore.new(url: "redis://127.0.0.1:#{silent.addr[1]}/0", **RACK_ATTACK_STORE_OPTIONS)

      expect(seconds_for(1)).to be < 1.5
      expect(seconds_for(10)).to be < 0.5
    end
  end

  describe "поведінка error_handler (те, що робить тишу гучною)" do
    let(:exception) { Redis::CommandError.new("ERR Only 0th database is supported! Selected DB: 2") }

    it "штампує час збою, який читає sn-alert-rate-limit-store-errors" do
      freeze_time do
        RACK_ATTACK_STORE_ERROR_HANDLER.call(method: :increment, returning: nil, exception: exception)

        expect(SilkenNet::Metrics::RATE_LIMIT_STORE_ERROR_TIMESTAMP.get).to eq(Time.current.to_i)
      end
    end

    it "логує ERROR, який каже, що щита НЕМА — а не що він деградував" do
      allow(Rails.logger).to receive(:error)

      RACK_ATTACK_STORE_ERROR_HANDLER.call(method: :increment, returning: nil, exception: exception)

      expect(Rails.logger).to have_received(:error).with(
        a_string_including("RATE LIMITING IS NOT ENFORCED")
      )
    end

    it "несе в повідомленні і операцію, і причину — інакше з логу не діагностувати" do
      allow(Rails.logger).to receive(:error)

      RACK_ATTACK_STORE_ERROR_HANDLER.call(method: :read, returning: nil, exception: exception)

      expect(Rails.logger).to have_received(:error).with(
        a_string_including("read").and(a_string_including("Only 0th database is supported"))
      )
    end
  end
end
