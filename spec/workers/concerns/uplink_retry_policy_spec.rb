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

  # Пари [мить спроби, пауза після неї] у секундах від першого падіння; джитер — найгірший.
  def schedule(job, error)
    retrier = Sidekiq::JobRetry.new(Sidekiq.default_configuration)
    elapsed = 0
    (0..).each_with_object([]) do |count, attempts|
      return attempts if elapsed > job.get_sidekiq_options["retry_for"].to_i

      _strategy, delay = retrier.send(:delay_for, job.new, count, error, {})
      attempts << [ elapsed, pause = delay + 10 * (count + 1) ]
      elapsed += pause
      attempts << [ elapsed, nil ] if elapsed > job.get_sidekiq_options["retry_for"].to_i
    end
  end

  it "is what every job of the uplink queue runs on" do
    expect(uplink_jobs).to include(UnpackTelemetryWorker, DeviceEventWorker, GatewayTelemetryWorker)
    expect(uplink_jobs.reject { |job| job.include?(described_class) }).to be_empty
  end

  # ACK 2.04 уже полетів, і Королева батч зі свого кешу стерла: відмова бази, довша за бюджет повторів, — втрата.
  # Ціль відновлення — до години (06_06 §3), навчання дали 11 і 16 хв, а лічильник із трьох повторів — дві хвилини.
  it "outlives a database outage, and picks the batch up within minutes of the recovery" do
    attempts = schedule(UnpackTelemetryWorker, ActiveRecord::DatabaseConnectionError.new)

    expect(attempts.last.first).to be > 12.hours
    gap_after_an_hour = attempts.reverse.find { |at, _| at <= 1.hour }.last
    expect(gap_after_an_hour).to be < 10.minutes
  end

  # Одноразовий ключ події тамперу живе 25 год від першої спроби: повтор після нього вже не «свій».
  it "makes its last attempt while the anti-replay nonce still knows the job, whatever the error" do
    [ ActiveRecord::DatabaseConnectionError.new, RuntimeError.new ].each do |error|
      expect(schedule(DeviceEventWorker, error).last.first).to be < DeviceEventWorker::NONCE_TTL
      expect(schedule(UnpackTelemetryWorker, error).last.first).to be < UnpackTelemetryWorker::QATT_NONCE_TTL
    end
  end

  # Битий батч не мусить повторюватись щопʼять хвилин: коротка пауза — лише для бази, що не відповідає.
  it "leaves every other error on Sidekiq's own growing pause" do
    expect(schedule(UnpackTelemetryWorker, RuntimeError.new).size).to be < 20
  end
end
