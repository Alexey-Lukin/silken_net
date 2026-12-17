# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

# [ARCH.59, ⚖️ founder 2026-12-17 «Відмовитись від обох»] Sidekiq Pro і Enterprise не
# купуємо, тож опція, яку читає лише їхній гем, — ключ без механізму: OSS-Sidekiq кладе її в
# job-hash і не читає ніколи. Такі ключі стояли в п'яти воркерах як «дедуплікація» і в
# трьох як «TTL», а шапки описували їх у теперішньому часі — тоді як дедуплікацію й
# актуальність, де вони потрібні, тримають власні гарди (дім присуду — `04_02 §11`
# DOC-R.10). Пін — на ВІДСУТНІСТЬ.
# Судить рантайм (`get_sidekiq_options` після `eager_load!`), не текст: ключ, що приходить
# із модуля (`ApplicationWeb3Worker` ставить опції в `included`), теж у периметрі, і так само
# ActiveJob-джоба — адаптер Sidekiq дає їй `sidekiq_options`, і вони доходять до job-hash.
# ⛔ Стеля: лише ключі й класи з переліків нижче — іншу Pro/Ent-опцію чи клас він
# пропустить; класи поза `app/` і `lib/` (тестові дублі в `spec/`) — поза периметром; per-call
# опції (`.set(…)`, сирий хеш `Sidekiq::Client.push`) він не бачить за побудовою.
RSpec.describe "Sidekiq jobs ⟷ options only the licensed gems read" do # rubocop:disable RSpec/DescribeClass
  # Ключ → гем, який його читає.
  let(:licensed_only) { { "unique_for" => "sidekiq-ent", "expires_in" => "sidekiq-pro" } }
  # Класи, які дає лише ліцензований гем, а ми давали шимом без механізму
  # (`config/initializers/sidekiq_pro.rb` до зрізу). Без шима звертання до них падає
  # `NameError`, тож пін ловить саме повернення шима.
  let(:licensed_only_classes) { %w[Sidekiq::Limiter Sidekiq::Batch] }

  let(:jobs) do
    Rails.application.eager_load!
    roots = %w[app lib].map { |dir| Rails.root.join(dir).to_s }
    ObjectSpace.each_object(Class).select do |klass|
      name = Module.instance_method(:name).bind_call(klass)
      next false unless name && klass.respond_to?(:get_sidekiq_options)

      source_under?(name, roots)
    end
  end

  def source_under?(name, roots)
    Module.const_source_location(name)&.first&.start_with?(*roots)
  rescue NameError
    false # імʼя не є іменем константи (анонімний неймспейс, `set_temporary_name`) — не наш клас
  end

  # Підлога проти колапсу переліку: зміна способу визначення воркерів дала б нуль класів
  # і зелений прогін над порожньою множиною. Ловить КОЛАПС, не розмір (2026-12-17 — 23: 22 джоби
  # й `ApplicationJob`). Відтворити: `grep -rlE '^\s*include (Sidekiq::(Job|Worker)|ApplicationWeb3Worker)'
  # app lib | wc -l` мінус сам модуль, плюс `ApplicationJob` і його нащадки.
  it "finds the job population at all" do
    expect(jobs.size).to be >= 20
  end

  it "declares no option that only Sidekiq Pro or Enterprise reads" do
    found = jobs.flat_map do |klass|
      (klass.get_sidekiq_options.keys.map(&:to_s) & licensed_only.keys).map do |key|
        "#{klass.name}: `#{key}` читає лише #{licensed_only[key]}"
      end
    end
    expect(found).to be_empty, "Ключ без механізму (⚖️ 2026-12-17, ARCH.59):\n#{found.join("\n")}"
  end

  it "defines no class that only Sidekiq Pro or Enterprise ships" do
    expect(licensed_only_classes.select { |name| Object.const_defined?(name) }).to be_empty
  end
end
