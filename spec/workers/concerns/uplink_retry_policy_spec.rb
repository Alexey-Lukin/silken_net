# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"
require "sidekiq/job_retry"

# Судить не опцію, а розклад, який із неї складає САМ Sidekiq: паузи беруться з його `delay_for`.
RSpec.describe UplinkRetryPolicy do
  let(:uplink_jobs) do
    Rails.application.eager_load!
    ObjectSpace.each_object(Class).select do |klass|
      klass.name&.end_with?("Worker") && klass.include?(Sidekiq::Job) && klass.get_sidekiq_options["queue"] == "uplink"
    end
  end

  # Пари [мить спроби, пауза після неї] у секундах від першого падіння; джитер — найгірший. `error` — або одна помилка на
  # весь розклад, або лямбда від миті спроби.
  def schedule(job, error)
    retrier = Sidekiq::JobRetry.new(Sidekiq.default_configuration)
    elapsed = 0
    (0..).each_with_object([]) do |count, attempts|
      return attempts if elapsed > job.get_sidekiq_options["retry_for"].to_i

      failure = error.respond_to?(:call) ? error.call(elapsed) : error
      _strategy, delay = retrier.send(:delay_for, job.new, count, failure, {})
      attempts << [ elapsed, pause = delay + 10 * (count + 1) ]
      elapsed += pause
      attempts << [ elapsed, nil ] if elapsed > job.get_sidekiq_options["retry_for"].to_i
    end
  end

  def deadlock_after(outage)
    ->(at) { at < outage ? ActiveRecord::DatabaseConnectionError.new : ActiveRecord::Deadlocked.new }
  end

  it "is what every job of the uplink queue runs on" do
    expect(uplink_jobs).to include(UnpackTelemetryWorker, DeviceEventWorker, GatewayTelemetryWorker)
    expect(uplink_jobs.reject { |job| job.include?(described_class) }).to be_empty
  end

  # ACK 2.04 уже полетів, і Королева батч зі свого кешу стерла: відмова бази, довша за бюджет повторів, — втрата.
  # Ціль відновлення — до години (06_06 §3), навчання дали 11 і 16 хв, а лічильник із трьох повторів — дві хвилини.
  # `ConnectionFailed` — та сама відмова, спіймана посеред запиту, і вона НЕ нащадок `ConnectionNotEstablished`.
  it "outlives a database outage, and picks the batch up within minutes of the recovery" do
    [ ActiveRecord::DatabaseConnectionError.new, ActiveRecord::ConnectionFailed.new ].each do |error|
      attempts = schedule(UnpackTelemetryWorker, error)

      expect(attempts.last.first).to be > 12.hours
      gap_after_an_hour = attempts.reverse.find { |at, _| at <= 1.hour }.last
      expect(gap_after_an_hour).to be < 10.minutes
    end
  end

  # Вичерпаний пул — теж `ConnectionNotEstablished`: за кілька секунд він вільний, а лист про пожежу чекав би стелі.
  it "costs a blink of the database seconds, not the whole outage pause" do
    first_pauses = schedule(UnpackTelemetryWorker, ActiveRecord::ConnectionTimeoutError.new).first(3).map(&:last)

    expect(first_pauses.first).to be < 30
    expect(first_pauses.sum).to be < 3.minutes
  end

  # 🔴 Лічильник СПІЛЬНИЙ для всіх помилок: за дві години відмови він доходить до двох десятків, і перша ж інша — а після
  # повернення бази це звичайні deadlock і таймаут запиту — на голому count⁴ відкладала батч на дні, за строк ключа.
  it "does not put the batch to sleep for days when another error follows an outage" do
    [ 2.hours, 15.hours ].each do |outage|
      attempts = schedule(UnpackTelemetryWorker, deadlock_after(outage))

      expect(attempts.find { |at, _| at >= outage }.last).to be < 90.minutes
    end
  end

  # Одноразовий ключ живе від першої спроби: повтор після нього вже не «свій». Найпізніше остання спроба лягає, коли
  # відмову бази змінює інша помилка під самий край вікна: і пауза, і джитер там найдовші.
  it "makes its last attempt while the anti-replay nonce still knows the job, whatever the errors" do
    window = described_class::RETRY_WINDOW.to_i

    # Подія має два строки; судимо коротший.
    { DeviceEventWorker => DeviceEventWorker::CLOCKLESS_NONCE_TTL, UnpackTelemetryWorker => UnpackTelemetryWorker::QATT_NONCE_TTL }.each do |job, ttl|
      latest = (window - 7200).step(window, 300).map { |outage| schedule(job, deadlock_after(outage)).last.first }.max
      expect(latest).to be < ttl
    end
  end

  # Опції повторів їдуть у самій джобі, від того, хто її поставив, а батчі ставить демон анкера зі свого, старшого
  # образу: його `retry: 3` складав батч у DeadSet за хвилину відмови, хоч воркер тут уже знав про 16 годин.
  it "gives the whole window to a job that an older image has enqueued" do
    job = { "class" => "UnpackTelemetryWorker", "jid" => SecureRandom.hex(12), "args" => [], "queue" => "uplink", "retry" => 3 }
    falls = lambda do |payload|
      Sidekiq::JobRetry.new(Sidekiq.default_configuration)
                       .local(UnpackTelemetryWorker.new, payload, "uplink") { raise ActiveRecord::DatabaseConnectionError }
    end

    payload = Sidekiq.dump_json(job)
    6.times do
      expect { falls.call(payload) }.to raise_error(Sidekiq::JobRetry::Handled)
      retried = Sidekiq::RetrySet.new.find_job(job["jid"])
      payload = retried.value
      retried.delete
    end
    expect(Sidekiq.load_json(payload)["retry_count"]).to eq(5) # лічильник із трьох помер би на четвертому падінні
  ensure
    Sidekiq::RetrySet.new.clear
  end

  # Битий батч не мусить повторюватись щопʼять хвилин: коротка стеля — лише для бази, що не відповідає.
  it "does not repeat a broken batch at the pace of an outage" do
    broken, outage = [ RuntimeError.new, ActiveRecord::DatabaseConnectionError.new ].map { |error| schedule(UnpackTelemetryWorker, error).size }

    expect(broken).to be < outage / 3
  end
end
