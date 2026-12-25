# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

# Сюїта `production.rb` не виконує ніколи, тож тут його виконано по-справжньому — з записувачем замість застосунку.
RSpec.describe "config/environments/production.rb" do # rubocop:disable RSpec/DescribeClass
  def production_config(env = {})
    recorder = Class.new(ActiveSupport::OrderedOptions) do
      def method_missing(name, *args)
        name.end_with?("=") || key?(name) ? super : self[name] = self.class.new
      end

      def respond_to_missing?(*) = true
    end.new
    stub_const("ENV", ENV.to_h.merge(env))
    allow(Rails.application).to receive(:configure) { |&block| Struct.new(:config).new(recorder).instance_exec(&block) }

    load Rails.root.join("config/environments/production.rb").to_s
    recorder
  end

  # 🔴 [ARCH.60] Net::SMTP з автентифікацією, але без імені, кидає ще до зʼєднання — тобто пересилач без пароля, який
  # обидва деплой-воркфлоу звуть законним, не відправив би жодного листа.
  describe "outgoing mail" do
    def smtp(env)
      production_config(env).action_mailer.smtp_settings.slice(:user_name, :authentication)
    end

    it "asks for authentication only when there is somebody to authenticate" do
      expect(smtp("SMTP_USER_NAME" => "")).to eq(user_name: nil, authentication: nil)
      expect(smtp("SMTP_USER_NAME" => "token")).to eq(user_name: "token", authentication: :plain)
    end

    it "reads an empty SMTP_AUTHENTICATION as the default, not as a method called nothing" do
      expect(smtp("SMTP_USER_NAME" => "token", "SMTP_AUTHENTICATION" => "")[:authentication]).to eq(:plain)
      expect(smtp("SMTP_USER_NAME" => "token", "SMTP_AUTHENTICATION" => "login")[:authentication]).to eq(:login)
    end
  end

  # Виняток вартості в Cloud Logging — `severity < WARNING` (`terraform/main.tf`): слова `WARN` там немає, і попередження
  # зникало б мовчки.
  it "names the severity in the words of Cloud Logging" do
    formatter = production_config.logger.formatter
    words = %w[DEBUG INFO WARN ERROR FATAL].map { |level| JSON.parse(formatter.call(level, Time.current, nil, "рядок"))["severity"] }

    expect(words).to eq(%w[DEBUG INFO WARNING ERROR CRITICAL])
  end

  # [S2.4] Форматер будує майстер Puma (`preload_app!`), а рядки пишуть воркери: номер, узятий раз, у всіх був би
  # майстрів, і рядки завислого воркера від рядків здорового було б не відрізнити.
  it "stamps a log line with the process that wrote it, not the one that built the logger" do
    formatter = production_config.logger.formatter
    allow(Process).to receive(:pid).and_return(4242) # так само номер міняє fork

    expect(JSON.parse(formatter.call("WARN", Time.current, nil, "рядок"))).to include("pid" => 4242, "message" => "рядок")
  end
end
